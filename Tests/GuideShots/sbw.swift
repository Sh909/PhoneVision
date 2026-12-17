// swift sbw.swift APP LANG: the sidebar's minimum width in points for that language (same formula as DesktopRootView.sidebarMinWidth)
import AppKit
let app = CommandLine.arguments[1] + "/Contents/Resources/"
let l = CommandLine.arguments[2]
let t = NSDictionary(contentsOfFile: app + "\(l).lproj/Localizable.strings") as? [String: String] ?? [:]
let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
let w = ["Ajustes", "Ocultar"].map { max(38, ((t[$0] ?? $0) as NSString).size(withAttributes: [.font: font]).width) }.reduce(0, +)
print(Int(max(250, (170 + w).rounded(.up))))
