import Foundation
import ApplicationServices
import AppKit
setvbuf(stdout, nil, _IONBF, 0)

// UI test driver for PhoneVision (Mac): lists sliders, drags them with real mouse events and
// measures value/position during and after the drag (jumps and layout shifts).

func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v else { return nil }
    return v as? T
}

func point(_ e: AXUIElement) -> CGPoint? {
    guard let v: AXValue = attr(e, kAXPositionAttribute) else { return nil }
    var p = CGPoint.zero; AXValueGetValue(v, .cgPoint, &p); return p
}

func size(_ e: AXUIElement) -> CGSize? {
    guard let v: AXValue = attr(e, kAXSizeAttribute) else { return nil }
    var s = CGSize.zero; AXValueGetValue(v, .cgSize, &s); return s
}

func number(_ e: AXUIElement, _ a: String) -> Double? { (attr(e, a) as NSNumber?)?.doubleValue }

func all(_ e: AXUIElement, depth: Int = 0, into out: inout [AXUIElement]) {
    out.append(e)
    guard depth < 60, let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) else { return }
    for k in kids { all(k, depth: depth + 1, into: &out) }
}

// PVUI_PID picks one instance when several are open (e.g. one run from Xcode).
let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: "com.angelfernandez.phonevision")
let wantedPid = ProcessInfo.processInfo.environment["PVUI_PID"].flatMap { Int32($0) }
guard let app = candidates.first(where: { wantedPid == nil || $0.processIdentifier == wantedPid }) else {
    print("PhoneVision not running"); exit(1)
}
app.activate()
let axApp = AXUIElementCreateApplication(app.processIdentifier)
guard let windows: [AXUIElement] = attr(axApp, kAXWindowsAttribute), let win = windows.first else { print("no window"); exit(1) }

func elements() -> [AXUIElement] { var out: [AXUIElement] = []; all(win, into: &out); return out }
func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) ?? "" }
func label(_ e: AXUIElement) -> String {
    (attr(e, kAXDescriptionAttribute) as String?) ?? (attr(e, kAXTitleAttribute) as String?) ?? (attr(e, kAXValueAttribute) as String?) ?? ""
}

func sliders() -> [AXUIElement] { elements().filter { role($0) == kAXSliderRole } }

/// Texts on screen (to detect layout shifts): label → y position.
func textPositions() -> [String: CGFloat] {
    var d: [String: CGFloat] = [:]
    for e in elements() where role(e) == kAXStaticTextRole {
        let t = label(e)
        if !t.isEmpty, let p = point(e), d[t] == nil, t.count < 40, !t.contains(where: \.isNumber) { d[t] = p.y }
    }
    return d
}

/// Tabs / segmented options (radio buttons): label → frame.
func radioFrames() -> [String: CGRect] {
    var d: [String: CGRect] = [:]
    let tabs: Set<String> = ["Video", "Cámara", "Guías", "Capturar", "Audio"]
    for e in elements() where role(e) == kAXRadioButtonRole || (role(e) == kAXButtonRole && tabs.contains(label(e))) {
        if let p = point(e), let s = size(e) { d[label(e) + "#\(d.count)"] = CGRect(origin: p, size: s) }
    }
    return d
}

/// Every visible control and label (texts with digits excluded: their content changes) → frame.
func allFrames() -> [String: CGRect] {
    var d: [String: CGRect] = [:]
    let roles: Set<String> = [kAXButtonRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXCheckBoxRole, kAXStaticTextRole,
                              kAXSliderRole, kAXTextFieldRole]
    for e in elements() where roles.contains(role(e)) {
        let l = label(e)
        if role(e) == kAXStaticTextRole && l.contains(where: \.isNumber) { continue }
        guard let p = point(e), let s = size(e) else { continue }
        var key = role(e) + ":" + l
        var n = 0
        while d[key + "#\(n)"] != nil { n += 1 }
        key += "#\(n)"
        d[key] = CGRect(origin: p, size: s)
    }
    return d
}

func post(_ type: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "list":
    for (i, s) in sliders().enumerated() {
        let p = point(s) ?? .zero, sz = size(s) ?? .zero
        print(i, label(s), "value", number(s, kAXValueAttribute) ?? -1, "range", number(s, kAXMinValueAttribute) ?? -1,
              "-", number(s, kAXMaxValueAttribute) ?? -1, "at", Int(p.x), Int(p.y), "w", Int(sz.width))
    }
    for e in elements() where role(e) == kAXPopUpButtonRole { print("popup:", label(e)) }
case "select":
    // select <current popup value> <item title>
    let current = args.dropFirst().first ?? "", item = args.dropFirst(2).first ?? ""
    guard let pop = elements().first(where: { role($0) == kAXPopUpButtonRole && label($0) == current }) else { print("popup not found"); exit(1) }
    AXUIElementPerformAction(pop, kAXPressAction as CFString)
    Thread.sleep(forTimeInterval: 0.6)
    var menuItems: [AXUIElement] = []
    all(axApp, into: &menuItems)
    if let it = menuItems.first(where: { role($0) == kAXMenuItemRole && label($0) == item })
        ?? menuItems.first(where: { role($0) == kAXMenuItemRole && label($0).hasPrefix(item) }) {
        AXUIElementPerformAction(it, kAXPressAction as CFString); print("selected", item)
    } else { print("item not found") }
case "drag":
    // drag <slider index> <from fraction> <to fraction> <seconds>
    let a = Array(args.dropFirst())
    let idx = Int(a[0])!, from = Double(a[1])!, to = Double(a[2])!, secs = Double(a.count > 3 ? a[3] : "1.5")!
    var list = sliders()
    guard idx < list.count else { print("no slider", idx); exit(1) }
    let s = list[idx]
    let p0 = point(s)!, sz = size(s)!
    let lo = number(s, kAXMinValueAttribute) ?? 0, hi = number(s, kAXMaxValueAttribute) ?? 1
    let inset: CGFloat = 10   // knob half-width: the track starts a bit inside the frame
    func x(_ f: Double) -> CGFloat { p0.x + inset + CGFloat(f) * (sz.width - 2 * inset) }
    let y = p0.y + sz.height / 2
    let texts0 = textPositions()
    // Click on the knob (current value) first, then drag.
    let cur = ((number(s, kAXValueAttribute) ?? lo) - lo) / max(hi - lo, 1e-9)
    post(.mouseMoved, CGPoint(x: x(cur), y: y)); Thread.sleep(forTimeInterval: 0.15)
    post(.leftMouseDown, CGPoint(x: x(cur), y: y)); Thread.sleep(forTimeInterval: 0.05)
    let steps = Int(secs * 40)
    var samples: [(t: Double, want: Double, got: Double, sx: CGFloat, sy: CGFloat)] = []
    let radios0 = radioFrames()
    let all0 = allFrames()
    var anyMoved: [String: CGFloat] = [:]
    var radioMoves: [String: CGFloat] = [:]
    let t0 = Date()
    for i in 0...steps {
        let f = cur + (from - cur) * 0 + (to - from) * Double(i) / Double(steps) + (i == 0 ? from - cur : 0) * 0
        let ff = i == 0 ? from : from + (to - from) * Double(i) / Double(steps)
        _ = f
        post(.leftMouseDragged, CGPoint(x: x(ff), y: y))
        Thread.sleep(forTimeInterval: secs / Double(steps))
        list = sliders()
        if i % 4 == 0 {
            for (k, f) in radioFrames() {
                guard let f0 = radios0[k] else { radioMoves[k, default: 0] = 999; continue }
                let dmax = max(abs(f.minX - f0.minX), abs(f.minY - f0.minY), abs(f.width - f0.width), abs(f.height - f0.height))
                if dmax > 0.5 { radioMoves[k] = max(radioMoves[k] ?? 0, dmax) }
            }
            if radioFrames().count != radios0.count { radioMoves["(número de pestañas cambió)"] = 999 }
            for (k, f) in allFrames() {
                guard let f0 = all0[k] else { continue }
                if k.hasPrefix(kAXSliderRole) && k.contains("#\(idx)") { continue }
                let dmax = max(abs(f.minX - f0.minX), abs(f.minY - f0.minY), abs(f.width - f0.width), abs(f.height - f0.height))
                if dmax > 0.5 { anyMoved[k] = max(anyMoved[k] ?? 0, dmax) }
            }
        }
        if idx < list.count, let v = number(list[idx], kAXValueAttribute), let pp = point(list[idx]) {
            samples.append((Date().timeIntervalSince(t0), lo + ff * (hi - lo), v, pp.x, pp.y))
        }
    }
    post(.leftMouseUp, CGPoint(x: x(to), y: y))
    let tUp = Date().timeIntervalSince(t0)
    // After release: watch 2.5 s for echoes moving the slider.
    var after: [Double] = []
    for _ in 0..<25 {
        Thread.sleep(forTimeInterval: 0.1)
        list = sliders()
        if idx < list.count, let v = number(list[idx], kAXValueAttribute) { after.append(v) }
    }
    let texts1 = textPositions()
    // Analysis
    let range = hi - lo
    var backward = 0, maxLag = 0.0, moved = 0
    for i in 1..<samples.count {
        let dir = to >= from ? 1.0 : -1.0
        if (samples[i].got - samples[i - 1].got) * dir < -range * 0.01 { backward += 1 }
        maxLag = max(maxLag, abs(samples[i].got - samples[i].want) / range)
        if abs(samples[i].sx - samples[0].sx) > 0.5 || abs(samples[i].sy - samples[0].sy) > 0.5 { moved += 1 }
    }
    let final = after.last ?? .nan
    let afterJump = after.map { abs($0 - (lo + to * range)) / range }.max() ?? 0
    let shifted = texts0.filter { k, v in texts1[k].map { abs($0 - v) > 1 } ?? false }.map(\.key)
    print(String(format: "slider %d [%.3g…%.3g]: %d samples in %.2fs, backward jumps %d, max lag %.1f%%, slider moved in %d samples",
                 idx, lo, hi, samples.count, tUp, backward, maxLag * 100, moved))
    print(String(format: "  after release: final %.4g (wanted %.4g), max deviation %.1f%%", final, lo + to * range, afterJump * 100),
          "values:", after.map { String(format: "%.3g", $0) }.joined(separator: " "))
    print("  texts that moved:", shifted.isEmpty ? "none" : shifted.joined(separator: ", "))
    print("  any element that moved:", anyMoved.isEmpty ? "none" : anyMoved.map { "\($0.key) \(Int($0.value))pt" }.sorted().prefix(8).joined(separator: ", "))
    print("  tabs/segments that moved:", radioMoves.isEmpty ? "none" : radioMoves.map { "\($0.key) \(Int($0.value))pt" }.sorted().joined(separator: ", "))
    if CommandLine.arguments.contains("-v") {
        for smp in samples where Int(smp.t * 10) % 3 == 0 {
            print(String(format: "   t=%.2f want=%.3g got=%.3g slider at (%.1f, %.1f)", smp.t, smp.want, smp.got, smp.sx, smp.sy))
        }
    }
case "press":
    // press <title>: buttons, tabs, segmented options, checkboxes
    let title = args.dropFirst().first ?? ""
    let nth = Int(args.dropFirst(2).first ?? "1") ?? 1
    let matches = elements().filter { [kAXRadioButtonRole, kAXButtonRole, kAXCheckBoxRole].contains(role($0)) && label($0) == title }
    if matches.count >= nth, case let e = matches[nth - 1] {
        AXUIElementPerformAction(e, kAXPressAction as CFString); print("pressed", title)
    } else {
        print("not found:", title, "— available:", elements().filter { [kAXRadioButtonRole, kAXCheckBoxRole].contains(role($0)) }.map(label).joined(separator: " | "))
    }
default:
    print("usage: list | select <popup value> <item> | drag <i> <from> <to> [secs]")
}
