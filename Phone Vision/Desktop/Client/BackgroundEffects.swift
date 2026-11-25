#if os(macOS)
import Foundation
import Combine
import SwiftUI
import CoreImage
import AppKit
import UniformTypeIdentifiers

/// Background effect settings (persisted) feeding the `BackgroundProcessor`.
@MainActor
final class BackgroundEffects: ObservableObject {
    private let d = UserDefaults.standard
    let processor = BackgroundProcessor()

    @Published var mode: BackgroundMode { didSet { d.set(mode.rawValue, forKey: "pv.bg.mode"); sync() } }
    @Published var blurAmount: Double { didSet { d.set(blurAmount, forKey: "pv.bg.blur"); sync() } }
    @Published var color: Color { didSet { saveColor(); sync() } }
    @Published var quality: SegmentationQuality { didSet { d.set(quality.rawValue, forKey: "pv.bg.quality"); sync() } }
    @Published var edgeSoftness: Double { didSet { d.set(edgeSoftness, forKey: "pv.bg.edge"); sync() } }
    @Published private(set) var imageURL: URL?
    @Published private(set) var imageError: String?
    private var image: CIImage?

    /// Common presets for "remove background": chroma green for OBS, black, white.
    static let colorPresets: [(String, Color)] = [
        ("Verde croma", Color(red: 0, green: 0.8, blue: 0.2)), ("Negro", .black), ("Blanco", .white),
    ]

    var active: Bool { mode != .off && (mode != .image || image != nil) }

    init() {
        mode = BackgroundMode(rawValue: d.string(forKey: "pv.bg.mode") ?? "") ?? .off
        blurAmount = d.object(forKey: "pv.bg.blur") as? Double ?? 0.6
        quality = SegmentationQuality(rawValue: d.string(forKey: "pv.bg.quality") ?? "") ?? .balanced
        edgeSoftness = d.object(forKey: "pv.bg.edge") as? Double ?? 0.3
        if let rgb = d.array(forKey: "pv.bg.color") as? [Double], rgb.count == 3 {
            color = Color(red: rgb[0], green: rgb[1], blue: rgb[2])
        } else {
            color = Color(red: 0, green: 0.8, blue: 0.2)
        }
        if let path = d.string(forKey: "pv.bg.image") { loadImage(URL(fileURLWithPath: path)) }
        sync()
    }

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Elige una imagen para el fondo"
        if panel.runModal() == .OK, let url = panel.url {
            loadImage(url)
            if image != nil { mode = .image }
        }
    }

    private func loadImage(_ url: URL) {
        if let img = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
            image = img
            imageURL = url
            imageError = nil
            d.set(url.path, forKey: "pv.bg.image")
        } else {
            imageError = "No se pudo abrir la imagen"
        }
        sync()
    }

    private func rgb() -> (Double, Double, Double) {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .green
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }

    private func saveColor() {
        let (r, g, b) = rgb()
        d.set([r, g, b], forKey: "pv.bg.color")
    }

    private func sync() {
        var c = BackgroundConfig()
        c.mode = mode
        c.blurAmount = blurAmount
        c.color = rgb()
        c.image = image
        c.quality = quality
        c.edgeSoftness = edgeSoftness
        processor.configure(c)
    }
}
#endif
