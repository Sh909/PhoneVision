#if os(macOS)
import Foundation
import CoreImage
import CoreMedia
import CoreVideo

/// What the live stream sends: the program output (whatever the preview shows, scenes, images
/// and texts included), fitted into a fixed size, H.264 (hardware) + AAC, over RTMP.
///
/// Frames arrive from the pipeline at the source's rate and are thinned to the stream's fps.
/// If the network cannot keep up, frames are dropped until the next keyframe (a keyframe is
/// asked for) instead of piling up delay.
final class LiveStreamer: @unchecked Sendable {
    struct Stats { var fps: Double; var kbps: Double; var dropped: Int; var queuedMs: Double }

    let width: Int
    let height: Int
    let fps: Int
    let bitrate: Int
    private let client: RTMPClient
    private let queue = DispatchQueue(label: "pv-live-encode", qos: .userInitiated)
    private let lock = NSLock()
    private var encoder: VideoEncoder?
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private var pool: CVPixelBufferPool?
    private var lastFrameUs: Int64 = 0
    private var busy = false
    private var baseUs: Int64?
    private var sentVideoHeader = false
    private var audioConfig: Data?
    private var sentAudioConfig: Data?
    private var waitingForKeyframe = false
    private var lastVideoMs: UInt32 = 0
    private var lastAudioMs: UInt32 = 0
    private let rate = RateMeter()
    private var dropped = 0

    init(client: RTMPClient, width: Int, height: Int, fps: Int, bitrate: Int) throws {
        self.client = client
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrate = bitrate
        // Keyframe every 2 s (what YouTube and Twitch ask for).
        encoder = try VideoEncoder(codec: .h264, width: width, height: height, fps: fps, bitrate: bitrate,
                                   keyframeIntervalSec: 2) { [weak self] p in self?.encoded(p) }
        encoder?.setBitrate(bitrate)
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
    }

    func stop() {
        lock.lock()
        let e = encoder
        encoder = nil
        lock.unlock()
        e?.invalidate()
    }

    var stats: Stats {
        let now = monotonicTimeUs()
        lock.lock(); defer { lock.unlock() }
        // Queued time ≈ bytes waiting / bitrate.
        let queued = Double(client.pendingBytes) * 8 / Double(max(bitrate, 1)) * 1000
        return Stats(fps: rate.eventsPerSecond(now), kbps: Double(rate.bitsPerSecond(now)) / 1000, dropped: dropped, queuedMs: queued)
    }

    // MARK: Input (pipeline threads)

    /// One output frame (upright) and its time on this Mac's clock.
    func pushVideo(_ pb: CVPixelBuffer, captureUs: Int64) {
        lock.lock()
        let interval = 1_000_000 / Int64(max(fps, 1))
        // Thin to the stream's fps (a little slack so 30 fps sources are not halved).
        guard !busy, captureUs - lastFrameUs >= interval * 8 / 10 else { lock.unlock(); return }
        busy = true
        lastFrameUs = captureUs
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.busy = false; self.lock.unlock() }
            guard let fitted = self.fit(pb) else { return }
            self.lock.lock(); let e = self.encoder; self.lock.unlock()
            e?.encode(fitted, captureTime: CMTime(value: captureUs, timescale: 1_000_000))
        }
    }

    /// One raw AAC frame (this Mac's clock) and the AudioSpecificConfig it belongs to.
    func pushAudio(_ aac: Data, config: Data, captureUs: Int64) {
        lock.lock()
        guard sentVideoHeader, let base = baseUs, captureUs >= base else { audioConfig = config; lock.unlock(); return }
        let needHeader = sentAudioConfig != config
        if needHeader { sentAudioConfig = config; audioConfig = config }
        var ms = UInt32(clamping: (captureUs - base) / 1000)
        if ms < lastAudioMs { ms = lastAudioMs }
        lastAudioMs = ms
        lock.unlock()
        let flags = Self.audioFlags(config)
        if needHeader {
            var h = Data([flags, 0])
            h.append(config)
            client.sendAudio(h, timestampMs: ms)
        }
        var d = Data([flags, 1])
        d.append(aac)
        client.sendAudio(d, timestampMs: ms)
    }

    // MARK: Encoding

    /// The frame letterboxed into the stream size (black bars when the shapes differ).
    private func fit(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let out else { return nil }
        let img = CIImage(cvPixelBuffer: pb)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let s = min(CGFloat(width) / img.extent.width, CGFloat(height) / img.extent.height)
        let w = img.extent.width * s, h = img.extent.height * s
        let placed = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
            .transformed(by: CGAffineTransform(translationX: (CGFloat(width) - w) / 2 - img.extent.minX * s,
                                               y: (CGFloat(height) - h) / 2 - img.extent.minY * s))
        let composed = placed.composited(over: CIImage(color: .black).cropped(to: canvas))
        context.render(composed, to: out, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return out
    }

    private func encoded(_ p: VideoPacket) {
        let keyframe = p.flags & VideoPacket.flagKeyframe != 0
        let parsed = AnnexB.parse(p.data, codec: .h264)
        // Network falling behind (more than ~1.5 s queued): drop until the next keyframe.
        let queuedBytes = client.pendingBytes
        lock.lock()
        if queuedBytes > bitrate / 8 * 3 / 2 && !keyframe {
            waitingForKeyframe = true
        }
        if waitingForKeyframe && !keyframe {
            dropped += 1
            lock.unlock()
            encoder?.requestKeyframe()
            return
        }
        waitingForKeyframe = false
        if !sentVideoHeader {
            guard keyframe, let config = Self.avcConfig(parsed.parameterSets) else { lock.unlock(); return }
            sentVideoHeader = true
            baseUs = p.captureTimeUs
            lock.unlock()
            var h = Data([0x17, 0, 0, 0, 0])
            h.append(config)
            client.sendVideo(h, timestampMs: 0)
            lock.lock()
        }
        let base = baseUs ?? p.captureTimeUs
        var ms = UInt32(clamping: max(p.captureTimeUs - base, 0) / 1000)
        if ms < lastVideoMs { ms = lastVideoMs }
        lastVideoMs = ms
        rate.record(monotonicTimeUs(), bytes: parsed.slices.count)
        lock.unlock()
        var d = Data([keyframe ? 0x17 : 0x27, 1, 0, 0, 0])   // AVC NALU, composition time 0 (no B-frames)
        d.append(parsed.slices)
        client.sendVideo(d, timestampMs: ms)
    }

    /// AVCDecoderConfigurationRecord from SPS and PPS.
    static func avcConfig(_ sets: [Data]) -> Data? {
        guard let sps = sets.first(where: { !$0.isEmpty && $0[$0.startIndex] & 0x1F == 7 }),
              let pps = sets.first(where: { !$0.isEmpty && $0[$0.startIndex] & 0x1F == 8 }), sps.count >= 4 else { return nil }
        var d = Data([1, sps[sps.startIndex + 1], sps[sps.startIndex + 2], sps[sps.startIndex + 3], 0xFF, 0xE1])
        d.appendBE(UInt16(sps.count))
        d.append(sps)
        d.append(1)
        d.appendBE(UInt16(pps.count))
        d.append(pps)
        return d
    }

    /// FLV audio tag flags for AAC (the rate/size bits are fixed for AAC; mono or stereo).
    static func audioFlags(_ config: Data) -> UInt8 {
        let channels = AudioSpecificConfig.parse(config)?.1 ?? 1
        return 0xA0 | 0x0C | 0x02 | (channels > 1 ? 1 : 0)
    }
}
#endif
