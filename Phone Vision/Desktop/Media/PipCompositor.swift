#if os(macOS)
import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo

enum PipCorner: Int, CaseIterable, Identifiable, Codable {
    case topLeft, topRight, bottomLeft, bottomRight
    var id: Int { rawValue }
    var symbol: String {
        switch self {
        case .topLeft: return "↖︎"
        case .topRight: return "↗︎"
        case .bottomLeft: return "↙︎"
        case .bottomRight: return "↘︎"
        }
    }
}

/// Output canvas: a fixed size (like a live-production app) so the recording and the virtual
/// webcam keep their size when scenes switch between a portrait iPhone and a landscape Mac.
enum CanvasSize: String, CaseIterable, Identifiable, Codable {
    case auto = "Automático", landscape1080 = "1920×1080", portrait1080 = "1080×1920", landscape720 = "1280×720"
    var id: String { rawValue }
    var size: CGSize? {
        switch self {
        case .auto: return nil
        case .landscape1080: return CGSize(width: 1920, height: 1080)
        case .portrait1080: return CGSize(width: 1080, height: 1920)
        case .landscape720: return CGSize(width: 1280, height: 720)
        }
    }
}

enum CanvasFit: String, CaseIterable, Identifiable, Codable {
    case fit = "Encajar", fill = "Rellenar", blurred = "Fondo desenfocado"
    var id: String { rawValue }
}

struct CanvasSettings: Equatable, Codable {
    var size: CanvasSize = .auto
    var fit: CanvasFit = .blurred

    /// Where a main picture of `main` size lands on the canvas (centred; same rect in top-left
    /// and bottom-left coordinates). Larger than the canvas when filling.
    static func mainRect(main: CGSize, canvas: CGSize, fit: CanvasFit) -> CGRect {
        guard main.width > 0, main.height > 0 else { return CGRect(origin: .zero, size: canvas) }
        let sx = canvas.width / main.width, sy = canvas.height / main.height
        let s = fit == .fill ? max(sx, sy) : min(sx, sy)
        let w = main.width * s, h = main.height * s
        return CGRect(x: (canvas.width - w) / 2, y: (canvas.height - h) / 2, width: w, height: h)
    }
}

/// Picture in picture: the second source in a small window over the main one.
struct PipSettings: Equatable, Codable {
    var enabled = false
    var corner: PipCorner = .bottomRight
    /// Window width as a fraction of the picture width.
    var size: Double = 0.3
    var rounded = true
}

/// Composes the main frame (upright) with the second source in a corner window, on the GPU,
/// into a BGRA IOSurface frame. The output is always upright (rotation 0 downstream).
final class PipCompositor: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    /// `canvas`: fixed output size (nil = the main picture's own size). `pip` is drawn when given.
    func compose(main: CVPixelBuffer, mainRotation: Int, pip: CVPixelBuffer?, pipRotation: Int, settings s: PipSettings,
                 canvas fixed: CanvasSettings = CanvasSettings()) -> CVPixelBuffer? {
        var base = Self.upright(main, mainRotation)
        if let size = fixed.size.size {
            base = Self.place(base, on: size, fit: fixed.fit)
        }
        let canvas = base.extent
        var out = base
        if let pip {
            var p = Self.upright(pip, pipRotation)
            // Width from the setting; a tall (portrait) window is capped at 70 % of the height.
            var w = canvas.width * CGFloat(min(max(s.size, 0.1), 0.6))
            var h = w * p.extent.height / max(p.extent.width, 1)
            if h > canvas.height * 0.7 { h = canvas.height * 0.7; w = h * p.extent.width / max(p.extent.height, 1) }
            let margin = canvas.width * 0.025
            let left = s.corner == .topLeft || s.corner == .bottomLeft
            let top = s.corner == .topLeft || s.corner == .topRight
            // Core Image's origin is the bottom-left corner.
            let rect = CGRect(x: left ? margin : canvas.width - w - margin,
                              y: top ? canvas.height - h - margin : margin, width: w, height: h).integral
            p = p.transformed(by: CGAffineTransform(scaleX: rect.width / p.extent.width, y: rect.height / p.extent.height))
                .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            let radius = s.rounded ? min(rect.width, rect.height) * 0.08 : 0
            // Thin light frame so the window stands out on any background.
            let border = max(2, canvas.width / 640)
            out = Self.roundedRect(rect.insetBy(dx: -border, dy: -border), radius: radius + border,
                                   color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.85))
                .composited(over: out)
            let mask = Self.roundedRect(rect, radius: radius, color: .white)
            out = p.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: mask,
            ])
        }
        guard let buffer = makeBuffer(canvas.size) else { return nil }
        context.render(out.cropped(to: canvas), to: buffer, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buffer
    }

    /// A rotated frame made upright (GPU), so everything downstream sees rotation 0.
    func upright(_ pb: CVPixelBuffer, rotation: Int) -> CVPixelBuffer? {
        let img = Self.upright(pb, rotation)
        guard let buffer = makeBuffer(img.extent.size) else { return nil }
        context.render(img, to: buffer, bounds: img.extent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buffer
    }

    /// Scene transition: `to` over `from` with opacity `t` (0…1). `from` is fitted into `to`'s
    /// size (black bars) when the two differ (e.g. landscape Mac → portrait iPhone).
    func dissolve(from: CVPixelBuffer, to: CVPixelBuffer, t: Double) -> CVPixelBuffer? {
        let target = CIImage(cvPixelBuffer: to)
        let canvas = target.extent
        var source = CIImage(cvPixelBuffer: from)
        if source.extent.size != canvas.size {
            let s = min(canvas.width / source.extent.width, canvas.height / source.extent.height)
            source = source.transformed(by: CGAffineTransform(scaleX: s, y: s))
            source = source.transformed(by: CGAffineTransform(translationX: (canvas.width - source.extent.width) / 2 - source.extent.minX,
                                                              y: (canvas.height - source.extent.height) / 2 - source.extent.minY))
            source = source.composited(over: CIImage(color: .black).cropped(to: canvas))
        }
        let mixed = source.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: target, kCIInputTimeKey: min(max(t, 0), 1),
        ]).cropped(to: canvas)
        guard let buffer = makeBuffer(canvas.size) else { return nil }
        context.render(mixed, to: buffer, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buffer
    }

    private static func upright(_ pb: CVPixelBuffer, _ rotation: Int) -> CIImage {
        let img = CIImage(cvPixelBuffer: pb).oriented(BackgroundProcessor.orientation(rotation))
        return img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
    }

    /// The main picture on a fixed canvas: fitted (black bars), filled (cropped) or fitted over
    /// a blurred, darkened copy of itself.
    private static func place(_ img: CIImage, on size: CGSize, fit: CanvasFit) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size)
        let rect = CanvasSettings.mainRect(main: img.extent.size, canvas: size, fit: fit)
        let placed = img.transformed(by: CGAffineTransform(scaleX: rect.width / img.extent.width, y: rect.height / img.extent.height))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
        let backdrop: CIImage
        switch fit {
        case .fill:
            return placed.cropped(to: canvas)
        case .fit:
            backdrop = CIImage(color: .black).cropped(to: canvas)
        case .blurred:
            // Cheap: fill the canvas at 1/4 size, blur, scale back, a bit darker.
            let k: CGFloat = 0.25
            let fillRect = CanvasSettings.mainRect(main: img.extent.size, canvas: size, fit: .fill)
            let small = img.transformed(by: CGAffineTransform(scaleX: fillRect.width / img.extent.width * k, y: fillRect.height / img.extent.height * k))
                .transformed(by: CGAffineTransform(translationX: fillRect.minX * k, y: fillRect.minY * k))
            backdrop = small.clampedToExtent().applyingGaussianBlur(sigma: 12)
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.8])
                .transformed(by: CGAffineTransform(scaleX: 1 / k, y: 1 / k))
                .cropped(to: canvas)
        }
        return placed.composited(over: backdrop).cropped(to: canvas)
    }

    private static func roundedRect(_ rect: CGRect, radius: CGFloat, color: CIColor) -> CIImage {
        guard radius > 0 else { return CIImage(color: color).cropped(to: rect) }
        let f = CIFilter.roundedRectangleGenerator()
        f.extent = rect
        f.radius = Float(radius)
        f.color = color
        return f.outputImage ?? CIImage(color: color).cropped(to: rect)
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
