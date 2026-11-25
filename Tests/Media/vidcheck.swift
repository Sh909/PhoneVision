import AVFoundation
import CoreImage
let a = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let vt = try await a.loadTracks(withMediaType: .video).first!
let r = try AVAssetReader(asset: a)
let o = AVAssetReaderTrackOutput(track: vt, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
r.add(o); r.startReading()
let ctx = CIContext()
var prev: [UInt8]? = nil
var perSec: [Int: (n: Int, luma: Double, motion: Double, frozen: Int)] = [:]
while let sb = o.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) {
    let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
    var img = CIImage(cvPixelBuffer: pb)
    img = img.transformed(by: CGAffineTransform(scaleX: 64 / img.extent.width, y: 36 / img.extent.height))
    var px = [UInt8](repeating: 0, count: 64 * 36 * 4)
    ctx.render(img, toBitmap: &px, rowBytes: 256, bounds: CGRect(x: 0, y: 0, width: 64, height: 36), format: .RGBA8, colorSpace: nil)
    var l = 0.0; for k in stride(from: 0, to: px.count, by: 4) { l += Double(px[k + 1]) }
    l /= Double(64 * 36)
    var d = 0.0
    if let p = prev { for k in stride(from: 0, to: px.count, by: 4) { d += abs(Double(px[k + 1]) - Double(p[k + 1])) }; d /= Double(64 * 36) }
    prev = px
    let s = Int(t)
    var e = perSec[s] ?? (0, 0, 0, 0)
    e.n += 1; e.luma += l; e.motion += d; if d < 0.05 { e.frozen += 1 }
    perSec[s] = e
}
for s in perSec.keys.sorted() {
    let e = perSec[s]!
    print(String(format: "t=%3d frames=%2d luma=%5.1f motion=%4.2f identical=%2d", s, e.n, e.luma / Double(e.n), e.motion / Double(e.n), e.frozen))
}
