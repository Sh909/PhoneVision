#if os(iOS)
import Foundation
import AVFoundation
import CoreImage
import Vision
import Accelerate
import Compression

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

    private var depthFloats: [Float] = []
    private var depthBytes: [UInt8] = []
    private var depthScratch = Data()

    /// Called on the depth queue. The map stays in sensor orientation (like the video).
    /// Accelerate only: half floats → floats (vImage), range (vDSP), floats → 8 bits (vImage).
    func submitDepth(_ depth: AVDepthData, timestamp: CMTime) {
        lock.lock()
        let on = request.depth
        lock.unlock()
        guard on else { return }
        let t0 = monotonicTimeUs()
        var d = depth
        let type = d.depthDataType
        if type != kCVPixelFormatType_DisparityFloat16 && type != kCVPixelFormatType_DisparityFloat32 {
            d = d.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat16)
        }
        let map = d.depthDataMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), n = w * h
        guard let base = CVPixelBufferGetBaseAddress(map) else { CVPixelBufferUnlockBaseAddress(map, .readOnly); return }
        if depthFloats.count != n { depthFloats = [Float](repeating: 0, count: n); depthBytes = [UInt8](repeating: 0, count: n) }
        var src = vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w),
                                rowBytes: CVPixelBufferGetBytesPerRow(map))
        depthFloats.withUnsafeMutableBytes { f in
            var dst = vImage_Buffer(data: f.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            if d.depthDataType == kCVPixelFormatType_DisparityFloat16 {
                vImageConvert_Planar16FtoPlanarF(&src, &dst, vImage_Flags(kvImageNoFlags))
            } else {
                vImageCopyBuffer(&src, &dst, 4, vImage_Flags(kvImageNoFlags))
            }
        }
        CVPixelBufferUnlockBaseAddress(map, .readOnly)
        // Filtering is on (no holes); clip anyway so a stray NaN/∞ cannot spoil the range.
        var lo: Float = 0, hi: Float = 0, clipLo: Float = 1e-4, clipHi: Float = 1e4
        depthFloats.withUnsafeMutableBufferPointer { f in
            vDSP_vclip(f.baseAddress!, 1, &clipLo, &clipHi, f.baseAddress!, 1, vDSP_Length(n))
            vDSP_minv(f.baseAddress!, 1, &lo, vDSP_Length(n))
            vDSP_maxv(f.baseAddress!, 1, &hi, vDSP_Length(n))
        }
        guard hi > lo else { return }
        // lo…hi → 0…255 (near = bright).
        depthFloats.withUnsafeMutableBytes { f in
            depthBytes.withUnsafeMutableBytes { b in
                var fs = vImage_Buffer(data: f.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                var bs = vImage_Buffer(data: b.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                vImageConvert_PlanarFtoPlanar8(&fs, &bs, hi, lo, vImage_Flags(kvImageNoFlags))
            }
        }
        let t1 = monotonicTimeUs()
        guard let compressed = Self.compress(depthBytes, scratch: &depthScratch) else { return }
        let us = Int(monotonicTimeUs() - t0)
        send?(AuxFrame(kind: AuxFrame.kindDisparity, captureTimeUs: timestamp.safeMicroseconds, width: w, height: h,
                       rotation: 0, data: compressed, minValue: lo, maxValue: hi, processingUs: us))
        lock.lock(); depths += 1; let count = depths; lock.unlock()
        if count % 150 == 1 {
            Log.info("Aux depth \(w)x\(h) type \(type) convert \(t1 - t0) us total \(us) us \(compressed.count) B")
        }
    }

    /// LZFSE with the Compression framework's buffer API (no NSData round trip).
    private static func compress(_ bytes: [UInt8], scratch: inout Data) -> Data? {
        if scratch.count < bytes.count + 1024 { scratch = Data(count: bytes.count + 1024) }
        let size = scratch.withUnsafeMutableBytes { dst in
            bytes.withUnsafeBufferPointer { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.baseAddress!, src.count, nil, COMPRESSION_LZFSE)
            }
        }
        // A copy of the compressed bytes only: a slice would share the scratch buffer, and the
        // next map would then copy all of it before writing.
        return size > 0 ? scratch.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: size) } : nil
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
