#if os(macOS)
import Foundation
import CoreImage
import CoreVideo
import QuartzCore

/// Monitor-style analysis of the decoded video, on the GPU (Core Image) over a reduced copy of
/// the frame, ~8 times per second and only while something is enabled:
/// - focus peaking: edges above a threshold, tinted;
/// - zebras: diagonal stripes where the image is near clipping;
/// - luma histogram (64 bins).
/// The overlay is drawn in a layer stacked on the video layer, so it follows its rotation,
/// scaling and mirroring. It is never recorded nor sent to the virtual webcam.
final class FrameAnalyzer: @unchecked Sendable {
    struct Config: Equatable {
        var peaking = false
        var peakingColor: (Double, Double, Double) = (1, 0.15, 0.15)
        var peakingThreshold = 0.35
        var zebras = false
        var zebraLevel = 0.95
        var histogram = false

        var active: Bool { peaking || zebras || histogram }

        static func == (a: Config, b: Config) -> Bool {
            a.peaking == b.peaking && a.peakingColor == b.peakingColor && a.peakingThreshold == b.peakingThreshold
                && a.zebras == b.zebras && a.zebraLevel == b.zebraLevel && a.histogram == b.histogram
        }
    }

    private let lock = NSLock()
    private var config = Config()
    private var busy = false
    private var lastRun: CFTimeInterval = 0
    private let queue = DispatchQueue(label: "pv-analyzer", qos: .utility)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private weak var overlayLayer: CALayer?

    var onHistogram: (([Double]) -> Void)?

    func configure(_ c: Config) {
        lock.lock()
        config = c
        let layer = overlayLayer
        lock.unlock()
        if !c.peaking && !c.zebras {
            DispatchQueue.main.async { layer?.contents = nil }
        }
    }

    func attach(_ layer: CALayer) {
        lock.lock(); overlayLayer = layer; lock.unlock()
    }

    func clear() {
        lock.lock(); let layer = overlayLayer; lock.unlock()
        DispatchQueue.main.async { layer?.contents = nil }
    }

    /// Called for every displayed frame; analyses at most ~8 per second, never queues up.
    func submit(_ pb: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        lock.lock()
        let c = config
        guard c.active, !busy, now - lastRun > 0.12 else { lock.unlock(); return }
        busy = true
        lastRun = now
        let layer = overlayLayer
        lock.unlock()
        queue.async { [self] in
            defer { lock.lock(); busy = false; lock.unlock() }
            analyse(pb, c, layer)
        }
    }

    private func analyse(_ pb: CVPixelBuffer, _ c: Config, _ layer: CALayer?) {
        let full = CIImage(cvPixelBuffer: pb)
        let w = full.extent.width
        guard w > 0 else { return }
        let s = min(1, 640 / w)
        let small = full.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let extent = small.extent
        let luma = small.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])

        if c.histogram {
            let hist = luma.applyingFilter("CIAreaHistogram", parameters: [
                kCIInputExtentKey: CIVector(cgRect: extent), "inputCount": 64, "inputScale": 1,
            ])
            var bins = [Float](repeating: 0, count: 64 * 4)
            context.render(hist, toBitmap: &bins, rowBytes: 64 * 16, bounds: CGRect(x: 0, y: 0, width: 64, height: 1),
                           format: .RGBAf, colorSpace: nil)
            let values = stride(from: 0, to: bins.count, by: 4).map { Double(bins[$0]) }
            let peak = max(values.max() ?? 1, 1e-6)
            onHistogram?(values.map { $0 / peak })
        }

        guard c.peaking || c.zebras, let layer else { return }
        var overlay = CIImage(color: .clear).cropped(to: extent)
        if c.zebras {
            let mask = luma.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": c.zebraLevel])
            let stripes = CIImage(color: .clear).applyingFilter("CIStripesGenerator", parameters: [
                // Black and white stripes: visible on top of the (white) clipped areas.
                "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 0.9),
                "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0.8),
                "inputWidth": 4, "inputSharpness": 1,
            ]).transformed(by: CGAffineTransform(rotationAngle: .pi / 4)).cropped(to: extent)
            overlay = stripes.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: overlay, kCIInputMaskImageKey: mask,
            ])
        }
        if c.peaking {
            let edges = luma.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 6])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
                .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.1 + c.peakingThreshold * 0.6])
            let (r, g, b) = c.peakingColor
            let tint = CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: extent)
            overlay = tint.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: overlay, kCIInputMaskImageKey: edges,
            ])
        }
        guard let cg = context.createCGImage(overlay, from: extent) else { return }
        DispatchQueue.main.async {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = cg
            CATransaction.commit()
        }
    }
}
#endif
