#if os(iOS)
import Foundation
import AVFoundation

/// High-quality recording on the phone (AVAssetWriter), fed with the same camera frames as
/// the preview encoder. Writes MP4 with the rotation as a track transform (playback hint).
final class PhoneRecorder: @unchecked Sendable {
    let url: URL
    let width: Int
    let height: Int
    let fps: Int
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var audioInput: AVAssetWriterInput?
    private let lock = NSLock()
    private var startTime: CMTime?
    private var lastTime: CMTime = .zero
    private var finished = false
    private(set) var error: String?
    private let startedAt = Date()

    var name: String { url.lastPathComponent }
    var elapsedMs: Int64 { Int64(Date().timeIntervalSince(startedAt) * 1000) }
    var bytesWritten: Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    init(config: RecordingConfig, width: Int, height: Int, rotation: Int, url: URL, withAudio: Bool) throws {
        self.url = url
        self.width = width
        self.height = height
        fps = config.fps
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: config.codec == .h265 ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: config.bitrateBps,
                AVVideoExpectedSourceFrameRateKey: config.fps,
                AVVideoMaxKeyFrameIntervalDurationKey: 1,
            ] as [String: Any],
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(videoInput) else { throw TransportError("El grabador no acepta el video") }
        writer.add(videoInput)
        if withAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioEncoder.sampleRate,
                AVNumberOfChannelsKey: AudioEncoder.channels,
                AVEncoderBitRateKey: AudioEncoder.bitrate,
            ])
            a.expectsMediaDataInRealTime = true
            if writer.canAdd(a) {
                writer.add(a)
                audioInput = a
            }
        }
        guard writer.startWriting() else {
            throw TransportError("No se pudo iniciar la grabación: \(writer.error?.localizedDescription ?? "?")")
        }
    }

    func append(_ pixelBuffer: CVPixelBuffer, time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        if startTime == nil {
            writer.startSession(atSourceTime: time)
            startTime = time
        }
        guard time > lastTime || lastTime == .zero else { return }
        if videoInput.isReadyForMoreMediaData {
            if !adaptor.append(pixelBuffer, withPresentationTime: time) {
                error = writer.error?.localizedDescription
            }
            lastTime = time
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, let audioInput, let start = startTime,
              CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= start, audioInput.isReadyForMoreMediaData else { return }
        audioInput.append(sampleBuffer)
    }

    /// Finishes the file (blocking). Returns false when nothing usable was written.
    func finish() -> Bool {
        lock.lock()
        if finished { lock.unlock(); return writer.status == .completed }
        finished = true
        let hadFrames = startTime != nil
        lock.unlock()
        guard hadFrames else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return false
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 10)
        if writer.status != .completed { error = writer.error?.localizedDescription ?? "La grabación no se cerró bien" }
        return writer.status == .completed
    }
}
#endif
