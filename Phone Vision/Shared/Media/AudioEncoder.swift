import Foundation
import AVFoundation
import CoreMedia

/// Microphone PCM → AAC-LC 48 kHz mono 128 kbps, one raw frame (1024 samples, no ADTS) per
/// packet. `captureTimeUs` is the capture instant of the
/// frame's first sample on the host clock (same base as the video).
final class AudioEncoder: @unchecked Sendable {
    static let sampleRate = 48_000
    static let channels = 1
    static let bitrate = 128_000

    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var sequence: UInt32 = 0
    /// Host time (µs) of output sample 0 and output samples produced since.
    private var baseUs: Int64?
    private var expectedNextInputUs: Int64?
    private var producedSamples: Int64 = 0
    private let output: (VideoPacket) -> Void

    var started: AudioStarted {
        AudioStarted(sampleRate: Self.sampleRate, channels: Self.channels, bitrateBps: Self.bitrate,
                     config: AudioSpecificConfig.make(sampleRate: Self.sampleRate, channels: Self.channels))
    }

    init(output: @escaping (VideoPacket) -> Void) {
        self.output = output
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(Self.sampleRate), mFormatID: kAudioFormatMPEG4AAC,
                                               mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024,
                                               mBytesPerFrame: 0, mChannelsPerFrame: UInt32(Self.channels),
                                               mBitsPerChannel: 0, mReserved: 0)
        outputFormat = AVAudioFormat(streamDescription: &asbd)!
    }

    /// `hostTime`: the buffer's time on the host clock when the caller had to convert it
    /// (a capture session may run on the audio device's clock).
    func encode(_ sampleBuffer: CMSampleBuffer, hostTime: CMTime? = nil) {
        guard let fd = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { return }
        var asbd = asbdPtr.pointee
        if inputFormat == nil || inputFormat!.streamDescription.pointee.mSampleRate != asbd.mSampleRate
            || inputFormat!.channelCount != asbd.mChannelsPerFrame {
            guard let f = AVAudioFormat(streamDescription: &asbd) else { return }
            inputFormat = f
            converter = nil
        }
        guard let inputFormat else { return }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames) else { return }
        pcm.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                           into: pcm.mutableAudioBufferList) == noErr else { return }
        let ptsUs = (hostTime ?? CMSampleBufferGetPresentationTimeStamp(sampleBuffer)).safeMicroseconds
        encode(pcm, ptsUs: ptsUs)
    }

    /// PCM in any format (converted to 48 kHz mono AAC). `ptsUs` is the host time of the first sample.
    func encode(_ pcm: AVAudioPCMBuffer, ptsUs: Int64) {
        if inputFormat != pcm.format || converter == nil {
            inputFormat = pcm.format
            converter = AVAudioConverter(from: pcm.format, to: outputFormat)
            converter?.bitRate = Self.bitrate
            baseUs = nil
        }
        guard let converter else { return }
        let frames = pcm.frameLength
        let durationUs = Int64(Double(frames) / pcm.format.sampleRate * 1_000_000)
        // (Re)anchor the timeline at the first buffer or after a gap (> 100 ms).
        if baseUs == nil || abs((expectedNextInputUs ?? ptsUs) - ptsUs) > 100_000 {
            baseUs = ptsUs
            producedSamples = 0
        }
        expectedNextInputUs = ptsUs + durationUs

        var fed = false
        while true {
            let out = AVAudioCompressedBuffer(format: outputFormat, packetCapacity: 8,
                                              maximumPacketSize: max(converter.maximumOutputPacketSize, 1536))
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                if fed {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                inputStatus.pointee = .haveData
                return pcm
            }
            if status == .error { Log.error("AAC: \(error?.localizedDescription ?? "?")"); return }
            emit(out)
            if out.packetCount == 0 || status != .haveData { break }
        }
    }

    private func emit(_ buffer: AVAudioCompressedBuffer) {
        guard let descriptions = buffer.packetDescriptions, let base = baseUs else { return }
        let bytes = buffer.data.assumingMemoryBound(to: UInt8.self)
        for i in 0..<Int(buffer.packetCount) {
            let d = descriptions[i]
            let payload = Data(bytes: bytes + Int(d.mStartOffset), count: Int(d.mDataByteSize))
            let t = base + producedSamples * 1_000_000 / Int64(Self.sampleRate)
            producedSamples += 1024
            sequence &+= 1
            output(VideoPacket(flags: 0, sequence: sequence, ptsUs: t, captureTimeUs: t, sendTimeUs: monotonicTimeUs(), data: payload))
        }
    }
}
