#if os(macOS)
import Foundation
import CoreImage
import CoreVideo
import Vision
import QuartzCore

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

struct BackgroundConfig {
    var mode: BackgroundMode = .off
    /// 0…1
    var blurAmount: Double = 0.6
    var color: (r: Double, g: Double, b: Double) = (0, 0.8, 0.2)
    var image: CIImage?
    var quality: SegmentationQuality = .balanced
    /// 0…1: softness of the person's outline.
    var edgeSoftness: Double = 0.3

    var active: Bool { mode != .off && (mode != .image || image != nil) }
}

/// Turns a decoded frame (sensor orientation) into an upright, processed BGRA frame.
/// Runs synchronously on the decode queue; keeps the last mask for frames where Vision fails.
final class BackgroundProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private var config = BackgroundConfig()
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let handler = VNSequenceRequestHandler()
    private var request = VNGeneratePersonSegmentationRequest()
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private var lastMask: CIImage?
    private var timings: [Double] = []

    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return config.active }

    /// Average processing time (ms) of the last frames.
    var averageMs: Double? {
        lock.lock(); defer { lock.unlock() }
        return timings.isEmpty ? nil : timings.reduce(0, +) / Double(timings.count)
    }

    func configure(_ c: BackgroundConfig) {
        lock.lock()
        config = c
        if !c.active { lastMask = nil; timings.removeAll() }
        lock.unlock()
    }

    /// `rotation`: clockwise degrees that make the frame upright. Returns the upright result,
    /// or nil when the effect is off (or processing failed: the caller shows the original).
    func process(_ pb: CVPixelBuffer, rotation: Int) -> CVPixelBuffer? {
        lock.lock()
        let c = config
        lock.unlock()
        guard c.active else { return nil }
        let t0 = CACurrentMediaTime()

        // 1. Upright source (Vision segments people best when they stand up in the image).
        let orientation: CGImagePropertyOrientation
        switch ((rotation % 360) + 360) % 360 {
        case 90: orientation = .right
        case 180: orientation = .down
        case 270: orientation = .left
        default: orientation = .up
        }
        var src = CIImage(cvPixelBuffer: pb).oriented(orientation)
        src = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
        let extent = src.extent

        // 2. Person mask.
        if request.qualityLevel != c.quality.vision {
            request = VNGeneratePersonSegmentationRequest()
        }
        request.qualityLevel = c.quality.vision
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        var mask: CIImage? = nil
        if (try? handler.perform([request], on: src)) != nil, let m = request.results?.first?.pixelBuffer {
            let mi = CIImage(cvPixelBuffer: m)
            mask = mi.transformed(by: CGAffineTransform(scaleX: extent.width / mi.extent.width, y: extent.height / mi.extent.height))
        }
        if mask == nil { mask = lastMask }
        guard var personMask = mask else { return nil }
        lock.lock(); lastMask = personMask; lock.unlock()
        if c.edgeSoftness > 0 {
            personMask = personMask.clampedToExtent()
                .applyingGaussianBlur(sigma: 1 + c.edgeSoftness * 6)
                .cropped(to: extent)
        }

        // 3. Background.
        let background: CIImage
        switch c.mode {
        case .blur:
            // Blur a reduced copy (much cheaper, same look) and scale it back up.
            let k: CGFloat = 0.25
            let small = src.transformed(by: CGAffineTransform(scaleX: k, y: k))
            let sigma = 2 + c.blurAmount * 18
            background = small.clampedToExtent().applyingGaussianBlur(sigma: sigma)
                .cropped(to: small.extent)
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

        // 4. Composite and render into a BGRA IOSurface buffer.
        let output = src.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: personMask,
        ])
        guard let out = makeBuffer(extent.size) else { return nil }
        context.render(output, to: out, bounds: extent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let ms = (CACurrentMediaTime() - t0) * 1000
        lock.lock()
        timings.append(ms)
        if timings.count > 60 { timings.removeFirst(timings.count - 60) }
        lock.unlock()
        return out
    }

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
