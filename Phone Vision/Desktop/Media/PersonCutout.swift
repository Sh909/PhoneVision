#if os(macOS)
import Foundation
import CoreImage
import CoreVideo
import Vision
import QuartzCore

/// Person mask for the picture-in-picture camera (presenter cut-out over the screen).
/// Vision on the Mac, for any camera; the mask is reused while the window's frame has not
/// changed (the main picture can run faster than the camera).
final class PersonCutout: @unchecked Sendable {
    private let handler = VNSequenceRequestHandler()
    private let request: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    private var lastSource: CVPixelBuffer?
    private let keyer = ChromaKeyer()
    private var lastChroma: ChromaSettings?
    private var lastMask: CIImage?
    private(set) var lastMs: Double = 0

    /// Mask of the person in `pb` turned upright by `rotation`, the size of the upright image
    /// (white = person). nil until the first mask exists.
    /// `chroma`: cut by the backdrop's colour (a real green screen) instead of Vision.
    func mask(_ pb: CVPixelBuffer, rotation: Int, chroma: ChromaSettings? = nil) -> CIImage? {
        if pb === lastSource, chroma == lastChroma, let m = lastMask { return m }
        if let chroma {
            var img = CIImage(cvPixelBuffer: pb).oriented(BackgroundProcessor.orientation(rotation))
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            lastMask = keyer.apply(img, chroma).mask
            lastSource = pb
            lastChroma = chroma
            return lastMask
        }
        lastChroma = nil
        let t0 = CACurrentMediaTime()
        var img = CIImage(cvPixelBuffer: pb).oriented(BackgroundProcessor.orientation(rotation))
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        let extent = img.extent
        if (try? handler.perform([request], on: img)) != nil, let m = request.results?.first?.pixelBuffer {
            var mask = CIImage(cvPixelBuffer: m)
            mask = mask.transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width,
                                                          y: extent.height / mask.extent.height))
            // A slightly soft edge looks natural over sharp screen content.
            mask = mask.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: extent)
            lastMask = mask
            lastSource = pb
            lastMs = (CACurrentMediaTime() - t0) * 1000
        }
        return lastMask
    }

    func reset() {
        lastSource = nil
        lastMask = nil
    }
}
#endif
