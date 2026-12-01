#if os(macOS)
import Foundation
import AppKit
import CoreImage
import CoreVideo
import ImageIO
import Combine
import UniformTypeIdentifiers

/// One image over the output (saved). Its file is a copy in PhoneVision's own folder, so moving
/// or deleting the original does not break it.
struct ImageOverlay: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// File name inside `ImageSources.folder`.
    var file: String
    /// Centre, as a fraction of the output (top-left origin).
    var x = 0.5
    var y = 0.5
    /// Width as a fraction of the output width.
    var width = 0.35
    var opacity = 1.0
    var visible = true
    /// Locked: it cannot be dragged on the preview (and does not take its clicks).
    var locked = false
    /// Scenes where it appears (nil = all of them).
    var scenes: [UUID]?
    /// A text instead of a picture file (drawn by `TextRenderer`).
    var text: TextStyle?

    var isText: Bool { text != nil }

    init(name: String, file: String) {
        self.name = name
        self.file = file
    }

    /// Tolerant decoding: newer fields missing from a saved list keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Imagen"
        file = try c.decode(String.self, forKey: .file)
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0.5
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0.5
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 0.35
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        scenes = try c.decodeIfPresent([UUID].self, forKey: .scenes)
        text = try c.decodeIfPresent(TextStyle.self, forKey: .text)
    }

    /// Shown in that scene (nil scene = none known: shown).
    func appears(in scene: UUID?) -> Bool {
        guard let scenes, let scene else { return true }
        return scenes.contains(scene)
    }
}

/// Quick placements for an image.
enum ImagePlacement: CaseIterable, Identifiable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight, fullScreen
    var id: Self { self }
    var symbol: String {
        switch self {
        case .topLeft: return "arrow.up.left"
        case .top: return "arrow.up"
        case .topRight: return "arrow.up.right"
        case .left: return "arrow.left"
        case .center: return "circle.dotted"
        case .right: return "arrow.right"
        case .bottomLeft: return "arrow.down.left"
        case .bottom: return "arrow.down"
        case .bottomRight: return "arrow.down.right"
        case .fullScreen: return "arrow.up.left.and.arrow.down.right"
        }
    }
}

/// The images shown over every scene (logos, slides, banners): list, files, placement, and
/// the layers handed to the pipeline (visible ones, back to front).
@MainActor
final class ImageSources: ObservableObject {
    @Published var items: [ImageOverlay] { didSet { save(); push() } }
    @Published var selectedID: UUID?
    @Published var error: String?

    weak var client: PhoneClient?
    weak var scenes: Scenes?
    private var bag: Set<AnyCancellable> = []
    /// Loaded pictures (GPU-shared memory), by image.
    private var cache: [UUID: (image: CIImage, size: CGSize)] = [:]
    private let d = UserDefaults.standard

    static let maxSide: CGFloat = 2560
    static let margin = 0.025

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PhoneVision/Images", isDirectory: true)
    }

    static let allowedTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .gif, .bmp, .webP]

    init() {
        items = d.data(forKey: "pv.images").flatMap { try? JSONDecoder().decode([ImageOverlay].self, from: $0) } ?? []
    }

    func attach(client: PhoneClient, scenes: Scenes) {
        self.client = client
        self.scenes = scenes
        // The scene on screen decides which images show: re-check when it may have changed.
        Publishers.Merge4(scenes.$activeID.map { _ in () }, scenes.$scenes.map { _ in () },
                          client.$mainSource.map { _ in () }, client.$pip.map { _ in () })
            .receive(on: DispatchQueue.main)   // after the values are set
            .sink { [weak self] _ in self?.push() }
            .store(in: &bag)
        push()
    }

    /// The scene whose images are shown now.
    var currentScene: SceneLayout? {
        guard let s = scenes, let id = s.currentSceneID() else { return nil }
        return s.scenes.first { $0.id == id }
    }

    /// Shown on the output right now (visible and in the current scene).
    func isShown(_ o: ImageOverlay) -> Bool { o.visible && o.appears(in: scenes?.currentSceneID()) }

    var selected: ImageOverlay? { items.first { $0.id == selectedID } }

    /// Re-reads the saved images and texts (a profile was switched).
    func reload() {
        cache.removeAll()
        thumbnails.removeAll()
        selectedID = nil
        items = d.data(forKey: "pv.images").flatMap { try? JSONDecoder().decode([ImageOverlay].self, from: $0) } ?? []
    }

    /// Picture files other profiles still use: removing an image here must not delete them.
    var filesUsedElsewhere: () -> Set<String> = { [] }

    // MARK: Adding and removing

    /// Copies the files into PhoneVision's folder and puts each image in the middle.
    func add(_ urls: [URL]) {
        error = nil
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        var added: [ImageOverlay] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
            let file = "\(UUID().uuidString).\(ext)"
            let target = Self.folder.appendingPathComponent(file)
            do {
                try FileManager.default.copyItem(at: url, to: target)
            } catch {
                self.error = "No se pudo copiar «\(url.lastPathComponent)»: \(error.localizedDescription)"
                continue
            }
            guard Self.load(target) != nil else {
                try? FileManager.default.removeItem(at: target)
                self.error = "«\(url.lastPathComponent)» no es una imagen que PhoneVision pueda abrir"
                continue
            }
            var o = ImageOverlay(name: url.deletingPathExtension().lastPathComponent, file: file)
            // Spread several new images a little so they do not sit exactly on top of each other.
            o.x = 0.5 + 0.04 * Double(added.count)
            o.y = 0.5 + 0.04 * Double(added.count)
            added.append(o)
        }
        guard !added.isEmpty else { return }
        items += added
        selectedID = added.last?.id
    }

    /// A new text from a template, placed where that kind of text usually goes.
    func addText(_ t: TextTemplate, output: CGSize) {
        var o = ImageOverlay(name: t.rawValue, file: "")
        o.text = TextRenderer.style(t)
        switch t {
        case .title: o.width = 0.6
        case .lowerThird: o.width = 0.35
        case .banner: o.width = 0.5
        }
        items.append(o)
        selectedID = o.id
        place(o.id, t == .title ? .top : t == .lowerThird ? .bottomLeft : .center, output: output)
    }

    func remove(_ id: UUID) {
        guard let o = items.first(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        cache[id] = nil
        thumbnails[id] = nil
        if !o.isText && !filesUsedElsewhere().contains(o.file) {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(o.file))
        }
        if selectedID == id { selectedID = items.last?.id }
    }

    func update(_ id: UUID, _ change: (inout ImageOverlay) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var o = items[i]
        change(&o)
        guard o != items[i] else { return }
        // An edited text is drawn again.
        if o.text != items[i].text { cache[id] = nil; thumbnails[id] = nil }
        items[i] = o
    }

    /// Later in the list = drawn on top.
    func bringForward(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), i < items.count - 1 else { return }
        items.swapAt(i, i + 1)
    }

    func sendBackward(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), i > 0 else { return }
        items.swapAt(i, i - 1)
    }

    /// Image size in pixels (for aspect ratio), when loaded.
    func pixelSize(_ id: UUID) -> CGSize? { cache[id]?.size ?? loaded(id)?.size }

    private var thumbnails: [UUID: NSImage] = [:]

    /// Small preview for the list (read from disk once).
    func thumbnail(_ o: ImageOverlay) -> NSImage? {
        if let t = thumbnails[o.id] { return t }
        if let style = o.text {
            guard let cg = TextRenderer.render(style) else { return nil }
            let t = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            thumbnails[o.id] = t
            return t
        }
        let url = Self.folder.appendingPathComponent(o.file)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 120,
              ] as CFDictionary) else { return nil }
        let t = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails[o.id] = t
        return t
    }

    // MARK: Placement

    /// Places an image at a quick position, keeping the margin the camera box uses.
    func place(_ id: UUID, _ p: ImagePlacement, output: CGSize) {
        guard let size = pixelSize(id) else { return }
        update(id) { o in
            if p == .fullScreen {
                // As large as fits the output, centred.
                let fitW = min(1, (output.height / max(output.width, 1)) * (size.width / max(size.height, 1)))
                o.width = Double(fitW)
                o.x = 0.5
                o.y = 0.5
                return
            }
            let w = o.width
            let hFrac = w * Double(size.height / max(size.width, 1)) * Double(output.width / max(output.height, 1))
            let mx = Self.margin, my = Self.margin * Double(output.width / max(output.height, 1))
            switch p {
            case .topLeft, .left, .bottomLeft: o.x = mx + w / 2
            case .top, .center, .bottom: o.x = 0.5
            default: o.x = 1 - mx - w / 2
            }
            switch p {
            case .topLeft, .top, .topRight: o.y = my + hFrac / 2
            case .left, .center, .right: o.y = 0.5
            default: o.y = 1 - my - hFrac / 2
            }
        }
    }

    // MARK: Pipeline

    /// Hands the visible images to the pipeline (a recording that copies the iPhone stream
    /// stops: it cannot contain them).
    private func push() {
        guard let client else { return }
        let layers = self.layers(forScene: scenes?.currentSceneID())
        client.pipeline.imageLayers = layers
        client.imagesActive = !layers.isEmpty
    }

    /// The visible images of a scene, back to front (studio mode's preview uses another scene's).
    func layers(forScene scene: UUID?) -> [ImageLayer] {
        items.filter { $0.visible && $0.appears(in: scene) }.compactMap { o in
            guard let l = loaded(o.id) else { return nil }
            return ImageLayer(id: o.id, image: l.image, x: o.x, y: o.y, width: o.width, opacity: o.opacity)
        }
    }

    private func loaded(_ id: UUID) -> (image: CIImage, size: CGSize)? {
        if let c = cache[id] { return c }
        guard let o = items.first(where: { $0.id == id }) else { return nil }
        let loaded: (image: CIImage, size: CGSize)?
        if let style = o.text {
            loaded = TextRenderer.render(style).flatMap(Self.surface)
        } else {
            loaded = Self.load(Self.folder.appendingPathComponent(o.file))
        }
        guard let l = loaded else { return nil }
        cache[id] = l
        return l
    }

    /// Decodes once (EXIF orientation applied, at most 2560 px) into an IOSurface-backed
    /// buffer, so drawing it every frame costs no decoding or upload.
    static func load(_ url: URL) -> (image: CIImage, size: CGSize)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
              ] as CFDictionary) else { return nil }
        return surface(cg)
    }

    /// A picture in an IOSurface-backed buffer (drawn every frame at no decoding cost).
    static func surface(_ cg: CGImage) -> (image: CIImage, size: CGSize)? {
        let w = cg.width, h = cg.height
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (CIImage(cvPixelBuffer: pb), CGSize(width: w, height: h))
    }

    private func save() {
        d.set(try? JSONEncoder().encode(items), forKey: "pv.images")
    }
}
#endif
