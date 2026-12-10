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
    @Published var source: MaskSource { didSet { d.set(source.rawValue, forKey: "pv.bg.source"); sync() } }
    /// Chroma key (when the mask source is «Croma»).
    @Published var chroma: ChromaSettings {
        didSet { guard chroma != oldValue else { return }; d.set(try? JSONEncoder().encode(chroma), forKey: "pv.bg.chroma"); sync() }
    }
    /// Diagnostics only (not saved).
    @Published var view: BackgroundView = .result { didSet { sync() } }
    /// The picture comes from a Mac camera: the mask is computed here, the iPhone does nothing.
    @Published var macSourceActive = false { didSet { if macSourceActive != oldValue { sync() } } }
    /// Sends the phone what to compute (set by the model).
    var onAuxRequest: ((AuxRequest) -> Void)?
    @Published private(set) var imageURL: URL?
    @Published private(set) var imageError: String?
    private var image: CIImage?

    /// Common presets for "remove background": chroma green for OBS, black, white.
    static let colorPresets: [(String, Color)] = [
        (String(localized: "Verde croma"), Color(red: 0, green: 0.8, blue: 0.2)), (String(localized: "Negro"), .black), (String(localized: "Blanco"), .white),
    ]

    var active: Bool { mode != .off && (mode != .image || image != nil) }

    init() {
        mode = BackgroundMode(rawValue: d.string(forKey: "pv.bg.mode") ?? "") ?? .off
        blurAmount = d.object(forKey: "pv.bg.blur") as? Double ?? 0.6
        quality = SegmentationQuality(rawValue: d.string(forKey: "pv.bg.quality") ?? "") ?? .balanced
        edgeSoftness = d.object(forKey: "pv.bg.edge") as? Double ?? 0.3
        // Default: the iPhone computes the mask (same quality, ~20 ms less latency); the Mac
        // takes over by itself when no mask arrives.
        source = MaskSource(rawValue: d.string(forKey: "pv.bg.source") ?? "") ?? .phone
        chroma = d.data(forKey: "pv.bg.chroma").flatMap { try? JSONDecoder().decode(ChromaSettings.self, from: $0) } ?? ChromaSettings()
        if let rgb = d.array(forKey: "pv.bg.color") as? [Double], rgb.count == 3 {
            color = Color(red: rgb[0], green: rgb[1], blue: rgb[2])
        } else {
            color = Color(red: 0, green: 0.8, blue: 0.2)
        }
        if let path = d.string(forKey: "pv.bg.image") { loadImage(URL(fileURLWithPath: path)) }
        sync()
    }

    /// The phone only works while the effect is on and asks for its data.
    var auxRequest: AuxRequest {
        guard active, source != .mac, source != .chroma, !macSourceActive else { return AuxRequest() }
        return AuxRequest(personMask: true, depth: source == .phoneDepth, quality: quality == .fast ? 0 : 1)
    }

    /// Re-reads the saved background settings (a profile was switched).
    func reload() {
        mode = BackgroundMode(rawValue: d.string(forKey: "pv.bg.mode") ?? "") ?? .off
        blurAmount = d.object(forKey: "pv.bg.blur") as? Double ?? 0.6
        quality = SegmentationQuality(rawValue: d.string(forKey: "pv.bg.quality") ?? "") ?? .balanced
        edgeSoftness = d.object(forKey: "pv.bg.edge") as? Double ?? 0.3
        source = MaskSource(rawValue: d.string(forKey: "pv.bg.source") ?? "") ?? .phone
        chroma = d.data(forKey: "pv.bg.chroma").flatMap { try? JSONDecoder().decode(ChromaSettings.self, from: $0) } ?? ChromaSettings()
        if let rgb = d.array(forKey: "pv.bg.color") as? [Double], rgb.count == 3 {
            color = Color(red: rgb[0], green: rgb[1], blue: rgb[2])
        } else {
            color = Color(red: 0, green: 0.8, blue: 0.2)
        }
        if let path = d.string(forKey: "pv.bg.image") {
            loadImage(URL(fileURLWithPath: path))
        } else {
            image = nil
            imageURL = nil
        }
        if mode == .image && image == nil { mode = .off }
        sync()
    }

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Elige una imagen para el fondo")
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
            imageError = String(localized: "No se pudo abrir la imagen")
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
        c.source = source
        c.chroma = chroma
        c.view = view
        processor.configure(c)
        onAuxRequest?(auxRequest)
    }
}
#endif
