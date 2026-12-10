import Foundation
import AVFoundation
import CoreVideo

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FALLO ") + what); if !ok { failures += 1 } }
let out = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("repeticion.mp4")

let replay = try ReplayBuffer(seconds: 30)
let audioConfig = AudioSpecificConfig.make(sampleRate: AudioEncoder.sampleRate, channels: AudioEncoder.channels)
let aac = AudioEncoder { p in replay.pushAudio(p.data, config: audioConfig, captureUs: p.captureTimeUs) }

func frame(_ i: Int) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    memset(CVPixelBufferGetBaseAddress(pb!), Int32(i * 2 % 255), CVPixelBufferGetDataSize(pb!))
    CVPixelBufferUnlockBaseAddress(pb!, [])
    return pb!
}

// 4 seconds: 30 frames a second and a 440 Hz tone in 1024-sample blocks, same clock.
let format = AVAudioFormat(standardFormatWithSampleRate: Double(AudioEncoder.sampleRate), channels: 1)!
let start = monotonicTimeUs()
var sample = 0
for i in 0..<120 {
    let us = start + Int64(i) * 33_333
    replay.pushVideo(frame(i), captureUs: us)
    while Int64(sample) * 1_000_000 / Int64(AudioEncoder.sampleRate) < Int64(i + 1) * 33_333 {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        b.frameLength = 1024
        for k in 0..<1024 { b.floatChannelData![0][k] = 0.3 * sin(Float(sample + k) * 2 * .pi * 440 / 48_000) }
        aac.encode(b, ptsUs: start + Int64(sample) * 1_000_000 / 48_000)
        sample += 1024
    }
    usleep(33_333)
}
usleep(300_000)

final class Done: @unchecked Sendable { var value = false }
let done = Done()
Task.detached {
    do {
        let d = try await replay.save(to: out)
        check(d > 3.5 && d < 4.2, "guardada: \(String(format: "%.2f", d)) s")
        let asset = AVURLAsset(url: out)
        let v = try await asset.loadTracks(withMediaType: .video)
        let a = try await asset.loadTracks(withMediaType: .audio)
        check(v.count == 1 && a.count == 1, "una pista de vídeo y una de audio")
        if let v = v.first, let a = a.first {
            let vr = try await v.load(.timeRange), ar = try await a.load(.timeRange)
            print("      vídeo \(String(format: "%.2f", vr.duration.seconds)) s desde \(String(format: "%.2f", vr.start.seconds)), audio \(String(format: "%.2f", ar.duration.seconds)) s desde \(String(format: "%.2f", ar.start.seconds))")
            check(abs(vr.duration.seconds - ar.duration.seconds) < 0.3, "vídeo y audio duran lo mismo")
            check(abs(vr.start.seconds - ar.start.seconds) < 0.15, "y empiezan juntos")
            // Every frame and every audio packet decodes.
            let reader = try AVAssetReader(asset: asset)
            let vo = AVAssetReaderTrackOutput(track: v, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            let ao = AVAssetReaderTrackOutput(track: a, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(vo); reader.add(ao)
            reader.startReading()
            var frames = 0, audioFrames = 0
            while let s = vo.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(s) }
            while let s = ao.copyNextSampleBuffer() { audioFrames += CMSampleBufferGetNumSamples(s) }
            check(reader.status == .completed, "se lee entera sin errores")
            check(frames >= 100, "fotogramas decodificados: \(frames)")
            check(audioFrames > 48_000 * 3, "audio decodificado: \(String(format: "%.2f", Double(audioFrames) / 48_000)) s")
        }
    } catch {
        check(false, "error: \(error.localizedDescription)")
    }
    done.value = true
}
// AVAssetWriter needs the main run loop turning.
while !done.value { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
replay.stop()
print(failures == 0 ? "ALL PASSED" : "\(failures) fallos")
exit(failures == 0 ? 0 : 1)
