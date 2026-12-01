#if os(macOS)
import Foundation
import AVFoundation
import CoreMedia

/// Instant replay: the program output (picture and sound) is encoded all the time and the last
/// N seconds are kept in memory; `save` writes them to an MP4 without stopping anything.
/// A keyframe every second, so a saved clip starts close to the requested moment.
final class ReplayBuffer: @unchecked Sendable {
    let seconds: Int
    let fps: Int
    private let fitter: OutputFitter
    private var encoder: VideoEncoder?
    private let queue = DispatchQueue(label: "pv-replay-encode", qos: .utility)
    private let lock = NSLock()
    private var video: [VideoPacket] = []   // Annex B, captureTimeUs on this Mac's clock
    private var audio: [(data: Data, config: Data, us: Int64)] = []
    private var lastFrameUs: Int64 = 0
    private var busy = false

    init(seconds: Int, width: Int = 1920, height: Int = 1080, fps: Int = 30, bitrate: Int = 8_000_000) throws {
        self.seconds = seconds
        self.fps = fps
        fitter = OutputFitter(width: width, height: height)
        encoder = try VideoEncoder(codec: .h264, width: width, height: height, fps: fps, bitrate: bitrate,
                                   keyframeIntervalSec: 1) { [weak self] p in self?.store(p) }
        encoder?.setBitrate(bitrate)
    }

    func stop() {
        lock.lock()
        let e = encoder
        encoder = nil
        video.removeAll()
        audio.removeAll()
        lock.unlock()
        e?.invalidate()
    }

    /// Seconds of picture held now.
    var heldSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        guard let a = video.first?.captureTimeUs, let b = video.last?.captureTimeUs else { return 0 }
        return Double(b - a) / 1_000_000
    }

    // MARK: Input (pipeline threads)

    func pushVideo(_ pb: CVPixelBuffer, captureUs: Int64) {
        lock.lock()
        let interval = 1_000_000 / Int64(max(fps, 1))
        guard !busy, encoder != nil, captureUs - lastFrameUs >= interval * 8 / 10 else { lock.unlock(); return }
        busy = true
        lastFrameUs = captureUs
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.busy = false; self.lock.unlock() }
            guard let fitted = self.fitter.fit(pb) else { return }
            self.lock.lock(); let e = self.encoder; self.lock.unlock()
            e?.encode(fitted, captureTime: CMTime(value: captureUs, timescale: 1_000_000))
        }
    }

    func pushAudio(_ aac: Data, config: Data, captureUs: Int64) {
        lock.lock()
        audio.append((aac, config, captureUs))
        trim()
        lock.unlock()
    }

    private func store(_ p: VideoPacket) {
        lock.lock()
        video.append(p)
        trim()
        lock.unlock()
    }

    /// Drops whole GOPs older than the window (a clip must start on a keyframe), and audio
    /// older than the first frame kept.
    private func trim() {
        guard let newest = video.last?.captureTimeUs else { return }
        let cutoff = newest - Int64(seconds) * 1_000_000
        while let next = video.dropFirst().firstIndex(where: { $0.flags & VideoPacket.flagKeyframe != 0 }),
              video[next].captureTimeUs <= cutoff {
            video.removeFirst(next)
        }
        if let first = video.first?.captureTimeUs {
            while let a = audio.first, a.us < first - 100_000 { audio.removeFirst() }
        }
    }

    // MARK: Saving

    enum Failure: Error, LocalizedError {
        case empty, writer(String)
        var errorDescription: String? {
            switch self {
            case .empty: return "Todavía no hay nada que guardar"
            case .writer(let s): return "No se pudo guardar la repetición: \(s)"
            }
        }
    }

    /// Writes what is held now to an MP4 (H.264 copied, AAC copied). Returns its duration.
    func save(to url: URL) async throws -> Double {
        lock.lock()
        let frames = video
        let sound = audio
        lock.unlock()
        guard let first = frames.first, first.flags & VideoPacket.flagKeyframe != 0,
              let vfd = AnnexB.formatDescription(AnnexB.parse(first.data, codec: .h264).parameterSets, codec: .h264) else { throw Failure.empty }
        let base = first.captureTimeUs
        func time(_ us: Int64) -> CMTime { CMTime(value: max(us - base, 0), timescale: 1_000_000) }

        let videoSamples: [CMSampleBuffer] = frames.compactMap { p in
            let parsed = AnnexB.parse(p.data, codec: .h264)
            return AnnexB.sampleBuffer(parsed.slices, format: vfd, pts: time(p.captureTimeUs), keyframe: p.flags & VideoPacket.flagKeyframe != 0)
        }
        var audioSamples: [CMSampleBuffer] = []
        var afd: CMAudioFormatDescription?
        if let cfg = sound.last?.config, let (rate, ch) = AudioSpecificConfig.parse(cfg) {
            afd = StreamRecorder.aacFormat(AudioTrackSpec(config: cfg, sampleRate: rate, channels: ch))
            if let afd {
                audioSamples = sound.filter { $0.config == cfg && $0.us >= base }.compactMap {
                    StreamRecorder.aacSampleBuffer($0.data, format: afd, pts: time($0.us))
                }
            }
        }

        try? FileManager.default.removeItem(at: url)
        let w: AVAssetWriter
        do { w = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch { throw Failure.writer(error.localizedDescription) }
        let vin = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: vfd)
        vin.expectsMediaDataInRealTime = false
        w.add(vin)
        var ain: AVAssetWriterInput?
        if let afd, !audioSamples.isEmpty {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: afd)
            a.expectsMediaDataInRealTime = false
            w.add(a)
            ain = a
        }
        guard w.startWriting() else { throw Failure.writer(w.error?.localizedDescription ?? "?") }
        w.startSession(atSourceTime: .zero)
        // Each track is fed when the writer asks for it, so it can interleave them itself.
        let group = DispatchGroup()
        Self.feed(vin, videoSamples, group: group, label: "pv-replay-video")
        if let ain { Self.feed(ain, audioSamples, group: group, label: "pv-replay-audio") }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in group.notify(queue: .global()) { c.resume() } }
        await w.finishWriting()
        guard w.status == .completed else { throw Failure.writer(w.error?.localizedDescription ?? "estado \(w.status.rawValue)") }
        return Double((frames.last?.captureTimeUs ?? base) - base) / 1_000_000
    }

    private static func feed(_ input: AVAssetWriterInput, _ samples: [CMSampleBuffer], group: DispatchGroup, label: String) {
        group.enter()
        var i = 0
        var done = false
        let q = DispatchQueue(label: label)
        input.requestMediaDataWhenReady(on: q) {
            guard !done else { return }
            while input.isReadyForMoreMediaData && i < samples.count {
                if !input.append(samples[i]) { i = samples.count; break }
                i += 1
            }
            if i >= samples.count {
                done = true
                input.markAsFinished()
                group.leave()
            }
        }
    }
}
#endif
