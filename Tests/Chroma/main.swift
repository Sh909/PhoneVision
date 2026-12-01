// Chroma key with a synthetic picture (no camera).   Tests/Chroma/run.sh
import Foundation
import CoreImage

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }

let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
// Patches: (name, colour, should be kept)
let patches: [(String, [Double], Bool)] = [
    ("green screen", [0.15, 0.72, 0.25], false),
    ("green screen in shadow", [0.07, 0.38, 0.12], false),
    ("green screen, bright spot", [0.35, 0.9, 0.45], false),
    ("skin", [0.85, 0.62, 0.5], true),
    ("white shirt", [0.95, 0.95, 0.95], true),
    ("dark hair", [0.1, 0.08, 0.06], true),
    ("blue jeans", [0.2, 0.3, 0.6], true),
    ("skin with a green cast", [0.62, 0.7, 0.5], true),
]
let w = 40
var img = CIImage.empty()
for (i, p) in patches.enumerated() {
    let c = CIColor(red: p.1[0], green: p.1[1], blue: p.1[2], colorSpace: space)!
    img = CIImage(color: c).cropped(to: CGRect(x: i * w, y: 0, width: w, height: w)).composited(over: img)
}
func sample(_ i: CIImage, _ k: Int) -> [Double] {
    var px = [Float](repeating: 0, count: 4)
    ctx.render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: k * w + w / 2, y: w / 2, width: 1, height: 1), format: .RGBAf, colorSpace: space)
    return px.map(Double.init)
}

let keyer = ChromaKeyer()
var s = ChromaSettings()
let (mask, picture) = keyer.apply(img, s)
for (i, p) in patches.enumerated() {
    let m = sample(mask, i)[0]
    check(p.2 ? m > 0.95 : m < 0.05, String(format: "%@: mask %.2f (%@)", p.0, m, p.2 ? "kept" : "removed"))
}
// Despill: the green cast on skin is reduced, the white shirt and the jeans stay as they were.
let cast = sample(picture, 7), castIn = patches[7].1
check(cast[1] < castIn[1] - 0.05 && abs(cast[0] - castIn[0]) < 0.1,
      String(format: "spill: green cast on skin %.2f → %.2f", castIn[1], cast[1]))
let shirt = sample(picture, 4)
check(abs(shirt[0] - 0.95) < 0.03 && abs(shirt[1] - 0.95) < 0.03 && abs(shirt[2] - 0.95) < 0.03, "spill leaves white alone")
let jeans = sample(picture, 6)
check(abs(jeans[2] - 0.6) < 0.05, "spill leaves blue alone")

// A blue screen with the blue preset: now the jeans would key out (expected), skin stays.
s.color = ChromaSettings.blue
let (blueMask, _) = keyer.apply(img, s)
check(sample(blueMask, 3)[0] > 0.95 && sample(blueMask, 0)[0] > 0.95, "blue key keeps skin and the green screen")

// Similarity: a tight key leaves the shadowed green; a loose one removes it.
s = ChromaSettings(); s.similarity = 0.0; s.smoothness = 0.0
let tight = sample(keyer.apply(img, s).mask, 1)[0]
check(tight > 0.5, String(format: "tight similarity keeps the shadowed green (%.2f)", tight))

// A white wall as the key (no green screen): the wall goes, dark and grey things stay.
s = ChromaSettings(); s.color = [0.92, 0.92, 0.9]; s.similarity = 0.3
let wallKeyer = ChromaKeyer()
let (wallMask, _) = wallKeyer.apply(img, s)
let wallOut = sample(wallMask, 4)[0], hairKept = sample(wallMask, 5)[0], skinKept = sample(wallMask, 3)[0]
check(wallOut < 0.05 && hairKept > 0.95 && skinKept > 0.95,
      String(format: "white key: white %.2f out, dark hair %.2f and skin %.2f kept", wallOut, hairKept, skinKept))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
