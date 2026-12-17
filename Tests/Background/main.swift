import Foundation
import CoreImage
import CoreVideo

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }

// 1920×1080: a green backdrop with fine dark-green stripes (24 px), a grey "person" in the middle.
let W = 1920, H = 1080
func frame() -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, W, H, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pb)
    let p = pb!
    CVPixelBufferLockBaseAddress(p, [])
    let base = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRow(p)
    for y in 0..<H { for x in 0..<W {
        let o = y * row + x * 4
        let person = x > 760 && x < 1160 && y > 240
        let (r, g, b): (UInt8, UInt8, UInt8) = person ? (150, 140, 135) : ((x / 12) % 2 == 0 ? (20, 200, 40) : (10, 110, 20))
        base[o] = b; base[o + 1] = g; base[o + 2] = r; base[o + 3] = 255
    } }
    CVPixelBufferUnlockBaseAddress(p, [])
    return p
}

/// Contrast of the stripes in a background patch (max − min of green).
func stripeContrast(_ pb: CVPixelBuffer) -> Int {
    CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRow(pb)
    var lo = 255, hi = 0
    for x in 200..<300 { let g = Int(base[500 * row + x * 4 + 1]); lo = min(lo, g); hi = max(hi, g) }
    return hi - lo
}

let input = frame()
let original = stripeContrast(input)
func run(_ amount: Double) -> (Bool, CVPixelBuffer?) {
    let p = BackgroundProcessor()
    var c = BackgroundConfig()
    c.mode = .blur; c.source = .chroma; c.blurAmount = amount; c.edgeSoftness = 1
    p.configure(c)
    return (p.isActive, p.process(input, rotation: 0, captureUs: 0, phoneData: false))
}

let (active0, out0) = run(0)
check(!active0 && out0 == nil, "at 0 % nothing is processed: the picture passes untouched")
let (active04, out04) = run(0.004)
check(!active04 && out04 == nil, "0.4 % (shown as 0 %) neither")

let (_, light) = run(0.05)
let lightC = light.map(stripeContrast) ?? -1
print("      stripe contrast: original \(original), 5 % \(lightC)")
check(lightC > original / 3, "a light blur (5 %) softens without erasing detail")
let (_, strong) = run(1)
let strongC = strong.map(stripeContrast) ?? -1
print("      at 100 %: \(strongC)")
check(strongC >= 0 && strongC < 15, "at 100 % the stripes disappear")

check(BlurPlan.make(amount: 0, shortSide: 1080) == nil, "plan: 0 % = no blur")
let p5 = BlurPlan.make(amount: 0.05, shortSide: 1080)!
check(p5.scale == 1 && abs(p5.sigma - 4) < 0.01, "plan: 5 % at full resolution, sigma 4 (\(p5))")
let p100 = BlurPlan.make(amount: 1, shortSide: 1080)!
check(p100.scale == 0.25 && abs(p100.sigma - 20) < 0.01, "plan: 100 % same as before (1/4 copy, sigma 20)")
let p4k = BlurPlan.make(amount: 0.5, shortSide: 2160)!, p1k = BlurPlan.make(amount: 0.5, shortSide: 1080)!
check(abs(p4k.sigma / p4k.scale - 2 * p1k.sigma / p1k.scale) < 0.01, "plan: the same look in 4K as in 1080p")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
