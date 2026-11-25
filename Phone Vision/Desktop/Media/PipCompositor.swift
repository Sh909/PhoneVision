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

    func compose(main: CVPixelBuffer, mainRotation: Int, pip: CVPixelBuffer?, pipRotation: Int, settings s: PipSettings) -> CVPixelBuffer? {
        let base = Self.upright(main, mainRotation)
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
