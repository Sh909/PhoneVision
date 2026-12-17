// swift tabs.swift tabs IMAGE...    x centres (0…1) of the 5 tab icons in guide-settings-<lang>.jpg
// swift tabs.swift headers IMAGE... x (0…1) just after the section titles of guide-connect-<lang>.jpg
//                                   at the rows of its marks 2, 3 and 4
import AppKit

let mode = CommandLine.arguments[1]

for path in CommandLine.arguments.dropFirst(2) {
    guard let img = NSImage(contentsOfFile: path), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print(path, "?"); continue
    }
    let w = cg.width, h = cg.height
    let rep = NSBitmapImageRep(cgImage: cg)
    func bright(_ x: Int, _ y: Int) -> CGFloat {
        rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0
    }
    var out: [String] = []
    if mode == "tabs" {
        // Icon row: 60…90 of 935 (the label row is just below). Columns with light pixels are
        // grouped into clusters, one per icon.
        let y0 = Int(Double(h) * 60 / 935), y1 = Int(Double(h) * 90 / 935)
        var lit = [Bool](repeating: false, count: w)
        for x in 0..<w { lit[x] = (y0..<y1).contains { bright(x, $0) > 0.5 } }
        var clusters: [(Int, Int)] = []
        for x in 0..<w where lit[x] {
            if let last = clusters.last, x - last.1 <= 12 { clusters[clusters.count - 1].1 = x } else { clusters.append((x, x)) }
        }
        out = clusters.filter { $0.1 - $0.0 > 8 }.map { String(format: "%.4f", Double($0.0 + $0.1) / 2 / Double(w)) }
    } else {
        // Section titles are grey text alone on their row: the last lit column ends the title.
        for fy in [0.40, 0.61, 0.046] {
            let yc = Int(fy * Double(h)), y0 = max(0, yc - 10), y1 = min(h, yc + 10)
            let last = (0..<(w - 40)).last { x in (y0..<y1).contains { bright(x, $0) > 0.3 } } ?? 0
            out.append(String(format: "%.4f", Double(last + 48) / Double(w)))
        }
    }
    print((path as NSString).lastPathComponent, out.joined(separator: " "))
}
