#if os(macOS)
import Foundation
import Combine
import SwiftUI

/// Framing guides for the preview (never recorded nor sent to the virtual webcam).
enum AspectGuide: String, CaseIterable, Identifiable {
    case none = "Ninguna", r16x9 = "16:9", r4x3 = "4:3", r1x1 = "1:1", r4x5 = "4:5", r9x16 = "9:16", r239 = "2.39:1"
    var id: String { rawValue }
    var ratio: Double? {
        switch self {
        case .none: return nil
        case .r16x9: return 16.0 / 9
        case .r4x3: return 4.0 / 3
        case .r1x1: return 1
        case .r4x5: return 4.0 / 5
        case .r9x16: return 9.0 / 16
        case .r239: return 2.39
        }
    }
}

enum PeakingColor: String, CaseIterable, Identifiable {
    case red = "Rojo", green = "Verde", blue = "Azul", yellow = "Amarillo", white = "Blanco"
    var id: String { rawValue }
    var rgb: (Double, Double, Double) {
        switch self {
        case .red: return (1, 0.15, 0.15)
        case .green: return (0.2, 1, 0.3)
        case .blue: return (0.25, 0.55, 1)
        case .yellow: return (1, 0.9, 0.1)
        case .white: return (1, 1, 1)
        }
    }
}

@MainActor
final class HistogramModel: ObservableObject {
    /// Luma histogram (64 bins, 0…1).
    @Published var bins: [Double] = []
}

/// Preview assistants (like a camera monitor): grid, aspect guides, level, focus peaking,
/// zebras, histogram and mirror. Persisted in UserDefaults.
@MainActor
final class PreviewAssists: ObservableObject {
    private let d = UserDefaults.standard

    @Published var grid: Bool { didSet { d.set(grid, forKey: "pv.assist.grid") } }
    @Published var aspect: AspectGuide { didSet { d.set(aspect.rawValue, forKey: "pv.assist.aspect") } }
    @Published var level: Bool { didSet { d.set(level, forKey: "pv.assist.level") } }
    @Published var peaking: Bool { didSet { d.set(peaking, forKey: "pv.assist.peaking"); sync() } }
    @Published var peakingColor: PeakingColor { didSet { d.set(peakingColor.rawValue, forKey: "pv.assist.peakColor"); sync() } }
    /// 0…1: higher shows only the sharpest edges.
    @Published var peakingThreshold: Double { didSet { d.set(peakingThreshold, forKey: "pv.assist.peakThr"); sync() } }
    @Published var zebras: Bool { didSet { d.set(zebras, forKey: "pv.assist.zebras"); sync() } }
    /// Percentage of white (IRE-like) above which stripes appear.
    @Published var zebraLevel: Double { didSet { d.set(zebraLevel, forKey: "pv.assist.zebraLevel"); sync() } }
    @Published var histogram: Bool { didSet { d.set(histogram, forKey: "pv.assist.histogram"); sync() } }
    @Published var mirror: Bool { didSet { d.set(mirror, forKey: "pv.assist.mirror") } }

    /// Latest luma histogram (~8 Hz), in its own object so only the histogram view refreshes.
    let histogramModel = HistogramModel()

    let analyzer = FrameAnalyzer()

    init() {
        grid = d.bool(forKey: "pv.assist.grid")
        aspect = AspectGuide(rawValue: d.string(forKey: "pv.assist.aspect") ?? "") ?? .none
        level = d.bool(forKey: "pv.assist.level")
        peaking = d.bool(forKey: "pv.assist.peaking")
        peakingColor = PeakingColor(rawValue: d.string(forKey: "pv.assist.peakColor") ?? "") ?? .red
        peakingThreshold = d.object(forKey: "pv.assist.peakThr") as? Double ?? 0.35
        zebras = d.bool(forKey: "pv.assist.zebras")
        zebraLevel = d.object(forKey: "pv.assist.zebraLevel") as? Double ?? 95
        histogram = d.bool(forKey: "pv.assist.histogram")
        mirror = d.bool(forKey: "pv.assist.mirror")
        let model = histogramModel
        analyzer.onHistogram = { bins in Task { @MainActor in model.bins = bins } }
        sync()
    }

    /// Re-reads the saved guides (a profile was switched).
    func reload() {
        grid = d.bool(forKey: "pv.assist.grid")
        aspect = AspectGuide(rawValue: d.string(forKey: "pv.assist.aspect") ?? "") ?? .none
        level = d.bool(forKey: "pv.assist.level")
        peaking = d.bool(forKey: "pv.assist.peaking")
        peakingColor = PeakingColor(rawValue: d.string(forKey: "pv.assist.peakColor") ?? "") ?? .red
        peakingThreshold = d.object(forKey: "pv.assist.peakThr") as? Double ?? 0.35
        zebras = d.bool(forKey: "pv.assist.zebras")
        zebraLevel = d.object(forKey: "pv.assist.zebraLevel") as? Double ?? 95
        histogram = d.bool(forKey: "pv.assist.histogram")
        mirror = d.bool(forKey: "pv.assist.mirror")
        sync()
    }

    private func sync() {
        analyzer.configure(.init(peaking: peaking, peakingColor: peakingColor.rgb, peakingThreshold: peakingThreshold,
                                 zebras: zebras, zebraLevel: zebraLevel / 100, histogram: histogram))
        if !histogram { histogramModel.bins = [] }
    }
}
#endif
