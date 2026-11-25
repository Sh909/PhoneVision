#if os(iOS)
import Foundation
import AVFoundation
import CoreImage
import Vision

/// Work shared with the Mac's background effect, done on the phone from the uncompressed
/// camera frame: the person mask (Vision, Neural Engine) and the dual-camera disparity map.
/// Results go out as `AuxFrame`s carrying the frame's capture time. Never blocks the video
/// queue: a frame that arrives while the previous mask is still being computed is skipped.
final class AuxProcessor: @unchecked Sendable {
    var send: ((AuxFrame) -> Void)?

    private let lock = NSLock()
    private var request = AuxRequest()
    private var busy = false
    private let maskQueue = DispatchQueue(label: "pv-aux-mask", qos: .userInitiated)
    private let handler = VNSequenceRequestHandler()
    private var segmentation = VNGeneratePersonSegmentationRequest()
    private var masks = 0, skipped = 0, depths = 0
    private var maskUs: [Int] = []

    var wanted: AuxRequest { lock.lock(); defer { lock.unlock() }; return request }

    func setRequest(_ r: AuxRequest) {
        lock.lock()
        request = r
        masks = 0; skipped = 0; depths = 0; maskUs.removeAll()
        lock.unlock()
        Log.info("Aux request mask=\(r.personMask) depth=\(r.depth) quality=\(r.quality)")
    }

    func note(_ text: String) {
        Log.info("Aux note: \(text)")
        send?(AuxFrame(kind: AuxFrame.kindNote, note: text))
    }

    // MARK: Person mask

    func submitVideo(_ pb: CVPixelBuffer, pts: CMTime, rotation: Int) {
        lock.lock()
        guard request.personMask else { lock.unlock(); return }
        if busy { skipped += 1; lock.unlock(); return }
        busy = true
        let quality = request.quality
        lock.unlock()
        let captureUs = pts.safeMicroseconds
        maskQueue.async { [self] in
            defer { lock.lock(); busy = false; lock.unlock() }
            let t0 = monotonicTimeUs()
            // Vision segments people best upright: orient first, tell the Mac which rotation was applied.
            let image = CIImage(cvPixelBuffer: pb).oriented(Self.orientation(rotation))
            let level: VNGeneratePersonSegmentationRequest.QualityLevel = quality == 0 ? .fast : .balanced
            if segmentation.qualityLevel != level { segmentation = VNGeneratePersonSegmentationRequest() }
            segmentation.qualityLevel = level
            segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
            guard (try? handler.perform([segmentation], on: image)) != nil,
                  let mask = segmentation.results?.first?.pixelBuffer,
                  let (w, h, packed) = Self.pack8(mask) else { return }
            guard let compressed = try? (packed as NSData).compressed(using: .lzfse) as Data else { return }
            let us = Int(monotonicTimeUs() - t0)
            send?(AuxFrame(kind: AuxFrame.kindPersonMask, captureTimeUs: captureUs, width: w, height: h,
                           rotation: rotation, data: compressed, processingUs: us))
            lock.lock()
            masks += 1
            maskUs.append(us)
            if maskUs.count > 90 { maskUs.removeFirst(maskUs.count - 90) }
            let log = masks % 150 == 0
            let avg = maskUs.reduce(0, +) / max(1, maskUs.count)
            let sk = skipped
            lock.unlock()
            if log {
                Log.info("Aux mask \(w)x\(h) avg \(avg / 1000) ms, \(compressed.count) B, sent \(masks), skipped \(sk), thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
            }
        }
    }

    // MARK: Disparity

    /// Called on the depth queue. The map stays in sensor orientation (like the video).
    func submitDepth(_ depth: AVDepthData, timestamp: CMTime) {
        lock.lock()
        let on = request.depth
        lock.unlock()
        guard on else { return }
        let t0 = monotonicTimeUs()
        let disparity = depth.depthDataType == kCVPixelFormatType_DisparityFloat32 ? depth
            : depth.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        let map = disparity.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let stride = CVPixelBufferGetBytesPerRow(map) / 4
        guard let base = CVPixelBufferGetBaseAddress(map)?.assumingMemoryBound(to: Float32.self) else { return }
        // Robust range (ignores holes / infinities), then 0…255 with near = bright.
        var lo = Float.greatestFiniteMagnitude, hi: Float = 0
        for y in Swift.stride(from: 0, to: h, by: 2) {
            for x in Swift.stride(from: 0, to: w, by: 2) {
                let v = base[y * stride + x]
                if v.isFinite && v > 0 { lo = min(lo, v); hi = max(hi, v) }
            }
        }
        guard hi > lo else { return }
        var bytes = [UInt8](repeating: 0, count: w * h)
        let scale = 255 / (hi - lo)
        for y in 0..<h {
            for x in 0..<w {
                let v = base[y * stride + x]
                bytes[y * w + x] = v.isFinite && v > 0 ? UInt8(max(0, min(255, (v - lo) * scale))) : 0
            }
        }
        guard let compressed = try? (Data(bytes) as NSData).compressed(using: .lzfse) as Data else { return }
        let us = Int(monotonicTimeUs() - t0)
        send?(AuxFrame(kind: AuxFrame.kindDisparity, captureTimeUs: timestamp.safeMicroseconds, width: w, height: h,
                       rotation: 0, data: compressed, minValue: lo, maxValue: hi, processingUs: us))
        lock.lock(); depths += 1; let n = depths; lock.unlock()
        if n % 150 == 1 {
            Log.info("Aux depth \(w)x\(h) type \(depth.depthDataType) quality \(depth.depthDataQuality.rawValue) range \(lo)…\(hi) \(us / 1000) ms \(compressed.count) B")
        }
    }

    // MARK: Helpers

    static func orientation(_ rotation: Int) -> CGImagePropertyOrientation {
        switch ((rotation % 360) + 360) % 360 {
        case 90: return .right
        case 180: return .down
        case 270: return .left
        default: return .up
        }
    }

    /// OneComponent8 buffer → tightly packed rows.
    private static func pack8(_ pb: CVPixelBuffer) -> (Int, Int, Data)? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        var out = Data(count: w * h)
        out.withUnsafeMutableBytes { dst in
            for y in 0..<h { memcpy(dst.baseAddress! + y * w, base + y * row, w) }
        }
        return (w, h, out)
    }
}
#endif
