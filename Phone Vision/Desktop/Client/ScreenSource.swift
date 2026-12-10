#if os(macOS)
import Foundation
import AppKit
import Combine
import ScreenCaptureKit

enum ScreenCaptureKind: String, Codable, CaseIterable, Identifiable, Hashable {
    case display = "Pantalla", window = "Ventana", app = "Aplicación"
    var id: String { rawValue }
}

/// What to capture and how (saved). Windows are found again by app + title, because their
/// numbers change every time the app opens them.
struct ScreenCaptureSettings: Codable, Equatable {
    var kind: ScreenCaptureKind = .display
    var displayID: UInt32?
    var windowBundleID: String?
    var windowTitle: String?
    var appBundleID: String?
    var fps: Int = 30
    var showCursor = true
    /// Also capture the audio (the app's, or the whole system's for a display).
    var audio = false
    /// Highlight mouse clicks in the capture.
    var showClicks = false
    /// Region of the content to capture (fractions, top-left origin); nil = all of it.
    var crop: CGRect?

    /// What is captured (not how): a change here needs a new content filter.
    var targetKey: String {
        switch kind {
        case .display: return "d\(displayID ?? 0)"
        case .window: return "w\(windowBundleID ?? "")|\(windowTitle ?? "")"
        case .app: return "a\(appBundleID ?? "")"
        }
    }

    /// Zoom of the region (1 = everything).
    var zoom: Double {
        guard let c = crop else { return 1 }
        return 1 / Double(max(c.width, c.height, 0.01))
    }

    init() {}

    /// Tolerant decoding: a saved configuration without the newer fields keeps the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScreenCaptureSettings()
        kind = try c.decodeIfPresent(ScreenCaptureKind.self, forKey: .kind) ?? d.kind
        displayID = try c.decodeIfPresent(UInt32.self, forKey: .displayID)
        windowBundleID = try c.decodeIfPresent(String.self, forKey: .windowBundleID)
        windowTitle = try c.decodeIfPresent(String.self, forKey: .windowTitle)
        appBundleID = try c.decodeIfPresent(String.self, forKey: .appBundleID)
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? d.fps
        showCursor = try c.decodeIfPresent(Bool.self, forKey: .showCursor) ?? d.showCursor
        audio = try c.decodeIfPresent(Bool.self, forKey: .audio) ?? d.audio
        showClicks = try c.decodeIfPresent(Bool.self, forKey: .showClicks) ?? d.showClicks
        crop = try c.decodeIfPresent(CGRect.self, forKey: .crop)
    }
}

/// A named setup ("Clase", "Demo de app"…): what to capture and how, plus the camera box.
struct ScreenPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var screen: ScreenCaptureSettings
    var pip: PipSettings

    init(name: String, screen: ScreenCaptureSettings, pip: PipSettings) {
        self.name = name
        self.screen = screen
        self.pip = pip
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Configuración"
        screen = try c.decodeIfPresent(ScreenCaptureSettings.self, forKey: .screen) ?? ScreenCaptureSettings()
        pip = try c.decodeIfPresent(PipSettings.self, forKey: .pip) ?? PipSettings()
    }
}

/// One thing that can be captured, as listed in the panel.
struct ScreenTarget: Identifiable, Hashable {
    let id: String
    let kind: ScreenCaptureKind
    let title: String
    let subtitle: String
    let bundleID: String?
    let pid: pid_t?
    let displayID: UInt32?
    let windowTitle: String?
}

/// The screen as a picture source: lists displays, windows and apps (ScreenCaptureKit), keeps
/// the saved choice, and runs the capture. PhoneVision's own windows are never captured.
@MainActor
final class ScreenSource: ObservableObject {
    enum Permission { case unknown, granted, denied }

    @Published var settings: ScreenCaptureSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
            if running { Task { await applyLive() } }
        }
    }
    @Published private(set) var displays: [ScreenTarget] = []
    @Published private(set) var windows: [ScreenTarget] = []
    @Published private(set) var apps: [ScreenTarget] = []
    @Published private(set) var permission: Permission = CGPreflightScreenCaptureAccess() ? .granted : .unknown
    @Published private(set) var running = false
    @Published private(set) var starting = false
    @Published private(set) var activeName: String?
    @Published var error: String?
    @Published var presets: [ScreenPreset] {
        didSet { d.set(try? JSONEncoder().encode(presets), forKey: "pv.screen.presets") }
    }

    weak var client: PhoneClient?
    let capture = ScreenCapture()
    private var content: SCShareableContent?
    /// The running capture's content filter and what it points to.
    private var activeFilter: SCContentFilter?
    private var activeTarget = ""
    private var watchTimer: Timer?
    private let d = UserDefaults.standard

    init() {
        settings = d.data(forKey: "pv.screen").flatMap { try? JSONDecoder().decode(ScreenCaptureSettings.self, from: $0) } ?? ScreenCaptureSettings()
        presets = d.data(forKey: "pv.screen.presets").flatMap { try? JSONDecoder().decode([ScreenPreset].self, from: $0) } ?? []
        capture.onStopped = { [weak self] reason in
            Task { @MainActor [weak self] in self?.lost(reason) }
        }
    }

    // MARK: Lists

    /// Reads what can be captured now. Asking ScreenCaptureKit is also what makes macOS show
    /// the permission prompt the first time.
    func refresh() async {
        do {
            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            content = c
            permission = .granted
            build(c)
        } catch {
            let ns = error as NSError
            if ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.userDeclined.rawValue {
                permission = .denied
            } else {
                self.error = ScreenCapture.describe(error)
            }
        }
    }

    private func build(_ c: SCShareableContent) {
        let me = getpid()
        let names = Self.displayNames()
        displays = c.displays.enumerated().map { i, disp in
            let name = names[disp.displayID] ?? "Pantalla \(i + 1)"
            let main = disp.displayID == CGMainDisplayID() ? " · principal" : ""
            return ScreenTarget(id: "d\(disp.displayID)", kind: .display, title: name,
                                subtitle: "\(Int(disp.frame.width))×\(Int(disp.frame.height)) puntos\(main)",
                                bundleID: nil, pid: nil, displayID: disp.displayID, windowTitle: nil)
        }
        let normal = Self.captureableWindows(c, excluding: me)
        windows = normal.map { w in
            let app = w.owningApplication?.applicationName ?? "?"
            let title = (w.title ?? "").isEmpty ? app : w.title!
            return ScreenTarget(id: "w\(w.windowID)", kind: .window, title: title,
                                subtitle: "\(app) · \(Int(w.frame.width))×\(Int(w.frame.height))",
                                bundleID: w.owningApplication?.bundleIdentifier, pid: w.owningApplication?.processID,
                                displayID: nil, windowTitle: w.title ?? "")
        }
        var seen = Set<pid_t>()
        apps = normal.compactMap { w -> ScreenTarget? in
            guard let a = w.owningApplication, seen.insert(a.processID).inserted else { return nil }
            let count = normal.filter { $0.owningApplication?.processID == a.processID }.count
            return ScreenTarget(id: "a\(a.processID)", kind: .app, title: a.applicationName,
                                subtitle: count == 1 ? String(localized: "1 ventana") : String(localized: "\(count) ventanas"),
                                bundleID: a.bundleIdentifier, pid: a.processID, displayID: nil, windowTitle: nil)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// PhoneVision itself (this window and any other PhoneVision running): never captured.
    private static func isPhoneVision(_ a: SCRunningApplication, me: pid_t) -> Bool {
        a.processID == me || (a.bundleIdentifier == Bundle.main.bundleIdentifier && !a.bundleIdentifier.isEmpty)
    }

    /// Ordinary app windows (no menu bar, Dock, wallpaper or tiny helper windows), not ours.
    private static func captureableWindows(_ c: SCShareableContent, excluding me: pid_t) -> [SCWindow] {
        c.windows.filter { w in
            guard let a = w.owningApplication, !isPhoneVision(a, me: me), w.windowLayer == 0, w.isOnScreen else { return false }
            return w.frame.width >= 80 && w.frame.height >= 60
        }.sorted {
            let a = ($0.owningApplication?.applicationName ?? "", $0.title ?? "")
            let b = ($1.owningApplication?.applicationName ?? "", $1.title ?? "")
            return a.0 == b.0 ? a.1 < b.1 : a.0.localizedCaseInsensitiveCompare(b.0) == .orderedAscending
        }
    }

    private static func displayNames() -> [UInt32: String] {
        var out: [UInt32: String] = [:]
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                out[n.uint32Value] = s.localizedName
            }
        }
        return out
    }

    /// The target the saved settings point to (to mark it in the list).
    func isSelected(_ t: ScreenTarget) -> Bool {
        switch t.kind {
        case .display: return settings.kind == .display && (settings.displayID ?? CGMainDisplayID()) == t.displayID
        case .window: return settings.kind == .window && settings.windowBundleID == t.bundleID && settings.windowTitle == t.windowTitle
        case .app: return settings.kind == .app && settings.appBundleID == t.bundleID
        }
    }

    /// Chooses what to capture (and switches to it live if the capture is running).
    func select(_ t: ScreenTarget) {
        var s = settings
        s.kind = t.kind
        switch t.kind {
        case .display: s.displayID = t.displayID
        case .window: s.windowBundleID = t.bundleID; s.windowTitle = t.windowTitle
        case .app: s.appBundleID = t.bundleID
        }
        settings = s
    }

    /// Re-reads the saved capture settings and setups (a profile was switched). A running
    /// capture follows the new settings.
    func reload() {
        settings = d.data(forKey: "pv.screen").flatMap { try? JSONDecoder().decode(ScreenCaptureSettings.self, from: $0) } ?? ScreenCaptureSettings()
        presets = d.data(forKey: "pv.screen.presets").flatMap { try? JSONDecoder().decode([ScreenPreset].self, from: $0) } ?? []
    }

    // MARK: Named setups

    /// Saves what is set now (capture and camera box) under a name; same name = replaced.
    func savePreset(name: String) {
        guard let client else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        let preset = ScreenPreset(name: n.isEmpty ? String(localized: "Configuración \(presets.count + 1)") : n, screen: settings, pip: client.pip)
        if let i = presets.firstIndex(where: { $0.name == preset.name }) {
            presets[i].screen = preset.screen
            presets[i].pip = preset.pip
        } else {
            presets.append(preset)
        }
    }

    /// Switches to a saved setup: the screen as the main picture with its camera box (the Mac
    /// camera is opened if the box needs it).
    func apply(_ p: ScreenPreset) async {
        guard let client else { return }
        settings = p.screen
        client.pip = p.pip
        guard await ensureRunning(makeMain: true) else { return }
        if client.overlaySource == .mac && client.macCamera == nil {
            DesktopModel.shared.macCameras.openDefault(makeMain: false)
        }
    }

    func deletePreset(_ p: ScreenPreset) { presets.removeAll { $0.id == p.id } }

    /// Short description for the list.
    func summary(_ p: ScreenPreset) -> String {
        var parts: [String] = [p.screen.kind.rawValue]
        switch p.screen.kind {
        case .display: break
        case .window: if let t = p.screen.windowTitle, !t.isEmpty { parts.append(t) }
        case .app: if let b = p.screen.appBundleID { parts.append(b.components(separatedBy: ".").last ?? b) }
        }
        if p.screen.crop != nil { parts.append(String(format: String(localized: "zoom %.1f×"), p.screen.zoom)) }
        if p.pip.enabled {
            let cam = p.pip.source?.label ?? "cámara"
            parts.append(p.pip.cutout ? "\(cam) recortado" : "\(cam) en recuadro")
        }
        if p.screen.audio { parts.append(String(localized: "con audio")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Permission

    func requestPermission() {
        if !CGRequestScreenCaptureAccess() {
            openPrivacySettings()
        }
        Task { await refresh() }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Capture

    /// Starts the saved capture. `makeMain`: show it as the main picture (false when it is
    /// opened for the picture-in-picture window or a scene that applies it itself).
    @discardableResult
    func start(makeMain: Bool = true) async -> Bool {
        guard !starting else { return false }
        if running {
            if makeMain { client?.setMain(.screen) }
            return true
        }
        starting = true
        defer { starting = false }
        error = nil
        await refresh()
        guard permission == .granted, let c = content else {
            if permission != .granted { error = String(localized: "PhoneVision necesita el permiso de grabación de pantalla") }
            return false
        }
        do {
            let (filter, name) = try makeFilter(c)
            let config = makeConfiguration(filter)
            if let pipeline = client?.pipeline {
                capture.onFrame = { pb, us in pipeline.screenFrame(pb, captureUs: us) }
            }
            try await capture.start(filter: filter, configuration: config, fps: settings.fps)
            running = true
            activeName = name
            activeFilter = filter
            activeTarget = settings.targetKey
            client?.screenOpened(ScreenInfo(name: name, width: config.width, height: config.height, fps: settings.fps), makeMain: makeMain)
            startWatching()
            Log.info("Screen capture \(name) \(config.width)x\(config.height)@\(settings.fps)")
            return true
        } catch {
            self.error = (error as? TransportError)?.message ?? ScreenCapture.describe(error)
            return false
        }
    }

    func stop() {
        guard running else { return }
        running = false
        activeName = nil
        activeFilter = nil
        watchTimer?.invalidate()
        watchTimer = nil
        client?.screenClosed()
        let capture = capture
        Task { await capture.stop() }
    }

    /// For scenes and the window: starts the saved capture if needed. False when nothing can
    /// be captured (no permission).
    func ensureRunning(makeMain: Bool) async -> Bool {
        if running {
            if makeMain { client?.setMain(.screen) }
            return true
        }
        return await start(makeMain: makeMain)
    }

    /// A setting changed while capturing: switch without stopping. Only a new target needs
    /// the window list again; region, zoom, fps or cursor just reconfigure (fast, for sliders).
    private func applyLive() async {
        if settings.targetKey == activeTarget, let filter = activeFilter {
            let config = makeConfiguration(filter)
            do {
                try await capture.updateConfiguration(config, fps: settings.fps)
                if let name = activeName {
                    client?.screenOpened(ScreenInfo(name: name, width: config.width, height: config.height, fps: settings.fps), makeMain: false)
                }
                error = nil
            } catch {
                self.error = ScreenCapture.describe(error)
            }
            return
        }
        await refresh()
        guard running, let c = content else { return }
        do {
            let (filter, name) = try makeFilter(c)
            let config = makeConfiguration(filter)
            try await capture.update(filter: filter, configuration: config, fps: settings.fps)
            activeName = name
            activeFilter = filter
            activeTarget = settings.targetKey
            client?.screenOpened(ScreenInfo(name: name, width: config.width, height: config.height, fps: settings.fps), makeMain: false)
            error = nil
        } catch {
            self.error = (error as? TransportError)?.message ?? ScreenCapture.describe(error)
        }
    }

    /// A still image of everything the current choice captures (no region), for choosing one.
    func snapshot() async -> CGImage? {
        var filter = activeFilter
        if filter == nil || settings.targetKey != activeTarget {
            await refresh()
            guard let c = content, let f = try? makeFilter(c).0 else { return nil }
            filter = f
        }
        guard let filter else { return nil }
        let cfg = makeConfiguration(filter, full: true, maxSide: 1600)
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    /// Zoom around the region's centre, keeping the content's proportions (1 = everything).
    func setZoom(_ z: Double) {
        guard z > 1.01 else { settings.crop = nil; return }
        let side = CGFloat(1 / z)
        let center = settings.crop.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 0.5, y: 0.5)
        let x = min(max(center.x - side / 2, 0), 1 - side)
        let y = min(max(center.y - side / 2, 0), 1 - side)
        settings.crop = CGRect(x: x, y: y, width: side, height: side)
    }

    private func lost(_ reason: String) {
        guard running else { return }
        // ScreenCaptureKit only says "stopped": name what most likely went away.
        var text = reason
        if reason == ScreenCapture.stoppedText || reason == ScreenCapture.goneText {
            switch settings.kind {
            case .window: text = String(localized: "Se cerró la ventana «\(activeName ?? "")»")
            case .app: text = String(localized: "Se cerró la aplicación «\(activeName ?? "")»")
            case .display: text = String(localized: "Se desconectó la pantalla «\(activeName ?? "")»")
            }
        }
        running = false
        activeName = nil
        activeFilter = nil
        watchTimer?.invalidate()
        watchTimer = nil
        client?.screenClosed()
        error = text
        client?.notice = String(localized: "Captura de pantalla: \(text)")
        Task { await refresh() }
    }

    /// A captured window or app can disappear without ScreenCaptureKit saying so: check every
    /// few seconds and tell the user instead of leaving a frozen picture.
    private func startWatching() {
        watchTimer?.invalidate()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.checkStillThere() }
        }
    }

    private func checkStillThere() async {
        guard running else { return }
        guard let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
        content = c
        switch settings.kind {
        case .display:
            if !c.displays.contains(where: { $0.displayID == activeDisplayID }) { lost(String(localized: "Se desconectó la pantalla")) }
        case .window:
            if !c.windows.contains(where: { $0.windowID == activeWindowID }) { lost(String(localized: "Se cerró la ventana")) }
        case .app:
            if !c.applications.contains(where: { $0.bundleIdentifier == settings.appBundleID }) { lost(String(localized: "Se cerró la aplicación")) }
        }
    }

    private var activeDisplayID: UInt32 = 0
    private var activeWindowID: CGWindowID = 0

    // MARK: Filter and configuration

    private func makeFilter(_ c: SCShareableContent) throws -> (SCContentFilter, String) {
        let me = getpid()
        let own = c.applications.filter { Self.isPhoneVision($0, me: me) }
        let mainDisplay = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? c.displays.first
        switch settings.kind {
        case .display:
            guard let disp = c.displays.first(where: { $0.displayID == settings.displayID }) ?? mainDisplay else {
                throw TransportError(String(localized: "No hay ninguna pantalla para capturar"))
            }
            activeDisplayID = disp.displayID
            let name = Self.displayNames()[disp.displayID] ?? String(localized: "Pantalla")
            return (SCContentFilter(display: disp, excludingApplications: own, exceptingWindows: []), name)
        case .window:
            let candidates = Self.captureableWindows(c, excluding: me).filter { $0.owningApplication?.bundleIdentifier == settings.windowBundleID }
            guard let w = candidates.first(where: { ($0.title ?? "") == (settings.windowTitle ?? "") })
                    ?? candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
                throw TransportError(String(localized: "No se encuentra la ventana elegida: elige otra"))
            }
            activeWindowID = w.windowID
            let app = w.owningApplication?.applicationName ?? ""
            let title = (w.title ?? "").isEmpty ? app : "\(app) — \(w.title!)"
            return (SCContentFilter(desktopIndependentWindow: w), title)
        case .app:
            guard let app = c.applications.first(where: { $0.bundleIdentifier == settings.appBundleID }) else {
                throw TransportError(String(localized: "La aplicación elegida no está abierta: elige otra"))
            }
            // The display where most of the app is (its largest window), else the main one.
            let appWindows = c.windows.filter { $0.owningApplication?.processID == app.processID && $0.windowLayer == 0 }
            guard !appWindows.isEmpty else {
                throw TransportError(String(localized: "«\(app.applicationName)» no tiene ventanas abiertas: abre una o elige otra aplicación"))
            }
            let biggest = appWindows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
            let disp = biggest.flatMap { w in
                c.displays.max(by: { $0.frame.intersection(w.frame).width * $0.frame.intersection(w.frame).height
                                     < $1.frame.intersection(w.frame).width * $1.frame.intersection(w.frame).height })
            } ?? mainDisplay
            guard let disp else { throw TransportError(String(localized: "No hay ninguna pantalla para capturar")) }
            activeDisplayID = disp.displayID
            return (SCContentFilter(display: disp, including: [app], exceptingWindows: []), app.applicationName)
        }
    }

    private func makeConfiguration(_ filter: SCContentFilter, full: Bool = false, maxSide: CGFloat? = nil) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        let rect = filter.contentRect
        let scale = CGFloat(filter.pointPixelScale)
        var region = CGSize(width: rect.width, height: rect.height)
        if !full, let c = settings.crop {
            // Only this region, at full resolution (a real zoom, not stretched pixels).
            let r = CGRect(x: c.minX * rect.width, y: c.minY * rect.height, width: c.width * rect.width, height: c.height * rect.height)
            cfg.sourceRect = r
            region = r.size
        }
        var w = max(region.width * scale, 16), h = max(region.height * scale, 16)
        if let m = maxSide { let k = min(1, m / max(w, h)); w *= k; h *= k }
        // Up to 2560×1600: sharp text on a 1080p canvas without the cost of 5K.
        let k = min(1, 2560 / w, 1600 / h)
        w = (w * k / 2).rounded() * 2
        h = (h * k / 2).rounded() * 2
        cfg.width = Int(w)
        cfg.height = Int(h)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(settings.fps, 1)))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.showsCursor = settings.showCursor
        cfg.showMouseClicks = settings.showClicks
        cfg.queueDepth = 6
        cfg.scalesToFit = true
        cfg.ignoreShadowsSingleWindow = true
        cfg.capturesAudio = settings.audio
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        cfg.excludesCurrentProcessAudio = true
        return cfg
    }

    private func save() {
        d.set(try? JSONEncoder().encode(settings), forKey: "pv.screen")
    }
}
#endif
