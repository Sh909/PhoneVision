#if os(macOS)
import Foundation
import AVFoundation

/// Mixes the recordings' audio: a microphone (the Mac's or the iPhone's) and the screen's audio
/// (an app or the whole system, from ScreenCaptureKit), at 48 kHz mono, then encodes it to AAC.
///
/// A microphone drives the output when it is on (it never stops); otherwise the screen audio
/// does. The other input is buffered and added sample by sample; if it runs ahead (its clock
/// drifts) the excess is dropped, if it runs dry silence is used.
final class AudioMixer: @unchecked Sendable {
    /// `mic`: a microphone (the Mac's, or the iPhone's decoded and moved to this Mac's clock).
    enum Input { case mic, app }

    private let queue = DispatchQueue(label: "pv-audio-mixer", qos: .userInitiated)
    private let lock = NSLock()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioEncoder.sampleRate),
                                       channels: 1, interleaved: false)!
    private var converters: [Input: (AVAudioFormat, AVAudioConverter)] = [:]
    private var micFifo: [Float] = []
    private var appFifo: [Float] = []
    private var micOn = false
    private var appOn = false
    private var micGainValue: Float = 1
    private var appGainValue: Float = 1
    private var appLevel: Float = -160
    private var encoder: AudioEncoder?

    private static let maxBacklog = AudioEncoder.sampleRate / 4      // 250 ms
    private static let keepBacklog = AudioEncoder.sampleRate / 20    // 50 ms

    /// AAC packets (host clock), for the recorder.
    var onPacket: ((VideoPacket) -> Void)?
    /// The mixed samples (48 kHz mono), for the virtual microphone.
    var onMixedPCM: (([Float]) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return pcmHandler }
        set { lock.lock(); pcmHandler = newValue; lock.unlock() }
    }
    private var pcmHandler: (([Float]) -> Void)?
    /// Microphone filters (used on the mixer queue only).
    private let filters = AudioFilterChain(sampleRate: Double(AudioEncoder.sampleRate))
    private var micLevel: Float = -160
    private var micReduction: Float = 0

    func setFilters(_ s: AudioFilterSettings) {
        queue.async { [weak self] in
            guard let self else { return }
            if s.enabled != self.filters.settings.enabled { self.filters.reset() }
            self.filters.settings = s
        }
    }

    /// Microphone level after the filters (dBFS) and the compressor/limiter reduction (dB).
    var micMeter: (level: Float, reduction: Float) { lock.lock(); defer { lock.unlock() }; return (micLevel, micReduction) }

    /// One meter: RMS and peak level in dBFS (-160 = silence or no signal lately).
    struct Reading: Equatable { var rms: Float = -160; var peak: Float = -160 }
    private var readings: [String: (Reading, Int64)] = [:]
    private var lastClipUs: Int64 = 0

    /// The mixer's meters after each strip's volume: microphone, screen audio and the output
    /// (what is recorded / streamed), and whether the output hit full scale in the last 2 s.
    var meters: (mic: Reading, app: Reading, output: Reading, clipped: Bool) {
        let now = monotonicTimeUs()
        lock.lock(); defer { lock.unlock() }
        func get(_ k: String) -> Reading {
            guard let (r, at) = readings[k], now - at < 500_000 else { return Reading() }
            return r
        }
        return (get("mic"), get("app"), get("out"), now - lastClipUs < 2_000_000)
    }

    private static func reading(_ s: [Float], gain: Float) -> Reading {
        guard !s.isEmpty, gain > 0 else { return Reading() }
        var sum: Float = 0, peak: Float = 0
        for v in s { sum += v * v; peak = max(peak, abs(v)) }
        let g = 20 * log10(gain)
        let rms = (sum / Float(s.count)).squareRoot()
        return Reading(rms: rms > 0 ? 20 * log10(rms) + g : -160, peak: peak > 0 ? 20 * log10(peak) + g : -160)
    }

    func configure(mic: Bool, app: Bool, micGain: Float, appGain: Float) {
        lock.lock()
        if mic != micOn || app != appOn {
            micFifo.removeAll(); appFifo.removeAll()
            Log.info("Audio mix: microphone \(mic ? "on" : "off"), screen \(app ? "on" : "off")")
        }
        if !mic && !app { encoder = nil }
        micOn = mic
        appOn = app
        micGainValue = micGain
        appGainValue = appGain
        lock.unlock()
    }

    /// Screen audio level (dBFS) for the meter.
    var appLevelDb: Float { lock.lock(); defer { lock.unlock() }; return appLevel }

    var isProducing: Bool { lock.lock(); defer { lock.unlock() }; return micOn || appOn }

    func push(_ input: Input, _ sb: CMSampleBuffer, hostUs: Int64) {
        queue.async { [weak self] in
            guard let self, let pcm = Self.pcm(sb) else { return }
            self.mix(input, pcm, hostUs: hostUs)
        }
    }

    /// Already decoded PCM (the iPhone's microphone).
    func push(_ input: Input, _ pcm: AVAudioPCMBuffer, hostUs: Int64) {
        queue.async { [weak self] in self?.mix(input, pcm, hostUs: hostUs) }
    }

    // MARK: Mixing (mixer queue)

    private func mix(_ input: Input, _ pcm: AVAudioPCMBuffer, hostUs: Int64) {
        guard var samples = mono(input, pcm) else { return }
        if input == .mic {
            samples = filters.process(samples)
            lock.lock(); micLevel = filters.outputDb; micReduction = filters.reductionDb; lock.unlock()
        }
        lock.lock()
        let enabled = input == .mic ? micOn : appOn
        guard enabled else { lock.unlock(); return }
        if input == .app { appLevel = Self.levelDb(samples) }
        readings[input == .mic ? "mic" : "app"] = (Self.reading(samples, gain: input == .mic ? micGainValue : appGainValue), monotonicTimeUs())
        let master: Input = micOn ? .mic : .app
        guard input == master else {
            // Buffered until the master asks for it.
            if input == .app { appFifo += samples; trim(&appFifo) } else { micFifo += samples; trim(&micFifo) }
            lock.unlock()
            return
        }
        let gain = input == .mic ? micGainValue : appGainValue
        var out = samples.map { $0 * gain }
        let otherOn = input == .mic ? appOn : micOn
        if otherOn {
            let otherGain = input == .mic ? appGainValue : micGainValue
            var fifo = input == .mic ? appFifo : micFifo
            let n = min(out.count, fifo.count)
            for i in 0..<n { out[i] += fifo[i] * otherGain }
            fifo.removeFirst(n)
            if input == .mic { appFifo = fifo } else { micFifo = fifo }
        }
        var clipped = false
        for i in out.indices {
            if abs(out[i]) >= 0.999 { clipped = true }
            out[i] = min(max(out[i], -1), 1)
        }
        let now = monotonicTimeUs()
        readings["out"] = (Self.reading(out, gain: 1), now)
        if clipped { lastClipUs = now }
        if encoder == nil {
            encoder = AudioEncoder { [weak self] p in self?.onPacket?(p) }
        }
        let enc = encoder
        let pcmOut = pcmHandler
        lock.unlock()
        pcmOut?(out)
        guard let enc, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(out.count)) else { return }
        buf.frameLength = AVAudioFrameCount(out.count)
        out.withUnsafeBufferPointer { src in buf.floatChannelData![0].update(from: src.baseAddress!, count: out.count) }
        enc.encode(buf, ptsUs: hostUs)
    }

    /// A slave input that runs ahead keeps only the latest 50 ms.
    private func trim(_ fifo: inout [Float]) {
        if fifo.count > Self.maxBacklog { fifo.removeFirst(fifo.count - Self.keepBacklog) }
    }

    private static func pcm(_ sb: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { return nil }
        var asbd = asbdPtr.pointee
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0, let inFormat = AVAudioFormat(streamDescription: &asbd),
              let pcm = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { return nil }
        pcm.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList) == noErr else { return nil }
        return pcm
    }

    /// The buffer as 48 kHz mono float samples.
    private func mono(_ input: Input, _ pcm: AVAudioPCMBuffer) -> [Float]? {
        let inFormat = pcm.format
        let frames = pcm.frameLength
        guard frames > 0 else { return nil }
        var conv = converters[input]
        if conv == nil || conv!.0 != inFormat {
            guard let c = AVAudioConverter(from: inFormat, to: format) else { return nil }
            conv = (inFormat, c)
            converters[input] = conv
        }
        guard let converter = conv?.1 else { return nil }
        let capacity = AVAudioFrameCount(Double(frames) * format.sampleRate / inFormat.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return pcm
        }
        guard error == nil, out.frameLength > 0, let ch = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
    }

    private static func levelDb(_ s: [Float]) -> Float {
        guard !s.isEmpty else { return -160 }
        var sum: Float = 0
        for v in s { sum += v * v }
        let rms = (sum / Float(s.count)).squareRoot()
        return rms > 0 ? 20 * log10(rms) : -160
    }
}
#endif
