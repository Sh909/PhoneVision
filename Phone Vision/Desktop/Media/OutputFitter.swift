#if os(macOS)
import Foundation
import CoreImage
import CoreVideo

/// Fits output frames into a fixed size (black bars when the shapes differ), on the GPU, into
/// pooled BGRA buffers. Used by the live stream and the instant replay. Not thread-safe: one
/// queue calls `fit`.
final class OutputFitter {
    let width: Int
    let height: Int
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private var pool: CVPixelBufferPool?

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
    }

    func fit(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let out else { return nil }
        let img = CIImage(cvPixelBuffer: pb)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let s = min(CGFloat(width) / img.extent.width, CGFloat(height) / img.extent.height)
        let w = img.extent.width * s, h = img.extent.height * s
        let placed = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
            .transformed(by: CGAffineTransform(translationX: (CGFloat(width) - w) / 2 - img.extent.minX * s,
                                               y: (CGFloat(height) - h) / 2 - img.extent.minY * s))
        let composed = placed.composited(over: CIImage(color: .black).cropped(to: canvas))
        context.render(composed, to: out, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return out
    }
}
#endif
