#if os(iOS)
import Foundation
import CoreMedia
import CoreVideo
import AVFoundation

/// Synthetic NV12 frames (colour bars, a moving bar and a binary frame counter), used when the
/// device has no camera (Simulator) so the whole pipeline (encoder, network, desktop) can be
/// tested without hardware.
final class TestPattern: @unchecked Sendable {
    static let cameraId = "pv-test-pattern"
    static let descriptor = CameraDescriptor(id: cameraId, facing: .external, name: String(localized: "Patrón de prueba"))

    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var frame: Int = 0
    private let queue = DispatchQueue(label: "pv-test-pattern", qos: .userInteractive)

    func start(width: Int, height: Int, fps: Int, sink: @escaping (CVPixelBuffer, CMTime) -> Void) {
        stop()
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(max(fps, 1)), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            guard let self, let pb = self.render(width: width, height: height) else { return }
            sink(pb, CMClockGetTime(CMClockGetHostTimeClock()))
        }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
        toneTimer?.cancel()
        toneTimer = nil
    }

    private var toneTimer: DispatchSourceTimer?
    private var phase = 0.0

    /// 440 Hz beep (0.2 s every second) in place of the microphone, 20 ms blocks at 48 kHz.
    func startTone(_ sink: @escaping (AVAudioPCMBuffer, Int64) -> Void) {
        toneTimer?.cancel()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let block = 960
        var startUs: Int64?
        var produced: Int64 = 0
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 0.02, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            guard let self, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)) else { return }
            let now = monotonicTimeUs()
            if startUs == nil { startUs = now }
            // Keep up with real time (produce as many blocks as elapsed).
            while startUs! + produced * 1_000_000 / 48_000 <= now {
                buf.frameLength = AVAudioFrameCount(block)
                let ch = buf.floatChannelData![0]
                for i in 0..<block {
                    let n = produced + Int64(i)
                    let on = (n % 48_000) < 9_600
                    ch[i] = on ? Float(sin(self.phase) * 0.3) : 0
                    self.phase += 2 * .pi * 440 / 48_000
                }
                sink(buf, startUs! + produced * 1_000_000 / 48_000)
                produced += Int64(block)
            }
        }
        t.resume()
        toneTimer = t
    }

    private var yRow: [UInt8] = []
    private var uvRow: [UInt8] = []
    private let frameLock = NSLock()
    private var lastFrameValue: CVPixelBuffer?
    /// Read by the photo queue while the pattern queue renders.
    var lastFrame: CVPixelBuffer? { frameLock.withLock { lastFrameValue } }

    private func render(width: Int, height: Int) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let pb = out else { return nil }
        frame += 1
        // Colour bars (Y, Cb, Cr): white, yellow, cyan, green, magenta, red, blue, black.
        let bars: [(UInt8, UInt8, UInt8)] = [(235, 128, 128), (210, 16, 146), (170, 166, 16), (145, 54, 34),
                                             (106, 202, 222), (81, 90, 240), (41, 240, 110), (16, 128, 128)]
        if yRow.count != width {
            yRow = (0..<width).map { bars[$0 * bars.count / width].0 }
            uvRow = (0..<width).map { i in
                let b = bars[(i & ~1) * bars.count / width]
                return i % 2 == 0 ? b.1 : b.2
            }
        }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        yRow.withUnsafeBufferPointer { row in
            for r in 0..<height { memcpy(y + r * yStride, row.baseAddress!, width) }
        }
        uvRow.withUnsafeBufferPointer { row in
            for r in 0..<(height / 2) { memcpy(uv + r * uvStride, row.baseAddress!, width) }
        }
        // Moving white bar.
        let barX = (frame * 8) % max(width - 24, 1)
        for r in 0..<height { memset(y + r * yStride + barX, 235, 24) }
        // Frame counter as 16 binary squares along the bottom (latency/frame checks).
        let size = max(8, width / 40)
        for bit in 0..<16 where bit * size * 2 + size <= width {
            let value: Int32 = (frame >> bit) & 1 == 1 ? 235 : 16
            for r in max(0, height - size * 2)..<max(0, height - size) {
                memset(y + r * yStride + bit * size * 2, value, size)
            }
        }
        frameLock.withLock { lastFrameValue = pb }
        return pb
    }
}

extension CameraStreamer {
    /// Stream from the synthetic pattern instead of a camera.
    func startTestPattern(_ c: StreamConfig, pattern: TestPattern) throws -> StreamStarted {
        let w = max(c.width, c.height) & ~1, h = min(c.width, c.height) & ~1
        let fps = max(1, min(c.fps, 60))
        let enc: VideoEncoder
        do {
            enc = try VideoEncoder(codec: c.codec, width: w, height: h, fps: fps, bitrate: c.bitrateBps,
                                   keyframeIntervalSec: c.keyframeIntervalSec) { [weak self] p in self?.output?.cameraPacket(p) }
        } catch {
            throw CameraError(code: .encoderFailure, message: error.localizedDescription)
        }
        pattern.start(width: w, height: h, fps: fps) { pb, t in enc.encode(pb, captureTime: t) }
        installTestEncoder(enc)
        if c.audio {
            let audio = AudioEncoder { [weak self] p in self?.output?.cameraAudio(p) }
            installTestAudio(audio)
            pattern.startTone { buf, t in audio.encode(buf, ptsUs: t) }
        }
        // Diagnostics: PV_DIAG_ROTATION=90 pretends the frame needs that clockwise rotation.
        let rotation = Int(ProcessInfo.processInfo.environment["PV_DIAG_ROTATION"] ?? "") ?? UserDefaults.standard.integer(forKey: "PV_DIAG_ROTATION")
        Log.info("Test pattern rotation=\(rotation)")
        return StreamStarted(codec: c.codec, width: w, height: h, fps: fps, bitrateBps: c.bitrateBps,
                             sensorOrientation: rotation, cameraId: TestPattern.cameraId, lensFacing: "external")
    }
}
#endif
