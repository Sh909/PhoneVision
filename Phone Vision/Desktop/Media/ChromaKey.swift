#if os(macOS)
import Foundation
import CoreImage

/// Chroma key settings: the backdrop's colour and how much around it counts as backdrop.
struct ChromaSettings: Codable, Equatable {
    /// Key colour, sRGB 0…1 (a typical green screen by default).
    var color: [Double] = [0.15, 0.72, 0.25]
    /// 0…1: how far from the key colour still counts as backdrop.
    var similarity = 0.4
    /// 0…1: width of the soft transition between backdrop and person.
    var smoothness = 0.3
    /// 0…1: how much of the backdrop's colour cast is removed from the person (hair, edges).
    var spill = 0.5

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ChromaSettings()
        color = try c.decodeIfPresent([Double].self, forKey: .color) ?? d.color
        similarity = try c.decodeIfPresent(Double.self, forKey: .similarity) ?? d.similarity
        smoothness = try c.decodeIfPresent(Double.self, forKey: .smoothness) ?? d.smoothness
        spill = try c.decodeIfPresent(Double.self, forKey: .spill) ?? d.spill
    }

    static let green: [Double] = [0.15, 0.72, 0.25]
    static let blue: [Double] = [0.1, 0.3, 0.85]
}

/// Chroma key with two colour cubes on the GPU, rebuilt only when the settings change:
/// one gives the mask (white = person), the other the person with the backdrop's colour cast
/// removed. The distance is measured in the colour plane (Cb/Cr, BT.709), so shadows and
/// creases on the backdrop key out like the rest of it. With a colourless key (a white or grey
/// wall) brightness counts too, else black and grey things would key out with it. Spill: the key's dominant channel is
/// capped towards the average of the other two (only the excess goes; white and skin stay).
final class ChromaKeyer {
    private static let size = 48
    private var built: ChromaSettings?
    private var maskCube: Data?
    private var despillCube: Data?
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Mask (white = keep) and the despilled picture, both with `image`'s extent.
    func apply(_ image: CIImage, _ s: ChromaSettings) -> (mask: CIImage, picture: CIImage) {
        if built != s { build(s) }
        let mask = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Self.size, "inputCubeData": maskCube!, "inputColorSpace": space,
        ]).cropped(to: image.extent)
        let picture = s.spill > 0.01 ? image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Self.size, "inputCubeData": despillCube!, "inputColorSpace": space,
        ]).cropped(to: image.extent) : image
        return (mask, picture)
    }

    private static func cbcr(_ r: Double, _ g: Double, _ b: Double) -> (y: Double, cb: Double, cr: Double) {
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (y, (b - y) / 1.8556, (r - y) / 1.5748)
    }

    private func build(_ s: ChromaSettings) {
        let n = Self.size
        let k = s.color + [0, 0, 0]
        let key = Self.cbcr(k[0], k[1], k[2])
        // The less saturated the key, the more brightness matters (0 for a real green screen).
        let keySat = (key.cb * key.cb + key.cr * key.cr).squareRoot()
        let lumaWeight = max(0, 1 - keySat / 0.12) * 0.7
        // The key's dominant channel (green screen → green, blue screen → blue).
        let dominant = k[1] >= k[0] && k[1] >= k[2] ? 1 : (k[2] >= k[0] ? 2 : 0)
        // Similarity 0…1 → distance threshold in the Cb/Cr plane.
        let inner = 0.02 + s.similarity * 0.30
        let outer = inner + 0.01 + s.smoothness * 0.20
        var mask = [Float](repeating: 0, count: n * n * n * 4)
        var despill = [Float](repeating: 0, count: n * n * n * 4)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                    let p = Self.cbcr(r, g, b)
                    let dy = (p.y - key.y) * lumaWeight
                    let dist = ((p.cb - key.cb) * (p.cb - key.cb) + (p.cr - key.cr) * (p.cr - key.cr) + dy * dy).squareRoot()
                    // smoothstep(inner, outer, dist): 0 on the backdrop, 1 on the person.
                    let t = min(max((dist - inner) / (outer - inner), 0), 1)
                    let alpha = t * t * (3 - 2 * t)
                    let i = ((bi * n + gi) * n + ri) * 4
                    mask[i] = Float(alpha); mask[i + 1] = Float(alpha); mask[i + 2] = Float(alpha); mask[i + 3] = 1
                    // Despill: the dominant channel's excess over the others' average goes.
                    var c = [r, g, b]
                    let others = (c[0] + c[1] + c[2] - c[dominant]) / 2
                    let excess = c[dominant] - others
                    if excess > 0 { c[dominant] -= excess * s.spill }
                    despill[i] = Float(c[0]); despill[i + 1] = Float(c[1]); despill[i + 2] = Float(c[2]); despill[i + 3] = 1
                }
            }
        }
        maskCube = mask.withUnsafeBufferPointer { Data(buffer: $0) }
        despillCube = despill.withUnsafeBufferPointer { Data(buffer: $0) }
        built = s
    }
}
#endif
