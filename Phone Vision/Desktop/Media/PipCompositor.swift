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

/// A picture source of the Mac app. More kinds (images, text…) can be added later.
enum SourceKind: String, Codable, CaseIterable, Identifiable, Hashable {
    case phone, mac, screen
    var id: String { rawValue }
    var label: String {
        switch self {
        case .phone: return "iPhone"
        case .mac: return "Mac"
        case .screen: return String(localized: "Pantalla")
        }
    }
    /// Cameras (they can carry a person; the screen cannot).
    var isCamera: Bool { self != .screen }
}

enum PipShape: String, Codable, CaseIterable, Identifiable, Hashable {
    case rectangle = "Rectángulo", rounded = "Redondeado", circle = "Círculo"
    var id: String { rawValue }
}

/// Picture in picture: the second source in a small window over the main one.
struct PipSettings: Equatable, Codable {
    var enabled = false
    var corner: PipCorner = .bottomRight
    /// Window width as a fraction of the picture width.
    var size: Double = 0.3
    var rounded = true
    /// Which source goes in the window (nil = the other camera, as before screens existed).
    var source: SourceKind?
    /// Free position: the window's centre as a fraction of the picture (top-left origin),
    /// set by dragging it on the preview. nil = in `corner`.
    var x: Double?
    var y: Double?
    /// Presenter cut-out: only the person, without background or frame (camera sources).
    var cutout = false
    var shape: PipShape = .rounded
    var border = true
    /// Border colour, sRGB 0…1.
    var borderColor: [Double] = [1, 1, 1]
    var shadow = false

    static let sizeRange: ClosedRange<Double> = 0.08...0.8

    init() {}

    /// Tolerant decoding: settings and scenes saved by older versions lack the newer fields,
    /// and a missing key must not throw away the whole saved layout.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PipSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        corner = try c.decodeIfPresent(PipCorner.self, forKey: .corner) ?? d.corner
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        rounded = try c.decodeIfPresent(Bool.self, forKey: .rounded) ?? d.rounded
        source = try c.decodeIfPresent(SourceKind.self, forKey: .source)
        x = try c.decodeIfPresent(Double.self, forKey: .x)
        y = try c.decodeIfPresent(Double.self, forKey: .y)
        cutout = try c.decodeIfPresent(Bool.self, forKey: .cutout) ?? d.cutout
        // Before shapes existed, "rounded" chose between the two rectangles.
        shape = try c.decodeIfPresent(PipShape.self, forKey: .shape) ?? (rounded ? .rounded : .rectangle)
        border = try c.decodeIfPresent(Bool.self, forKey: .border) ?? d.border
        borderColor = try c.decodeIfPresent([Double].self, forKey: .borderColor) ?? d.borderColor
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
    }

    /// The window's picture is cropped to a square for the circle.
    func contentSize(_ content: CGSize) -> CGSize {
        guard shape == .circle && !cutout else { return content }
        let side = min(content.width, content.height)
        return CGSize(width: side, height: side)
    }

    /// The window's rectangle on a canvas (top-left origin) for content of `content` size.
    func rect(canvas: CGSize, content: CGSize) -> CGRect {
        let content = contentSize(content)
        var w = canvas.width * CGFloat(min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound))
        var h = w * content.height / max(content.width, 1)
        // A tall (portrait) window is capped at 90 % of the height.
        if h > canvas.height * 0.9 { h = canvas.height * 0.9; w = h * content.width / max(content.height, 1) }
        let margin = canvas.width * 0.025
        var origin: CGPoint
        if let x, let y {
            origin = CGPoint(x: canvas.width * CGFloat(x) - w / 2, y: canvas.height * CGFloat(y) - h / 2)
        } else {
            let left = corner == .topLeft || corner == .bottomLeft
            let top = corner == .topLeft || corner == .topRight
            // A cut-out presenter stands on the bottom edge instead of floating above it.
            let bottomMargin = cutout ? 0 : margin
            origin = CGPoint(x: left ? margin : canvas.width - w - margin, y: top ? margin : canvas.height - h - bottomMargin)
        }
        origin.x = min(max(origin.x, 0), max(canvas.width - w, 0))
        origin.y = min(max(origin.y, 0), max(canvas.height - h, 0))
        return CGRect(origin: origin, size: CGSize(width: w, height: h)).integral
    }
}

/// An image drawn over the output (logo, slide, banner): already loaded, upright, origin at 0.
struct ImageLayer {
    let id: UUID
    /// The still picture, or the first frame of an animation (it sets the size).
    let image: CIImage
    /// An animation (GIF, animated PNG or WebP): every frame and when each one ends, in
    /// seconds from the start of a loop. Empty for a still picture.
    var frames: [CIImage] = []
    var frameEnds: [Double] = []
    /// Centre, as a fraction of the output (top-left origin).
    var x: Double
    var y: Double
    /// Width as a fraction of the output width (the height follows the image).
    var width: Double
    var opacity: Double

    /// The picture to draw at that moment (animations loop forever on the app's clock).
    func image(atUs us: Int64) -> CIImage {
        guard frames.count > 1 else { return image }
        return frames[LoadedPicture.frameIndex(ends: frameEnds, at: Double(us) / 1_000_000)]
    }

    /// Rectangle on a canvas, top-left origin.
    func rect(canvas: CGSize) -> CGRect {
        let w = canvas.width * CGFloat(max(width, 0.01))
        let h = w * image.extent.height / max(image.extent.width, 1)
        return CGRect(x: canvas.width * CGFloat(x) - w / 2, y: canvas.height * CGFloat(y) - h / 2, width: w, height: h).integral
    }
}

/// Where the window was last drawn, for the preview's drag handles: the output size and the
/// window's rectangle as fractions of it (top-left origin).
struct PipLayout: Equatable {
    var output: CGSize
    var rect: CGRect
}

/// Composes the main frame (upright) with the second source in a corner window, on the GPU,
/// into a BGRA IOSurface frame. The output is always upright (rotation 0 downstream).
final class PipCompositor: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private let layoutLock = NSLock()
    private var layout: PipLayout?
    private var layoutUs: Int64 = 0

    private var imageLayouts: [UUID: CGRect] = [:]
    private var imageLayoutsOutput = CGSize.zero
    private var imageLayoutsUs: Int64 = 0

    /// Where each image was drawn on the latest frame (fractions, top-left origin).
    var lastImageLayouts: (output: CGSize, rects: [UUID: CGRect])? {
        layoutLock.lock(); defer { layoutLock.unlock() }
        return monotonicTimeUs() - imageLayoutsUs < 500_000 ? (imageLayoutsOutput, imageLayouts) : nil
    }

    /// The window as drawn on the latest composed frame (nil when none was drawn lately).
    var lastLayout: PipLayout? {
        layoutLock.lock(); defer { layoutLock.unlock() }
        return monotonicTimeUs() - layoutUs < 500_000 ? layout : nil
    }

    /// `canvas`: fixed output size (nil = the main picture's own size). `pip` is drawn when given.
    /// `pipMask`: person mask of the window's (upright) picture for the presenter cut-out.
    func compose(main: CVPixelBuffer, mainRotation: Int, pip: CVPixelBuffer?, pipRotation: Int, settings s: PipSettings,
                 canvas fixed: CanvasSettings = CanvasSettings(), pipMask: CIImage? = nil,
                 images: [ImageLayer] = []) -> CVPixelBuffer? {
        var base = Self.upright(main, mainRotation)
        if let size = fixed.size.size {
            base = Self.place(base, on: size, fit: fixed.fit)
        }
        let canvas = base.extent
        var out = base
        if let pip {
            var p = Self.upright(pip, pipRotation)
            var cutMask = pipMask
            if s.contentSize(p.extent.size) != p.extent.size {
                // Circle: the centred square of the picture.
                let side = min(p.extent.width, p.extent.height)
                let square = CGRect(x: (p.extent.width - side) / 2, y: (p.extent.height - side) / 2, width: side, height: side)
                let shift = CGAffineTransform(translationX: -square.minX, y: -square.minY)
                p = p.cropped(to: square).transformed(by: shift)
                cutMask = cutMask?.cropped(to: square).transformed(by: shift)
            }
            let top = s.rect(canvas: canvas.size, content: p.extent.size)
            layoutLock.lock()
            layout = PipLayout(output: canvas.size, rect: CGRect(x: top.minX / canvas.width, y: top.minY / canvas.height,
                                                                 width: top.width / canvas.width, height: top.height / canvas.height))
            layoutUs = monotonicTimeUs()
            layoutLock.unlock()
            // Core Image's origin is the bottom-left corner.
            let rect = CGRect(x: top.minX, y: canvas.height - top.maxY, width: top.width, height: top.height)
            let place = CGAffineTransform(scaleX: rect.width / p.extent.width, y: rect.height / p.extent.height)
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
            p = p.transformed(by: place)
            let shadowOffset = CGAffineTransform(translationX: canvas.width * 0.004, y: -canvas.width * 0.006)
            let shadowBlur = canvas.width / 160
            if s.cutout {
                // Presenter cut-out: only the person, no frame. Until the first mask exists the
                // window is not drawn (better than flashing the room behind).
                if let m = cutMask?.transformed(by: place) {
                    if s.shadow {
                        // The silhouette's own shadow.
                        let shade = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55)).cropped(to: rect)
                            .applyingFilter("CIBlendWithMask", parameters: [
                                kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: m,
                            ])
                            .transformed(by: shadowOffset)
                            .clampedToExtent().applyingGaussianBlur(sigma: shadowBlur).cropped(to: canvas)
                        out = shade.composited(over: out)
                    }
                    out = p.applyingFilter("CIBlendWithMask", parameters: [
                        kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: m,
                    ])
                }
            } else {
                let radius: CGFloat
                switch s.shape {
                case .rectangle: radius = 0
                case .rounded: radius = min(rect.width, rect.height) * 0.08
                case .circle: radius = min(rect.width, rect.height) / 2
                }
                let border = max(2, canvas.width / 640)
                if s.shadow {
                    let shade = Self.roundedRect(rect, radius: radius, color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.6))
                        .transformed(by: shadowOffset)
                        .clampedToExtent().applyingGaussianBlur(sigma: shadowBlur).cropped(to: canvas)
                    out = shade.composited(over: out)
                }
                if s.border {
                    // A thin frame so the window stands out on any background.
                    let c = s.borderColor + [1, 1, 1]
                    out = Self.roundedRect(rect.insetBy(dx: -border, dy: -border), radius: radius > 0 ? radius + border : 0,
                                           color: CIColor(red: c[0], green: c[1], blue: c[2], alpha: 0.9))
                        .composited(over: out)
                }
                let mask = Self.roundedRect(rect, radius: radius, color: .white)
                out = p.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: mask,
                ])
            }
        }
        // Images (logos, slides, banners) above everything.
        out = drawImages(images, on: out, canvas: canvas)
        guard let buffer = makeBuffer(canvas.size) else { return nil }
        context.render(out.cropped(to: canvas), to: buffer, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buffer
    }

    private func drawImages(_ images: [ImageLayer], on base: CIImage, canvas: CGRect) -> CIImage {
        var out = base
        var rects: [UUID: CGRect] = [:]
        let now = monotonicTimeUs()
        for l in images {
            let picture = l.image(atUs: now)
            let top = l.rect(canvas: canvas.size)
            rects[l.id] = CGRect(x: top.minX / canvas.width, y: top.minY / canvas.height,
                                 width: top.width / canvas.width, height: top.height / canvas.height)
            // Core Image's origin is the bottom-left corner.
            let rect = CGRect(x: top.minX, y: canvas.height - top.maxY, width: top.width, height: top.height)
            var img = picture.transformed(by: CGAffineTransform(scaleX: rect.width / max(picture.extent.width, 1),
                                                                y: rect.height / max(picture.extent.height, 1)))
                .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            if l.opacity < 0.999 {
                img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(l.opacity, 0)))])
            }
            out = img.composited(over: out)
        }
        layoutLock.lock()
        imageLayouts = rects
        imageLayoutsOutput = canvas.size
        imageLayoutsUs = monotonicTimeUs()
        layoutLock.unlock()
        return out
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
