#if os(macOS)
import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

struct AudioOutputDevice: Hashable, Identifiable {
    let id: AudioDeviceID
    let name: String
    let uid: String

    /// Output devices (e.g. "BlackHole 2ch" to use the phone as a microphone in other apps).
    static func all() -> [AudioOutputDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var s: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &s) == noErr, s > 0 else { return nil }
            return AudioOutputDevice(id: id, name: string(id, kAudioObjectPropertyName) ?? "?", uid: string(id, kAudioDevicePropertyDeviceUID) ?? "")
        }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// Plays the phone microphone: AAC → PCM (AVAudioConverter) → AVAudioEngine. Adds an initial
/// delay so the sound lines up with the (slower) video, and drops audio when the backlog
/// grows beyond that delay + 80 ms so it never drifts.
final class AudioPlayer: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pcmFormat: AVAudioFormat
    private let aacFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let lock = NSLock()
    private var pendingFrames: AVAudioFrameCount = 0
    private let syncFrames: AVAudioFrameCount
    private let queue = DispatchQueue(label: "pv-audio-play")

    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    init(sampleRate: Int, channels: Int, device: AudioOutputDevice?, syncDelayMs: Int) throws {
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
                                               mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        guard let aac = AVAudioFormat(streamDescription: &asbd),
              let pcm = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(channels)),
              let conv = AVAudioConverter(from: aac, to: pcm) else { throw TransportError("Formato de audio no soportado") }
        aacFormat = aac
        pcmFormat = pcm
        converter = conv
        syncFrames = AVAudioFrameCount(sampleRate * syncDelayMs / 1000)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: pcm)
        if let device, let unit = engine.outputNode.audioUnit {
            var id = device.id
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        try engine.start()
        player.play()
        if syncFrames > 0, let silence = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: syncFrames) {
            silence.frameLength = syncFrames
            schedule(silence)
        }
    }

    func stop() {
        player.stop()
        engine.stop()
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        let frames = buffer.frameLength
        lock.lock(); pendingFrames += frames; lock.unlock()
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.pendingFrames -= min(frames, self.pendingFrames); self.lock.unlock()
        }
    }

    /// One raw AAC frame.
    func play(_ aac: Data) {
        queue.async { [self] in
            lock.lock()
            let backlog = pendingFrames
            lock.unlock()
            if backlog > syncFrames + AVAudioFrameCount(pcmFormat.sampleRate * 0.08) { return } // drop to stay in sync
            let compressed = AVAudioCompressedBuffer(format: aacFormat, packetCapacity: 1, maximumPacketSize: max(aac.count, 1))
            aac.withUnsafeBytes { compressed.data.copyMemory(from: $0.baseAddress!, byteCount: aac.count) }
            compressed.byteLength = UInt32(aac.count)
            compressed.packetCount = 1
            compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                                 mDataByteSize: UInt32(aac.count))
            guard let out = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 2048) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return compressed
            }
            if out.frameLength > 0 { schedule(out) }
        }
    }
}
#endif
