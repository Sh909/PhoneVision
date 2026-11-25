import AVFoundation
let a = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
for t in try await a.load(.tracks) {
    let r = try await t.load(.timeRange)
    print(t.mediaType.rawValue, String(format: "start=%.3f dur=%.3f", r.start.seconds, r.duration.seconds))
}
guard let at = try await a.loadTracks(withMediaType: .audio).first else { print("no audio"); exit(0) }
let reader = try AVAssetReader(asset: a)
let out = AVAssetReaderTrackOutput(track: at, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
reader.add(out); reader.startReading()
var perSecond: [Double] = [], acc = 0.0, n = 0, total = 0
while let sb = out.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
    var len = 0; var ptr: UnsafeMutablePointer<CChar>?
    CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
    let samples = UnsafeRawPointer(ptr!).assumingMemoryBound(to: Int16.self)
    for i in 0..<(len / 2) {
        let v = Double(samples[i]) / 32768; acc += v * v; n += 1; total += 1
        if n == 48000 { perSecond.append(10 * log10(acc / Double(n) + 1e-12)); acc = 0; n = 0 }
    }
}
print("rms dB per second:", perSecond.map { String(format: "%.0f", $0) }.joined(separator: " "))
