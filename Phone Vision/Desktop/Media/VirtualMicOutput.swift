#if os(macOS)
import Foundation
import AVFoundation
import CoreAudio

/// Plays the recordings' audio mix (48 kHz mono) into the "PhoneVision Micrófono" device, so
/// other apps can use it as a microphone. Keeps a small, fixed delay and drops audio if the
/// backlog grows, so it never drifts behind the picture.
final class VirtualMicOutput: @unchecked Sendable {
    static let deviceUID = "PhoneVisionMic_UID"

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(AudioEncoder.sampleRate), channels: 1)!
    private let queue = DispatchQueue(label: "pv-virtual-mic", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: AVAudioFrameCount = 0
    private let maxBacklog = AVAudioFrameCount(AudioEncoder.sampleRate / 6)   // ~170 ms

    /// The device's Core Audio ID, when the plug-in is installed.
    static func deviceID() -> AudioDeviceID? {
        AudioOutputDevice.all().first { $0.uid == deviceUID }?.id
    }

    init(device: AudioDeviceID) throws {
        engine.attach(player)
        try engine.connectNode(player, to: engine.mainMixerNode, format: format)
        try engine.outputNode.withAUAudioUnit { (unit: borrowing AUAudioUnit) throws in try unit.setDeviceID(device) }
        try engine.start()
        try player.playAudio()
        // A little head start so the first buffers do not underrun.
        if let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1920) {
            silence.frameLength = 1920
            schedule(silence)
        }
    }

    func stop() {
        player.stop()
        engine.stop()
    }

    /// Mixed samples (48 kHz mono float).
    func push(_ samples: [Float]) {
        queue.async { [self] in
            lock.lock(); let backlog = pending; lock.unlock()
            guard backlog < maxBacklog, !samples.isEmpty,
                  let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            buf.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            schedule(buf)
        }
    }

    private func schedule(_ b: AVAudioPCMBuffer) {
        let n = b.frameLength
        lock.lock(); pending += n; lock.unlock()
        player.scheduleBuffer(b) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.pending -= min(n, self.pending); self.lock.unlock()
        }
    }
}
#endif
