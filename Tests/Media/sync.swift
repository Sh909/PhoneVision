import AVFoundation
import CoreImage
let a = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
// Audio: peak per 10 ms.
let at = try await a.loadTracks(withMediaType: .audio).first!
let reader = try AVAssetReader(asset: a)
let ao = AVAssetReaderTrackOutput(track: at, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1])
reader.add(ao); reader.startReading()
var env: [Double] = []; var cur = 0.0; var n = 0
while let sb = ao.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
    var len = 0; var ptr: UnsafeMutablePointer<CChar>?
    CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
    let s = UnsafeRawPointer(ptr!).assumingMemoryBound(to: Int16.self)
    for i in 0..<(len / 2) { cur = max(cur, abs(Double(s[i])) / 32768); n += 1; if n == 480 { env.append(cur); cur = 0; n = 0 } }
}
let noise = env.sorted()[env.count / 2]
print(String(format: "audio median peak %.4f (%.0f dBFS)", noise, 20 * log10(noise + 1e-9)))
var audioHits: [Double] = []
var i = 0
while i < env.count {
    if env[i] > max(noise * 8, 0.05) { audioHits.append(Double(i) * 0.01); i += 30 } else { i += 1 }
}
print("audio onsets (s):", audioHits.map { String(format: "%.2f", $0) }, "max", String(format: "%.3f", env.max() ?? 0))
// Video: mean absolute difference between consecutive frames (64x36 gray).
let vt = try await a.loadTracks(withMediaType: .video).first!
let r2 = try AVAssetReader(asset: a)
let vo = AVAssetReaderTrackOutput(track: vt, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
r2.add(vo); r2.startReading()
let ctx = CIContext()
var prev: [UInt8]? = nil
var motion: [(Double, Double)] = []
while let sb = vo.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) {
    let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
    var img = CIImage(cvPixelBuffer: pb)
    img = img.transformed(by: CGAffineTransform(scaleX: 64 / img.extent.width, y: 36 / img.extent.height))
    var px = [UInt8](repeating: 0, count: 64 * 36 * 4)
    ctx.render(img, toBitmap: &px, rowBytes: 64 * 4, bounds: CGRect(x: 0, y: 0, width: 64, height: 36), format: .RGBA8, colorSpace: nil)
    if let p = prev { var d = 0.0; for k in stride(from: 0, to: px.count, by: 4) { d += abs(Double(px[k + 1]) - Double(p[k + 1])) }; motion.append((t, d / Double(64 * 36))) }
    prev = px
}
let top = motion.sorted { $0.1 > $1.1 }.prefix(8).sorted { $0.0 < $1.0 }
print("video motion peaks:", top.map { String(format: "%.2f:%.1f", $0.0, $0.1) }.joined(separator: " "), "median", String(format: "%.1f", motion.map { $0.1 }.sorted()[motion.count / 2]))
// Audio envelope max per 0.5 s
var line: [String] = []
for k in stride(from: 0, to: env.count, by: 50) { line.append(String(format: "%.0f", 20 * log10((env[k..<min(k + 50, env.count)].max() ?? 0) + 1e-9))) }
print("audio peak dBFS per 0.5 s:", line.joined(separator: " "))
// Print motion around each audio onset.
for h in audioHits {
    let near = motion.filter { abs($0.0 - h) < 0.4 }
    print(String(format: "onset %.2f:", h), near.map { String(format: "%.2f:%.1f", $0.0, $0.1) }.joined(separator: " "))
}
