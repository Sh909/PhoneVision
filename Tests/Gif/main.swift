import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// A tiny GIF writer: 4-colour palette, frames that cover only part of the canvas (like the
// optimized GIFs found online), "do not dispose" so each frame builds on the previous one.
// LZW with a clear code every 2 pixels: codes never grow past 3 bits, so no table logic.
struct Frame { var x, y, w, h: Int; var color: UInt8; var delayCs: UInt16 }

func gif(width: Int, height: Int, frames: [Frame]) -> Data {
    var d = Data("GIF89a".utf8)
    func u16(_ v: Int) { d.append(UInt8(v & 0xff)); d.append(UInt8(v >> 8)) }
    u16(width); u16(height)
    d.append(0b1000_0001)   // global table, 4 colours
    d.append(0); d.append(0)
    d.append(contentsOf: [0, 0, 0, 0, 0, 255, 255, 0, 0, 0, 255, 0])   // black, blue, red, green
    d.append(contentsOf: [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0])   // loop forever
    for f in frames {
        d.append(contentsOf: [0x21, 0xF9, 4, 0b0000_0100]); u16(Int(f.delayCs)); d.append(0); d.append(0)
        d.append(0x2C); u16(f.x); u16(f.y); u16(f.w); u16(f.h); d.append(0)
        d.append(2)   // LZW minimum code size
        var bits: UInt32 = 0, n = 0
        var bytes: [UInt8] = []
        func put(_ code: Int) {
            bits |= UInt32(code) << n; n += 3
            while n >= 8 { bytes.append(UInt8(bits & 0xff)); bits >>= 8; n -= 8 }
        }
        for i in 0..<(f.w * f.h) {
            if i % 2 == 0 { put(4) }
            put(Int(f.color))
        }
        put(5)
        if n > 0 { bytes.append(UInt8(bits & 0xff)) }
        var i = 0
        while i < bytes.count {
            let c = min(255, bytes.count - i)
            d.append(UInt8(c)); d.append(contentsOf: bytes[i..<i + c]); i += c
        }
        d.append(0)
    }
    d.append(0x3B)
    return d
}

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok    " : "FALLO ") + what)
    if !ok { failures += 1 }
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let ctx = CIContext()

/// RGB of a pixel, top-left origin.
func pixel(_ img: CIImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
    let cg = ctx.createCGImage(img, from: img.extent)!
    var p = [UInt8](repeating: 0, count: 4)
    let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
    return (Int(p[0]), Int(p[1]), Int(p[2]))
}
func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool { abs(a.0 - b.0) < 40 && abs(a.1 - b.1) < 40 && abs(a.2 - b.2) < 40 }

// 1. Partial frames: blue background, then a red corner, then a green corner.
let small = out.appendingPathComponent("parcial.gif")
try gif(width: 40, height: 40, frames: [
    Frame(x: 0, y: 0, w: 40, h: 40, color: 1, delayCs: 50),
    Frame(x: 0, y: 0, w: 10, h: 10, color: 2, delayCs: 25),
    Frame(x: 30, y: 30, w: 10, h: 10, color: 3, delayCs: 1),
]).write(to: small)
if let p = PictureLoader.load(small) {
    check(p.isAnimated && p.frames.count == 3, "3 fotogramas (\(p.frames.count))")
    check(p.size == CGSize(width: 40, height: 40), "tamaño 40×40 (\(p.size))")
    let want = [0.5, 0.75, 0.85]
    check(zip(p.frameEnds, want).allSatisfy { abs($0 - $1) < 0.001 }, "tiempos 0,5 · 0,25 · 0,1 s (\(p.frameEnds))")
    let last = p.frames[2]
    check(near(pixel(last, 20, 20), (0, 0, 255)), "último fotograma: el centro sigue azul \(pixel(last, 20, 20))")
    check(near(pixel(last, 5, 5), (255, 0, 0)), "último fotograma: conserva la esquina roja \(pixel(last, 5, 5))")
    check(near(pixel(last, 35, 35), (0, 255, 0)), "último fotograma: esquina verde \(pixel(last, 35, 35))")
    check(near(pixel(p.frames[1], 35, 35), (0, 0, 255)), "segundo fotograma: aún sin verde")
    let idx = [0.0, 0.49, 0.5, 0.6, 0.8, 0.86, 1.36].map { LoadedPicture.frameIndex(ends: p.frameEnds, at: $0) }
    check(idx == [0, 0, 1, 1, 2, 0, 1], "fotograma según la hora, en bucle (\(idx))")
} else {
    check(false, "no se pudo abrir el GIF")
}

// 2. A large animation is made smaller (at most 1280 px) but keeps its shape.
let wide = out.appendingPathComponent("ancho.gif")
try gif(width: 1600, height: 400, frames: [
    Frame(x: 0, y: 0, w: 1600, h: 400, color: 1, delayCs: 10),
    Frame(x: 0, y: 0, w: 100, h: 100, color: 2, delayCs: 10),
]).write(to: wide)
if let p = PictureLoader.load(wide) {
    check(p.size == CGSize(width: 1280, height: 320), "GIF grande reducido a 1280×320 (\(p.size))")
} else { check(false, "no se pudo abrir el GIF grande") }

// 3. A still picture (and a one-frame GIF) is not an animation.
let one = out.appendingPathComponent("uno.gif")
try gif(width: 20, height: 20, frames: [Frame(x: 0, y: 0, w: 20, h: 20, color: 3, delayCs: 0)]).write(to: one)
let still = PictureLoader.load(one)
check(still != nil && still?.isAnimated == false && still?.frames.isEmpty == true, "GIF de un fotograma: imagen fija")

// 4. Animated PNG written by ImageIO: also plays.
let apng = out.appendingPathComponent("anim.png")
if let dest = CGImageDestinationCreateWithURL(apng as CFURL, UTType.png.identifier as CFString, 2, nil) {
    for c in [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)] {
        let bc = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bc.setFillColor(c); bc.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        CGImageDestinationAddImage(dest, bc.makeImage()!, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.2]] as CFDictionary)
    }
    CGImageDestinationFinalize(dest)
}
let ap = PictureLoader.load(apng)
check(ap?.frames.count == 2 && abs((ap?.frameEnds.last ?? 0) - 0.4) < 0.01, "PNG animado: 2 fotogramas, 0,4 s (\(ap?.frameEnds ?? []))")

print(failures == 0 ? "Todo bien" : "\(failures) fallos")
exit(failures == 0 ? 0 : 1)
