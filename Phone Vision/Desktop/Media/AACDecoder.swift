#if os(macOS)
import Foundation
import AVFoundation

/// Raw AAC frames (the iPhone's microphone) → PCM float.
final class AACDecoder: @unchecked Sendable {
    let pcmFormat: AVAudioFormat
    private let aacFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init(sampleRate: Int, channels: Int) throws {
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
                                               mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        guard let aac = AVAudioFormat(streamDescription: &asbd),
              let pcm = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(channels)),
              let conv = AVAudioConverter(from: aac, to: pcm) else { throw TransportError(String(localized: "Formato de audio no soportado")) }
        aacFormat = aac
        pcmFormat = pcm
        converter = conv
    }

    func decode(_ aac: Data) -> AVAudioPCMBuffer? {
        guard !aac.isEmpty else { return nil }
        let compressed = AVAudioCompressedBuffer(format: aacFormat, packetCapacity: 1, maximumPacketSize: aac.count)
        aac.withUnsafeBytes { compressed.data.copyMemory(from: $0.baseAddress!, byteCount: aac.count) }
        compressed.byteLength = UInt32(aac.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                             mDataByteSize: UInt32(aac.count))
        guard let out = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 2048) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return compressed
        }
        return out.frameLength > 0 ? out : nil
    }
}
#endif
