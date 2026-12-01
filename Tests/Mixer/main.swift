// The audio mixer with synthetic tones: microphone 1 kHz, screen 440 Hz.   Tests/Mixer/run.sh
import Foundation
import AVFoundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }

let rate = 48_000.0
let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
func tone(_ hz: Double, db: Double, frames: Int, start: Int) -> AVAudioPCMBuffer {
    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    b.frameLength = AVAudioFrameCount(frames)
    let a = pow(10, db / 20) * sqrt(2)
    for i in 0..<frames { b.floatChannelData![0][i] = Float(a * sin(2 * .pi * hz * Double(start + i) / rate)) }
    return b
}
/// Level (dB RMS) of one frequency in a signal (Goertzel).
func level(_ x: [Float], _ hz: Double) -> Double {
    let w = 2 * Double.pi * hz / rate, c = 2 * cos(w)
    var s1 = 0.0, s2 = 0.0
    for v in x { let s0 = Double(v) + c * s1 - s2; s2 = s1; s1 = s0 }
    let power = s1 * s1 + s2 * s2 - c * s1 * s2
    let amp = 2 * sqrt(max(power, 0)) / Double(x.count)
    return 20 * log10(max(amp / sqrt(2), 1e-12))
}

/// Feeds 1 s (screen first, so the microphone finds it buffered) and returns the mix.
func run(micGain: Float, appGain: Float, micDb: Double = -20, appDb: Double = -20) -> (out: [Float], m: AudioMixer) {
    let m = AudioMixer()
    var out: [Float] = []
    let lock = NSLock()
    m.onMixedPCM = { s in lock.lock(); out += s; lock.unlock() }
    m.configure(mic: true, app: true, micGain: micGain, appGain: appGain)
    let n = 1024
    for k in 0..<47 {
        m.push(.app, tone(440, db: appDb, frames: n, start: k * n), hostUs: Int64(k * n) * 1_000_000 / 48_000)
        m.push(.mic, tone(1000, db: micDb, frames: n, start: k * n), hostUs: Int64(k * n) * 1_000_000 / 48_000)
    }
    Thread.sleep(forTimeInterval: 0.25)   // meters time out after 0.5 s without signal
    lock.lock(); defer { lock.unlock() }
    return (Array(out.dropFirst(4800)), m)   // skip the first 100 ms (converters settling)
}

var r = run(micGain: 1, appGain: 0.5)
var mic = level(r.out, 1000), app = level(r.out, 440)
check(abs(mic - (-20)) < 0.5, String(format: "microphone at 100 %%: %.1f dB (expected -20)", mic))
check(abs(app - (-26)) < 0.5, String(format: "screen at 50 %%: %.1f dB (expected -26)", app))
var meters = r.m.meters
check(abs(meters.mic.rms - (-20)) < 1 && abs(meters.app.rms - (-26)) < 1,
      String(format: "strip meters: microphone %.1f dB, screen %.1f dB", meters.mic.rms, meters.app.rms))
check(meters.output.rms > -20 && meters.output.rms < -18 && !meters.clipped,
      String(format: "output meter %.1f dB, no clipping", meters.output.rms))

r = run(micGain: 0, appGain: 1)
mic = level(r.out, 1000); app = level(r.out, 440)
check(mic < -70 && abs(app - (-20)) < 0.5, String(format: "microphone muted: 1 kHz %.0f dB (only leakage of the 440 Hz tone), screen still %.1f dB", mic, app))

r = run(micGain: 1.5, appGain: 1)
mic = level(r.out, 1000)
check(abs(mic - (-20 + 3.5)) < 0.5, String(format: "microphone at 150 %%: %.1f dB (+3.5 dB)", mic))

r = run(micGain: 1.5, appGain: 1.5, micDb: -1, appDb: -1)
meters = r.m.meters
check(meters.clipped && meters.output.peak > -0.1 && (r.out.map(abs).max() ?? 0) <= 1, String(format: "too loud: clipping reported, output peak %.2f dB, never above full scale", meters.output.peak))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
