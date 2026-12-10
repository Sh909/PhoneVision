#if os(macOS)
import Foundation
import CoreImage
import CoreVideo
import Vision
import QuartzCore
import Compression

/// Background effects in the style of a "broadcast" app, done on the Mac with the iPhone's main
/// camera: person segmentation (Vision, Neural Engine) + compositing (Core Image, GPU).
enum BackgroundMode: String, CaseIterable, Identifiable {
    case off = "Normal", blur = "Desenfocar", color = "Color", image = "Imagen"
    var id: String { rawValue }
}

enum SegmentationQuality: String, CaseIterable, Identifiable {
    case fast = "Rápida", balanced = "Equilibrada"
    var id: String { rawValue }
    var vision: VNGeneratePersonSegmentationRequest.QualityLevel { self == .fast ? .fast : .balanced }
}

/// Who computes "what is person": the Mac (from the decoded video) or the iPhone (from the
/// uncompressed frame), optionally refined with the dual camera's depth, or a chroma key
/// (a real green or blue backdrop).
enum MaskSource: String, CaseIterable, Identifiable {
    case mac = "Mac", phone = "iPhone", phoneDepth = "iPhone + prof.", chroma = "Croma"
    var id: String { rawValue }
    /// Shown in the panel (the raw value is what the settings store).
    var label: String { self == .phoneDepth ? "Profundidad" : rawValue }
}

/// Diagnostics: show the result, the mask, or the depth map.
enum BackgroundView: String, CaseIterable, Identifiable {
    case result = "Resultado", mask = "Máscara", depth = "Profundidad"
    var id: String { rawValue }
}

struct BackgroundConfig {
    var mode: BackgroundMode = .off
    /// 0…1
    var blurAmount: Double = 0.6
    var color: (r: Double, g: Double, b: Double) = (0, 0.8, 0.2)
    var image: CIImage?
    var quality: SegmentationQuality = .balanced
    /// 0…1: softness of the person's outline.
    var edgeSoftness: Double = 0.3
    var source: MaskSource = .mac
    var view: BackgroundView = .result
    var chroma = ChromaSettings()

    var active: Bool { mode != .off && (mode != .image || image != nil) }

    /// Nothing to do: blur at 0 % on the result leaves the picture as it is.
    var leavesPictureUntouched: Bool { mode == .blur && view == .result && BlurPlan.make(amount: blurAmount, shortSide: 1080) == nil }
}

/// How the background blur is done: on a smaller copy only when the blur is strong enough to
/// hide the lost detail (cheaper, same look); light blurs at full resolution.
struct BlurPlan: Equatable {
    /// Size of the copy that is blurred (1 = full resolution).
    var scale: CGFloat
    /// Gaussian sigma on that copy.
    var sigma: CGFloat

    /// `amount` 0…1 (the slider), `shortSide` of the frame in pixels. Nil = no blur at all
    /// (the slider shows 0 %). Strength in full-resolution pixels: up to 80 at 1080p, the
    /// same look at other sizes.
    static func make(amount: Double, shortSide: CGFloat) -> BlurPlan? {
        guard amount >= 0.005 else { return nil }
        let full = CGFloat(min(amount, 1)) * 80 * max(shortSide, 1) / 1080
        let scale = min(1, max(0.25, 8 / full))
        return BlurPlan(scale: scale, sigma: full * scale)
    }
}

/// Live numbers of the shared processing (shown in the card).
struct AuxStats {
    var macMs: Double?
    var maskFps: Double = 0
    var depthFps: Double = 0
    var phoneMaskMs: Double?
    var phoneDepthMs: Double?
    var kbps: Double = 0
    /// Average |capture time of the frame − capture time of the mask used|.
    var maskOffsetMs: Double?
    var personDisparity: Double?
    var maskSize: String?
    var depthSize: String?
    var note: String?
    /// The iPhone's mask is missing (old app, test pattern, connection hiccup): the Mac computes it.
    var usingMacFallback = false
}

/// Turns a decoded frame (sensor orientation) into an upright, processed BGRA frame.
/// Runs synchronously on the decode queue; keeps the last mask for frames without one.
final class BackgroundProcessor: @unchecked Sendable {
    private struct AuxImage {
        let captureUs: Int64
        let width: Int
        let height: Int
        let rotation: Int
        let bytes: Data
        let minValue: Float
        let maxValue: Float
    }

    private let lock = NSLock()
    private var config = BackgroundConfig()
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let handler = VNSequenceRequestHandler()
    private var request = VNGeneratePersonSegmentationRequest()
    private let keyer = ChromaKeyer()

    /// The chroma key settings while the mask comes from a chroma key (the presenter cut-out
    /// uses them too), else nil.
    var chromaKey: ChromaSettings? {
        lock.lock(); defer { lock.unlock() }
        return config.source == .chroma ? config.chroma : nil
    }
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private var lastMask: CIImage?
    private var timings: [Double] = []

    // iPhone data (masks and disparity), newest last.
    private var masks: [AuxImage] = []
    private var depths: [AuxImage] = []
    private var maskArrivals: [Int64] = []
    private var depthArrivals: [Int64] = []
    private var byteArrivals: [(Int64, Int)] = []
    private var phoneMaskUs: [Int] = []
    private var phoneDepthUs: [Int] = []
    private var offsets: [Double] = []
    private var note: String?
    private var personDisparity: Double?
    private var depthFrames = 0
    private var fallback = false

    /// Something to do (blur at 0 % is not: the picture passes through untouched).
    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return config.active && !config.leavesPictureUntouched }

    /// Average processing time (ms) of the last frames.
    var averageMs: Double? {
        lock.lock(); defer { lock.unlock() }
        return Self.mean(timings)
    }

    var stats: AuxStats {
        let now = monotonicTimeUs()
        lock.lock(); defer { lock.unlock() }
        var s = AuxStats()
        s.macMs = Self.mean(timings)
        s.maskFps = Double(maskArrivals.filter { now - $0 < 2_000_000 }.count) / 2
        s.depthFps = Double(depthArrivals.filter { now - $0 < 2_000_000 }.count) / 2
        s.kbps = Double(byteArrivals.filter { now - $0.0 < 2_000_000 }.reduce(0) { $0 + $1.1 }) / 2 / 1024
        s.phoneMaskMs = Self.mean(phoneMaskUs.map { Double($0) / 1000 })
        s.phoneDepthMs = Self.mean(phoneDepthUs.map { Double($0) / 1000 })
        s.maskOffsetMs = Self.mean(offsets)
        s.maskSize = masks.last.map { "\($0.width)×\($0.height)" }
        s.depthSize = depths.last.map { "\($0.width)×\($0.height)" }
        s.note = note
        s.personDisparity = personDisparity
        s.usingMacFallback = fallback
        return s
    }

    func configure(_ c: BackgroundConfig) {
        lock.lock()
        if c.source != config.source || !c.active {
            lastMask = nil
            personDisparity = nil
            fallback = false
            timings.removeAll()
            offsets.removeAll()
            note = nil
        }
        config = c
        lock.unlock()
    }

    // MARK: iPhone data

    /// Called on the connection's reader thread.
    func receive(_ a: AuxFrame) {
        let now = monotonicTimeUs()
        if a.kind == AuxFrame.kindNote {
            lock.lock(); note = a.note; lock.unlock()
            return
        }
        guard a.width > 0, a.height > 0, a.width * a.height <= 4096 * 4096,
              let raw = Self.decompress(a.data, size: a.width * a.height) else { return }
        let img = AuxImage(captureUs: a.captureTimeUs, width: a.width, height: a.height, rotation: a.rotation,
                           bytes: raw, minValue: a.minValue, maxValue: a.maxValue)
        lock.lock()
        byteArrivals.append((now, a.data.count))
        byteArrivals.removeAll { now - $0.0 > 2_000_000 }
        if a.kind == AuxFrame.kindPersonMask {
            masks.append(img); if masks.count > 12 { masks.removeFirst() }
            maskArrivals.append(now); maskArrivals.removeAll { now - $0 > 2_000_000 }
            phoneMaskUs.append(a.processingUs); if phoneMaskUs.count > 60 { phoneMaskUs.removeFirst() }
        } else if a.kind == AuxFrame.kindDisparity {
            depths.append(img); if depths.count > 12 { depths.removeFirst() }
            depthArrivals.append(now); depthArrivals.removeAll { now - $0 > 2_000_000 }
            phoneDepthUs.append(a.processingUs); if phoneDepthUs.count > 60 { phoneDepthUs.removeFirst() }
        }
        lock.unlock()
    }

    /// The entry closest in capture time (they share the phone's clock with the video).
    private func nearest(_ list: [AuxImage], _ captureUs: Int64) -> AuxImage? {
        list.min { abs($0.captureUs - captureUs) < abs($1.captureUs - captureUs) }
    }

    // MARK: Processing

    /// `rotation`: clockwise degrees that make the frame upright. Returns the upright result,
    /// or nil when the effect is off (or processing failed: the caller shows the original).
    /// `phoneData`: false for frames that do not come from the iPhone (the Mac camera): the
    /// mask is then always computed here.
    func process(_ pb: CVPixelBuffer, rotation: Int, captureUs: Int64, phoneData: Bool = true) -> CVPixelBuffer? {
        lock.lock()
        var c = config
        if !phoneData && c.source != .chroma { c.source = .mac }
        // An iPhone mask more than 0.5 s away from this frame is stale: compute here instead.
        let maskEntry = c.source == .mac || c.source == .chroma ? nil : nearest(masks, captureUs).flatMap { abs($0.captureUs - captureUs) < 500_000 ? $0 : nil }
        let depthEntry = c.source == .phoneDepth ? nearest(depths, captureUs).flatMap { abs($0.captureUs - captureUs) < 500_000 ? $0 : nil } : nil
        let useMac = c.source == .mac || (c.source != .chroma && maskEntry == nil)
        fallback = c.source != .mac && c.source != .chroma && maskEntry == nil
        depthFrames += 1
        let refreshLevel = personDisparity == nil || depthFrames % 3 == 0
        let previousLevel = personDisparity
        if let maskEntry {
            offsets.append(Double(abs(maskEntry.captureUs - captureUs)) / 1000)
            if offsets.count > 60 { offsets.removeFirst() }
        }
        lock.unlock()
        guard c.active, !c.leavesPictureUntouched else { return nil }
        let t0 = CACurrentMediaTime()

        // 1. Upright source (Vision segments people best when they stand up in the image).
        var src = CIImage(cvPixelBuffer: pb).oriented(Self.orientation(rotation))
        src = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
        let extent = src.extent

        // 2. Person mask: computed here, or the iPhone's for this frame.
        var mask: CIImage? = nil
        if c.source == .chroma {
            // Chroma key: the backdrop's colour is the mask; the person loses its colour cast.
            let keyed = keyer.apply(src, c.chroma)
            mask = keyed.mask
            src = keyed.picture
        } else if useMac {
            if request.qualityLevel != c.quality.vision { request = VNGeneratePersonSegmentationRequest() }
            request.qualityLevel = c.quality.vision
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            if (try? handler.perform([request], on: src)) != nil, let m = request.results?.first?.pixelBuffer {
                mask = Self.fit(CIImage(cvPixelBuffer: m), to: extent)
            }
        } else if let e = maskEntry {
            // The phone made it upright with its own rotation; ours may add the user's turn.
            mask = Self.fit(Self.image(e).oriented(Self.orientation(rotation - e.rotation)), to: extent)
        }
        if mask == nil { mask = lastMask }
        guard var personMask = mask else { return nil }
        lock.lock(); lastMask = personMask; lock.unlock()

        // 3. Depth: keep only what is about as close as the person (drops the chair behind a
        //    shoulder), and blur the background more the farther it is.
        var farness: CIImage? = nil
        var depthView: CIImage? = nil
        if let e = depthEntry {
            let d = Self.fit(Self.image(e).oriented(Self.orientation(rotation)), to: extent)
            depthView = d
            // The person's distance changes slowly: measure it every third frame (each measure
            // waits for the GPU) and smooth it, which also keeps the cut from flickering.
            var level = previousLevel
            if refreshLevel, let measured = personLevel(depth: d, mask: personMask) {
                level = previousLevel.map { $0 * 0.6 + measured * 0.4 } ?? measured
                lock.lock(); personDisparity = level; lock.unlock()
            }
            if let pd = level {
                // pd = the person's farthest part. Keep everything at least that close (an arm
                // reaching to the camera is fine), drop what is clearly behind (wall, chair).
                let near = Self.ramp(d, from: pd - 0.14, to: pd - 0.06)
                personMask = personMask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: near])
                    .cropped(to: extent)
                farness = Self.ramp(d, from: pd - 0.02, to: pd - 0.14)
            }
        }
        if c.edgeSoftness > 0 {
            personMask = personMask.clampedToExtent()
                .applyingGaussianBlur(sigma: 1 + c.edgeSoftness * 6)
                .cropped(to: extent)
        }

        // 4. Background.
        let output: CIImage
        switch c.view {
        case .mask:
            output = personMask
        case .depth:
            output = depthView ?? CIImage(color: .black).cropped(to: extent)
        case .result:
            let background: CIImage
            switch c.mode {
            case .blur:
                // Strong blurs on a reduced copy (much cheaper, same look), scaled back up.
                guard let plan = BlurPlan.make(amount: c.blurAmount, shortSide: min(extent.width, extent.height)) else { return nil }
                let k = plan.scale
                let small = k < 1 ? src.transformed(by: CGAffineTransform(scaleX: k, y: k)) : src
                let sigma = plan.sigma
                let blurred: CIImage
                if let farness {
                    // Variable blur: none next to the person, full at the far wall (like a lens).
                    let farSmall = farness.transformed(by: CGAffineTransform(scaleX: k, y: k))
                    blurred = small.clampedToExtent().applyingFilter("CIMaskedVariableBlur", parameters: [
                        "inputMask": farSmall.clampedToExtent(), kCIInputRadiusKey: sigma * 1.4,
                    ])
                } else {
                    blurred = small.clampedToExtent().applyingGaussianBlur(sigma: sigma)
                }
                background = blurred.cropped(to: small.extent)
                    .transformed(by: CGAffineTransform(scaleX: 1 / k, y: 1 / k))
                    .cropped(to: extent)
            case .color:
                background = CIImage(color: CIColor(red: c.color.r, green: c.color.g, blue: c.color.b)).cropped(to: extent)
            case .image:
                guard let img = c.image else { return nil }
                // Aspect fill, centred.
                let s = max(extent.width / img.extent.width, extent.height / img.extent.height)
                var bg = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
                bg = bg.transformed(by: CGAffineTransform(translationX: (extent.width - bg.extent.width) / 2 - bg.extent.minX,
                                                          y: (extent.height - bg.extent.height) / 2 - bg.extent.minY))
                background = bg.cropped(to: extent)
            case .off:
                return nil
            }
            output = src.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: personMask,
            ])
        }

        // 5. Render into a BGRA IOSurface buffer.
        guard let out = makeBuffer(extent.size) else { return nil }
        context.render(output, to: out, bounds: extent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let ms = (CACurrentMediaTime() - t0) * 1000
        lock.lock()
        timings.append(ms)
        if timings.count > 60 { timings.removeFirst(timings.count - 60) }
        lock.unlock()
        return out
    }

    /// Disparity (0…1) of the person's farthest part: minimum under a shrunken mask (the
    /// mask's soft edge would otherwise pick up the wall), on a small copy.
    private func personLevel(depth: CIImage, mask: CIImage) -> Double? {
        let k = 160 / max(depth.extent.width, 1)
        let t = CGAffineTransform(scaleX: k, y: k)
        let d = depth.transformed(by: t)
        let small = d.extent
        let m = mask.transformed(by: t).clampedToExtent()
            .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: 3])
            .cropped(to: small)
        let core = Self.ramp(m, from: 0.6, to: 0.7) // solid person only
        // Outside the person: white (1), so the minimum is taken over the person.
        let masked = d.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .white).cropped(to: small), kCIInputMaskImageKey: core,
        ])
        func reduce(_ filter: String, _ img: CIImage) -> Double {
            let r = img.applyingFilter(filter, parameters: [kCIInputExtentKey: CIVector(cgRect: small)])
            var px = [Float](repeating: 0, count: 4)
            context.render(r, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: nil)
            return Double(px[0])
        }
        guard reduce("CIAreaAverage", core) > 0.02 else { return nil }
        let v = reduce("CIAreaMinimum", masked)
        return v < 0.999 ? v : nil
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

    /// 8-bit grey image from the iPhone (rows top to bottom).
    private static func image(_ e: AuxImage) -> CIImage {
        CIImage(bitmapData: e.bytes, bytesPerRow: e.width, size: CGSize(width: e.width, height: e.height),
                format: .L8, colorSpace: nil)
    }

    /// Moves to the origin and stretches to `extent` (same aspect as the frame).
    private static func fit(_ img: CIImage, to extent: CGRect) -> CIImage {
        let i = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        return i.transformed(by: CGAffineTransform(scaleX: extent.width / i.extent.width, y: extent.height / i.extent.height))
            .cropped(to: extent)
    }

    /// Linear 0→1 between `from` and `to` (clamped), on all colour channels; `to < from` inverts.
    private static func ramp(_ img: CIImage, from a: Double, to b: Double) -> CIImage {
        let span = b - a
        guard abs(span) > 0.0001 else { return img }
        let scale = CGFloat(1 / span), bias = CGFloat(-a / span)
        let v = CIVector(x: scale, y: 0, z: 0, w: 0)
        let biasVector = CIVector(x: bias, y: bias, z: bias, w: 1)
        return img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": v, "inputGVector": v, "inputBVector": v,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": biasVector,
        ]).applyingFilter("CIColorClamp")
    }

    /// Raw LZFSE (what the phone's Compression framework writes) of exactly `size` bytes.
    private static func decompress(_ data: Data, size: Int) -> Data? {
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_LZFSE)
            }
        }
        return n == size ? out : nil
    }

    private static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    private func makeBuffer(_ size: CGSize) -> CVPixelBuffer? {
        if size != poolSize || pool == nil {
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
            poolSize = size
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        return out
    }
}
#endif
