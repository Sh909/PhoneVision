// Microphone filter chain with synthetic signals (no device).   Tests/AudioFilters/run.sh
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }

let rate = 48_000.0
func tone(_ hz: Double, db: Double, seconds: Double = 2) -> [Float] {
    let a = pow(10, db / 20) * sqrt(2)   // RMS = db
    return (0..<Int(rate * seconds)).map { Float(a * sin(2 * .pi * hz * Double($0) / rate)) }
}
func noise(db: Double, seconds: Double = 2) -> [Float] {
    let a = pow(10, db / 20) * sqrt(3)
    return (0..<Int(rate * seconds)).map { _ in Float(a * Double.random(in: -1...1)) }
}
/// Runs in 1024-sample blocks (like the mixer) and measures the last second.
func run(_ s: AudioFilterSettings, _ x: [Float]) -> (out: [Float], db: Float, peak: Float) {
    let c = AudioFilterChain()
    c.settings = s
    var out: [Float] = []
    var i = 0
    while i < x.count { let j = min(i + 1024, x.count); out += c.process(Array(x[i..<j])); i = j }
    let tail = Array(out.suffix(Int(rate)))
    return (out, AudioFilterChain.levelDb(tail), tail.map(abs).max() ?? 0)
}
func only(_ f: (inout AudioFilterSettings) -> Void) -> AudioFilterSettings {
    var s = AudioFilterSettings()
    s.enabled = true; s.highPass = false; s.gate = false; s.compressor = false; s.limiter = false
    f(&s)
    return s
}

let t = tone(1000, db: -30)
var off = AudioFilterSettings(); off.enabled = false
check(run(off, t).out == t, "switched off: the audio is untouched")

let g = run(only { $0.gainDb = 6 }, t)
check(abs(g.db - (-24)) < 0.3, String(format: "gain +6 dB: -30 → %.1f dB", g.db))

let low = run(only { $0.highPass = true }, tone(20, db: -20))
let mid = run(only { $0.highPass = true }, tone(1000, db: -20))
check(low.db < -32, String(format: "high-pass removes 20 Hz rumble: -20 → %.1f dB", low.db))
check(abs(mid.db - (-20)) < 0.5, String(format: "high-pass keeps the voice (1 kHz): %.1f dB", mid.db))

let quiet = run(only { $0.gate = true; $0.gateThresholdDb = -50 }, noise(db: -62))
let voice = run(only { $0.gate = true; $0.gateThresholdDb = -50 }, t)
check(quiet.db < -90, String(format: "gate closes on background noise (-62 dB): → %.1f dB", quiet.db))
check(abs(voice.db - (-30)) < 0.5, String(format: "gate lets the voice through (-30 dB): %.1f dB", voice.db))

// Gate opening after silence must not click: the first 2 ms after the voice starts stay below the tone.
let burst = [Float](repeating: 0, count: Int(rate * 0.5)) + tone(1000, db: -20, seconds: 0.5)
let opened = run(only { $0.gate = true; $0.gateThresholdDb = -50 }, burst).out
let start = Int(rate * 0.5)
let firstMs = opened[start..<(start + 48)].map(abs).max() ?? 0
let later = opened[(start + 2400)..<(start + 2448)].map(abs).max() ?? 0
check(firstMs < later, String(format: "gate fades in (no click): first ms %.3f < steady %.3f", firstMs, later))

let loud = run(only { $0.compressor = true; $0.compressorThresholdDb = -20 }, tone(1000, db: -5))
let soft = run(only { $0.compressor = true; $0.compressorThresholdDb = -20 }, tone(1000, db: -35))
let spread = loud.db - soft.db
check(spread < 22, String(format: "compressor evens out levels: 30 dB apart → %.1f dB apart", spread))

let hot = run(only { $0.gainDb = 12; $0.limiter = true }, tone(1000, db: -3))
check(hot.peak <= 0.892, String(format: "limiter keeps peaks under -1 dBFS: peak %.3f (%.1f dBFS)", hot.peak, 20 * log10(hot.peak)))

let all = run(AudioFilterSettings(), t)
var allOn = AudioFilterSettings(); allOn.enabled = true
let full = run(allOn, t)
check(all.out == t && abs(full.db - (-30)) < 6, String(format: "default chain (all on) keeps a -30 dB voice audible: %.1f dB", full.db))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
