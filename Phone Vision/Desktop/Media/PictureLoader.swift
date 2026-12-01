#if os(macOS)
import Foundation
import CoreImage
import CoreVideo
import ImageIO

/// A decoded picture, ready to draw every frame: a still image, or every frame of an
/// animation (GIF, animated PNG or WebP) with when each one ends.
struct LoadedPicture {
    let image: CIImage
    let size: CGSize
    var frames: [CIImage] = []
    var frameEnds: [Double] = []
    var isAnimated: Bool { frames.count > 1 }

    /// Which frame shows `seconds` after the start of a loop (binary search on the ends).
    static func frameIndex(ends: [Double], at seconds: Double) -> Int {
        guard let total = ends.last, total > 0 else { return 0 }
        let t = seconds.truncatingRemainder(dividingBy: total)
        var lo = 0, hi = ends.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if ends[mid] <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

/// Reads picture files for the «Imagen» tab: stills and animations (GIF, animated PNG, WebP).
enum PictureLoader {
    static let maxSide: CGFloat = 2560
    /// Animations keep every frame decoded: at most this side and this much memory in all.
    static let maxAnimatedSide: CGFloat = 1280
    static let animationBudget = 384 * 1024 * 1024
    static let maxFrames = 1000

    /// Decodes once (EXIF orientation applied, at most 2560 px) into an IOSurface-backed
    /// buffer, so drawing it every frame costs no decoding or upload. An animation keeps every
    /// frame (smaller, so all of them fit in `animationBudget`).
    static func load(_ url: URL) -> LoadedPicture? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = min(CGImageSourceGetCount(src), maxFrames)
        if count > 1, let animation = loadAnimation(src, count: count) { return animation }
        guard let cg = frame(src, 0, maxSide), let s = surface(cg) else { return nil }
        return LoadedPicture(image: s.image, size: s.size)
    }

    private static func frame(_ src: CGImageSource, _ index: Int, _ side: CGFloat) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(src, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    private static func loadAnimation(_ src: CGImageSource, count: Int) -> LoadedPicture? {
        // Size so that every frame fits in the memory budget.
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? Double) ?? 0
        let h = (props?[kCGImagePropertyPixelHeight] as? Double) ?? 0
        guard w > 0, h > 0 else { return nil }
        let perFrame = Double(animationBudget) / Double(count) / 4
        let scale = min(1, (perFrame / (w * h)).squareRoot())
        let side = max(16, min(maxAnimatedSide, CGFloat(max(w, h) * scale)))
        var frames: [CIImage] = []
        var ends: [Double] = []
        var time = 0.0
        for i in 0..<count {
            guard let cg = frame(src, i, side), let s = surface(cg) else { continue }
            frames.append(s.image)
            time += delay(src, i)
            ends.append(time)
        }
        guard let first = frames.first else { return nil }
        return LoadedPicture(image: first, size: first.extent.size, frames: frames, frameEnds: ends)
    }

    /// How long a frame stays, as browsers do: very short delays mean 0.1 s.
    private static func delay(_ src: CGImageSource, _ index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any] ?? [:]
        let kinds: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (dict, unclamped, clamped) in kinds {
            guard let d = props[dict] as? [CFString: Any] else { continue }
            let v = (d[unclamped] as? Double) ?? (d[clamped] as? Double) ?? 0
            return v < 0.011 ? 0.1 : v
        }
        return 0.1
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

}
#endif
