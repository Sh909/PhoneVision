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
    private let videoReceiver: AVAssetWriterInput.PixelBufferReceiver
    private var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
    private let lock = NSLock()
    private var startTime: CMTime?
    private var lastTime: CMTime = .zero
    private var finished = false
    private(set) var error: String?
    private var offered = 0, accepted = 0, notReady = 0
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
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        Self.markRealTime(videoInput)
        videoInput.transform = CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180)
        guard writer.canAdd(videoInput) else { throw TransportError(String(localized: "El grabador no acepta el video")) }
        videoReceiver = writer.inputPixelBufferReceiver(for: videoInput, pixelBufferAttributes: nil)
        if withAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioEncoder.sampleRate,
                AVNumberOfChannelsKey: AudioEncoder.channels,
                AVEncoderBitRateKey: AudioEncoder.bitrate,
            ])
            Self.markRealTime(a)
            if writer.canAdd(a) {
                audioReceiver = writer.inputReceiver(for: a)
            }
        }
        do {
            try writer.start()
        } catch {
            throw TransportError(String(localized: "No se pudo iniciar la grabación: \(writer.error?.localizedDescription ?? error.localizedDescription)"))
        }
    }

    /// Camera frames arrive in real time: the writer must encode at capture speed. Without this
    /// flag the iOS 27 receivers report "not ready" for most 4K frames (measured: 96 of 300
    /// accepted, ~9 fps). The flag is deprecated in favour of `appendImmediately`, which alone
    /// does not switch the writer to real time, so it is set by key.
    private static func markRealTime(_ input: AVAssetWriterInput) {
        input.setValue(true, forKey: "expectsMediaDataInRealTime")
    }

    func append(_ pixelBuffer: CVPixelBuffer, time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        if startTime == nil {
            writer.startSession(atSourceTime: time)
            startTime = time
        }
        guard time > lastTime || lastTime == .zero else { return }
        offered += 1
        if offered % 60 == 0 { Log.info("Recorder frames offered=\(offered) accepted=\(accepted) notReady=\(notReady)") }
        do {
            // Real time: never wait; if the writer is busy this frame is skipped.
            if try videoReceiver.appendImmediately(CVReadOnlyPixelBuffer(unsafeBuffer: pixelBuffer), with: time) {
                lastTime = time
                accepted += 1
            } else {
                notReady += 1
            }
        } catch {
            self.error = writer.error?.localizedDescription ?? error.localizedDescription
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, let audioReceiver, let start = startTime,
              CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= start else { return }
        _ = try? audioReceiver.appendImmediately(CMReadySampleBuffer(unsafeBuffer: sampleBuffer))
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
        videoReceiver.finish()
        audioReceiver?.finish()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 10)
        if writer.status != .completed { error = writer.error?.localizedDescription ?? String(localized: "La grabación no se cerró bien") }
        return writer.status == .completed
    }
}
#endif
