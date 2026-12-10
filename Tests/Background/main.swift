import Foundation
import CoreImage
import CoreVideo

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FALLO ") + what); if !ok { failures += 1 } }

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
check(!active0 && out0 == nil, "al 0 % no se procesa nada: la imagen pasa intacta")
let (active04, out04) = run(0.004)
check(!active04 && out04 == nil, "0,4 % (se ve como 0 %) tampoco")

let (_, light) = run(0.05)
let lightC = light.map(stripeContrast) ?? -1
print("      contraste de las rayas: original \(original), 5 % \(lightC)")
check(lightC > original / 3, "un desenfoque suave (5 %) suaviza sin borrar el detalle")
let (_, strong) = run(1)
let strongC = strong.map(stripeContrast) ?? -1
print("      al 100 %: \(strongC)")
check(strongC >= 0 && strongC < 15, "al 100 % las rayas desaparecen")

check(BlurPlan.make(amount: 0, shortSide: 1080) == nil, "plan: 0 % = sin desenfoque")
let p5 = BlurPlan.make(amount: 0.05, shortSide: 1080)!
check(p5.scale == 1 && abs(p5.sigma - 4) < 0.01, "plan: 5 % a resolución completa, sigma 4 (\(p5))")
let p100 = BlurPlan.make(amount: 1, shortSide: 1080)!
check(p100.scale == 0.25 && abs(p100.sigma - 20) < 0.01, "plan: 100 % igual que antes (copia a 1/4, sigma 20)")
let p4k = BlurPlan.make(amount: 0.5, shortSide: 2160)!, p1k = BlurPlan.make(amount: 0.5, shortSide: 1080)!
check(abs(p4k.sigma / p4k.scale - 2 * p1k.sigma / p1k.scale) < 0.01, "plan: el mismo aspecto en 4K que en 1080p")

print(failures == 0 ? "ALL PASSED" : "\(failures) fallos")
exit(failures == 0 ? 0 : 1)
