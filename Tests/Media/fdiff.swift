import AVFoundation
import CoreImage
let a = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let g = AVAssetImageGenerator(asset: a); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
let ctx = CIContext()
func px(_ t: Double) async throws -> [UInt8] {
    let cg = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    var img = CIImage(cgImage: cg)
    img = img.transformed(by: CGAffineTransform(scaleX: 320 / img.extent.width, y: 180 / img.extent.height))
    var p = [UInt8](repeating: 0, count: 320 * 180 * 4)
    ctx.render(img, toBitmap: &p, rowBytes: 1280, bounds: CGRect(x: 0, y: 0, width: 320, height: 180), format: .RGBA8, colorSpace: nil)
    return p
}
func diff(_ a: [UInt8], _ b: [UInt8]) -> Double { var d = 0.0; for i in stride(from: 0, to: a.count, by: 4) { d += abs(Double(a[i + 1]) - Double(b[i + 1])) }; return d / Double(a.count / 4) }
let a0 = Double(CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "5") ?? 5
let pairs: [(Double, Double)] = [(a0, a0 + 0.5), (a0, a0 + 15), (a0, a0 + 55)]
for (x, y) in pairs { print(String(format: "%5.1f vs %5.1f: %.2f", x, y, diff(try await px(x), try await px(y)))) }
