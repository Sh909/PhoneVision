#if os(macOS)
import Foundation

/// Microphone filters, in the order they run: gain → high-pass (80 Hz) → noise gate →
/// compressor → limiter. 48 kHz mono float. Saved; every part can be switched off.
struct AudioFilterSettings: Codable, Equatable {
    var enabled = false
    var gainDb = 0.0
    var highPass = true
    var gate = true
    /// Below this level (dBFS) the gate closes.
    var gateThresholdDb = -50.0
    var compressor = true
    /// Above this level (dBFS) the compressor reduces the level (4:1).
    var compressorThresholdDb = -20.0
    var limiter = true

    init() {}

    /// Tolerant decoding: fields added later keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AudioFilterSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? d.gainDb
        highPass = try c.decodeIfPresent(Bool.self, forKey: .highPass) ?? d.highPass
        gate = try c.decodeIfPresent(Bool.self, forKey: .gate) ?? d.gate
        gateThresholdDb = try c.decodeIfPresent(Double.self, forKey: .gateThresholdDb) ?? d.gateThresholdDb
        compressor = try c.decodeIfPresent(Bool.self, forKey: .compressor) ?? d.compressor
        compressorThresholdDb = try c.decodeIfPresent(Double.self, forKey: .compressorThresholdDb) ?? d.compressorThresholdDb
        limiter = try c.decodeIfPresent(Bool.self, forKey: .limiter) ?? d.limiter
    }
}

/// The filter chain with its running state (envelopes, filter memory). Not thread-safe: one
/// audio queue calls `process`.
final class AudioFilterChain {
    var settings = AudioFilterSettings()
    let sampleRate: Double

    // High-pass biquad (RBJ cookbook), 80 Hz, Q 0.707.
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    // Gate.
    private var gateEnv = 0.0
    private var gateGain = 0.0
    private var gateHold = 0
    // Compressor and limiter envelopes.
    private var compEnv = 0.0
    private var limitEnv = 0.0
    /// Output level of the last block (dBFS), for the meter.
    private(set) var outputDb: Float = -160
    /// Gain reduction of the compressor/limiter in the last block (dB, ≤ 0).
    private(set) var reductionDb: Float = 0

    init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        let w0 = 2 * Double.pi * 80 / sampleRate
        let alpha = sin(w0) / (2 * 0.7071)
        let cosw = cos(w0)
        let a0 = 1 + alpha
        b0 = (1 + cosw) / 2 / a0
        b1 = -(1 + cosw) / a0
        b2 = (1 + cosw) / 2 / a0
        a1 = -2 * cosw / a0
        a2 = (1 - alpha) / a0
    }

    /// Smoothing coefficient for a time constant in milliseconds.
    private func coef(_ ms: Double) -> Double { exp(-1 / (sampleRate * ms / 1000)) }

    func reset() {
        x1 = 0; x2 = 0; y1 = 0; y2 = 0
        gateEnv = 0; gateGain = 0; gateHold = 0
        compEnv = 0; limitEnv = 0
    }

    func process(_ input: [Float]) -> [Float] {
        let s = settings
        guard s.enabled else {
            outputDb = Self.levelDb(input)
            reductionDb = 0
            return input
        }
        let gain = pow(10, s.gainDb / 20)
        let gateOpen = pow(10, s.gateThresholdDb / 20)
        let gateClose = gateOpen * 0.5             // 6 dB of hysteresis: no chatter
        let compThr = s.compressorThresholdDb
        let ratio = 4.0
        let makeup = pow(10, -compThr * (1 - 1 / ratio) * 0.35 / 20)   // gentle auto make-up
        let ceiling = pow(10, -1.0 / 20)           // -1 dBFS
        let envA = coef(5), envR = coef(120)
        let gainA = coef(2), gainR = coef(150)
        let compA = coef(10), compR = coef(150)
        let limR = coef(60)
        let holdSamples = Int(sampleRate * 0.15)
        var out = [Float](repeating: 0, count: input.count)
        var minGain = 1.0
        for i in input.indices {
            var x = Double(input[i]) * gain
            if s.highPass {
                let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = x; y2 = y1; y1 = y
                x = y
            }
            if s.gate {
                let a = abs(x)
                gateEnv = a > gateEnv ? envA * gateEnv + (1 - envA) * a : envR * gateEnv + (1 - envR) * a
                var target = gateGain > 0.5 ? 1.0 : 0.0
                if gateEnv > gateOpen { target = 1; gateHold = holdSamples }
                else if gateEnv < gateClose { if gateHold > 0 { gateHold -= 1 } else { target = 0 } }
                gateGain = target > gateGain ? gainA * gateGain + (1 - gainA) * target : gainR * gateGain + (1 - gainR) * target
                x *= gateGain
            }
            if s.compressor {
                let a = abs(x)
                compEnv = a > compEnv ? compA * compEnv + (1 - compA) * a : compR * compEnv + (1 - compR) * a
                let envDb = 20 * log10(max(compEnv, 1e-9))
                var g = makeup
                if envDb > compThr { g *= pow(10, -(envDb - compThr) * (1 - 1 / ratio) / 20) }
                minGain = min(minGain, g / makeup)
                x *= g
            }
            if s.limiter {
                let a = abs(x)
                limitEnv = a > limitEnv ? a : limR * limitEnv + (1 - limR) * a   // instant attack
                if limitEnv > ceiling {
                    let g = ceiling / limitEnv
                    minGain = min(minGain, g)
                    x *= g
                }
            }
            out[i] = Float(max(-1, min(1, x)))
        }
        outputDb = Self.levelDb(out)
        reductionDb = Float(20 * log10(max(minGain, 1e-6)))
        return out
    }

    static func levelDb(_ s: [Float]) -> Float {
        guard !s.isEmpty else { return -160 }
        var sum: Float = 0
        for v in s { sum += v * v }
        let rms = (sum / Float(s.count)).squareRoot()
        return rms > 0 ? 20 * log10(rms) : -160
    }
}
#endif
