import AVFoundation
import CoreImage
import AppKit
// Reads "PhoneVision Camera" like any app (Zoom, FaceTime): size, fps, gaps, snapshots.
let seconds = Double(CommandLine.arguments[1]) ?? 30
let outDir = CommandLine.arguments[2]
guard let dev = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
        .first(where: { $0.localizedName == "PhoneVision Camera" }) else { print("no vcam"); exit(1) }
print("formats:", dev.formats.map { "\(CMVideoFormatDescriptionGetDimensions($0.formatDescription))" }.joined(separator: " "))
final class Probe: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var distinct = 0, lastSig: UInt64 = 0, count = 0, lastT = 0.0, maxGap = 0.0, sizes = Set<String>(), start = CACurrentMediaTime(), nextShot = 2.0, shot = 0
    let ctx = CIContext(); let dir: String
    init(dir: String) { self.dir = dir }
    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let t = CACurrentMediaTime() - start
        if lastT > 0 { maxGap = max(maxGap, t - lastT) }
        lastT = t; count += 1
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        var sig: UInt64 = 1469598103934665603
        if let b = CVPixelBufferGetBaseAddressOfPlane(pb, 0) ?? CVPixelBufferGetBaseAddress(pb) {
            let p = b.assumingMemoryBound(to: UInt8.self); let row = CVPixelBufferGetBytesPerRowOfPlane(pb, 0) > 0 ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
            for y in stride(from: 0, to: CVPixelBufferGetHeight(pb), by: 37) { for x in stride(from: 0, to: min(row, 4000), by: 53) { sig = (sig ^ UInt64(p[y * row + x])) &* 1099511628211 } }
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        if sig != lastSig { distinct += 1; lastSig = sig }
        sizes.insert("\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))")
        if t >= nextShot {
            nextShot += 4; shot += 1
            let img = CIImage(cvPixelBuffer: pb)
            if let cg = ctx.createCGImage(img, from: img.extent) {
                let rep = NSBitmapImageRep(cgImage: cg)
                try? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.6])?.write(to: URL(fileURLWithPath: "\(dir)/shot\(shot).jpg"))
            }
        }
    }
}
let probe = Probe(dir: outDir)
let s = AVCaptureSession()
s.sessionPreset = .high
s.addInput(try AVCaptureDeviceInput(device: dev))
let out = AVCaptureVideoDataOutput()
out.setSampleBufferDelegate(probe, queue: DispatchQueue(label: "probe"))
s.addOutput(out)
s.startRunning()
var lastCount = 0, lastDistinct = 0
for sec in 1...Int(seconds) {
    Thread.sleep(forTimeInterval: 1)
    let c = probe.count
    print(String(format: "t=%2d fps=%d distinct=%d sizes=%@ maxGap=%.0fms", sec, c - lastCount, probe.distinct - lastDistinct, probe.sizes.sorted().joined(separator: ","), probe.maxGap * 1000))
    lastCount = c; lastDistinct = probe.distinct; probe.maxGap = 0
}
s.stopRunning()
