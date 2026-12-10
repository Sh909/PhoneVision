#if os(macOS)
import Foundation
import AppKit
import Carbon.HIToolbox
import Combine

/// What a global shortcut does.
enum HotkeyAction: String, Codable, CaseIterable, Identifiable, Hashable {
    case scene1, scene2, scene3, scene4, scene5, scene6, scene7, scene8, scene9
    case record, live, mute, webcam, transition, replay
    var id: String { rawValue }

    var sceneIndex: Int? {
        switch self {
        case .scene1: return 0
        case .scene2: return 1
        case .scene3: return 2
        case .scene4: return 3
        case .scene5: return 4
        case .scene6: return 5
        case .scene7: return 6
        case .scene8: return 7
        case .scene9: return 8
        default: return nil
        }
    }

    /// Default: ⌃⌥⌘ + a key (rarely used by other apps).
    var defaultCombo: KeyCombo {
        let mods = KeyCombo.control | KeyCombo.option | KeyCombo.command
        switch self {
        case .record: return KeyCombo(keyCode: UInt32(kVK_ANSI_R), modifiers: mods)
        case .live: return KeyCombo(keyCode: UInt32(kVK_ANSI_L), modifiers: mods)
        case .mute: return KeyCombo(keyCode: UInt32(kVK_ANSI_M), modifiers: mods)
        case .webcam: return KeyCombo(keyCode: UInt32(kVK_ANSI_W), modifiers: mods)
        case .transition: return KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: mods)
        case .replay: return KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: mods)
        default:
            let keys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
            return KeyCombo(keyCode: UInt32(keys[sceneIndex ?? 0]), modifiers: mods)
        }
    }
}

/// A key and its modifiers, in Carbon terms (what RegisterEventHotKey takes).
struct KeyCombo: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let command = UInt32(cmdKey), option = UInt32(optionKey), control = UInt32(controlKey), shift = UInt32(shiftKey)

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// From a key event; nil without ⌘, ⌃ or ⌥ (a bare key would steal typing everywhere).
    init?(event: NSEvent) {
        var m: UInt32 = 0
        let f = event.modifierFlags
        if f.contains(.command) { m |= Self.command }
        if f.contains(.option) { m |= Self.option }
        if f.contains(.control) { m |= Self.control }
        if f.contains(.shift) { m |= Self.shift }
        guard m & (Self.command | Self.option | Self.control) != 0 else { return nil }
        keyCode = UInt32(event.keyCode)
        modifiers = m
    }

    /// "⌃⌥⌘R"
    var display: String {
        var s = ""
        if modifiers & Self.control != 0 { s += "⌃" }
        if modifiers & Self.option != 0 { s += "⌥" }
        if modifiers & Self.shift != 0 { s += "⇧" }
        if modifiers & Self.command != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        let special: [Int: String] = [
            kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: String(localized: "Espacio"), kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let s = special[Int(code)] { return s }
        // The character this key types on the current keyboard layout.
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "#\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var len = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            UCKeyTranslate(raw.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
        }
        guard status == noErr, len > 0 else { return "#\(code)" }
        return String(utf16CodeUnits: chars, count: len).uppercased()
    }
}

/// Global keyboard shortcuts: they work while PhoneVision is in the background (Carbon hot
/// keys: no accessibility permission needed). Saved; a small notice confirms each one.
@MainActor
final class Hotkeys: ObservableObject {
    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "pv.hotkeys.enabled"); register() } }
    @Published private(set) var combos: [HotkeyAction: KeyCombo]
    /// Shortcuts another app already owns (macOS refused them).
    @Published private(set) var conflicts: Set<HotkeyAction> = []

    weak var model: DesktopModel?
    private var refs: [HotkeyAction: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private let hud = HotkeyHUD()
    private static let signature: OSType = 0x5056_686B   // 'PVhk'

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "pv.hotkeys.enabled") as? Bool ?? true
        let saved = d.data(forKey: "pv.hotkeys").flatMap { try? JSONDecoder().decode([String: KeyCombo].self, from: $0) } ?? [:]
        var c: [HotkeyAction: KeyCombo] = [:]
        for a in HotkeyAction.allCases { c[a] = saved[a.rawValue] ?? a.defaultCombo }
        combos = c
    }

    func attach(_ model: DesktopModel) {
        self.model = model
        installHandler()
        register()
    }

    // MARK: Editing

    func set(_ a: HotkeyAction, _ combo: KeyCombo) {
        // The same keys cannot do two things: the other action loses them (back to default if free).
        for (other, c) in combos where other != a && c == combo {
            combos[other] = other.defaultCombo != combo ? other.defaultCombo : nil
        }
        combos[a] = combo
        save()
        register()
    }

    func clear(_ a: HotkeyAction) {
        combos[a] = nil
        save()
        register()
    }

    func resetAll() {
        for a in HotkeyAction.allCases { combos[a] = a.defaultCombo }
        save()
        register()
    }

    private func save() {
        let dict = Dictionary(uniqueKeysWithValues: combos.map { ($0.key.rawValue, $0.value) })
        UserDefaults.standard.set(try? JSONEncoder().encode(dict), forKey: "pv.hotkeys")
    }

    // MARK: Carbon

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let index = Int(id.id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard index < HotkeyAction.allCases.count else { return }
                    DesktopModel.shared.hotkeys.perform(HotkeyAction.allCases[index])
                }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// While a new combination is being typed in the panel, the shortcuts are off (else
    /// typing an existing one would run its action instead of being recorded).
    var paused = false { didSet { if paused != oldValue { register() } } }

    /// (Re)registers every shortcut; the ones macOS refuses are listed as conflicts.
    private func register() {
        for (_, r) in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        var refused: Set<HotkeyAction> = []
        guard enabled, !paused else { if !paused { conflicts = [] }; return }
        for (i, a) in HotkeyAction.allCases.enumerated() {
            guard let c = combos[a] else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(c.keyCode, c.modifiers, EventHotKeyID(signature: Self.signature, id: UInt32(i)),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs[a] = ref } else { refused.insert(a) }
        }
        conflicts = refused
    }

    // MARK: Actions

    /// Shown name of an action (scenes use their own names).
    func title(_ a: HotkeyAction) -> String {
        if let i = a.sceneIndex {
            let scenes = model?.scenes.scenes ?? []
            return i < scenes.count ? String(localized: "Escena \(i + 1): \(scenes[i].name.loc)") : String(localized: "Escena \(i + 1) (no existe)")
        }
        switch a {
        case .record: return String(localized: "Grabar")
        case .live: return String(localized: "Emitir en directo")
        case .mute: return String(localized: "Silenciar micrófono")
        case .webcam: return String(localized: "Webcam virtual")
        case .transition: return String(localized: "Transición (modo estudio)")
        case .replay: return String(localized: "Guardar repetición")
        default: return a.rawValue
        }
    }

    func perform(_ a: HotkeyAction) {
        guard let m = model else { return }
        let c = m.client
        var notice: String
        var symbol: String
        if let i = a.sceneIndex {
            guard i < m.scenes.scenes.count else { return }
            let s = m.scenes.scenes[i]
            m.scenes.activate(s)
            notice = String(localized: "Escena: \(s.name.loc)")
            symbol = "rectangle.on.rectangle"
        } else {
            switch a {
            case .record:
                if c.capture.pcRecording != nil {
                    c.stopPcRecording()
                    notice = String(localized: "Grabación detenida"); symbol = "stop.circle"
                } else {
                    c.startPcRecording(.mp4)
                    guard c.capture.pcRecording != nil else { hud.show(String(localized: "No hay imagen que grabar"), symbol: "exclamationmark.triangle"); return }
                    notice = String(localized: "● Grabando"); symbol = "record.circle"
                }
            case .live:
                if m.live.isLive {
                    m.live.stop()
                    notice = String(localized: "Emisión terminada"); symbol = "antenna.radiowaves.left.and.right.slash"
                } else if m.live.hasKey {
                    m.live.start()
                    notice = String(localized: "Conectando la emisión…"); symbol = "antenna.radiowaves.left.and.right"
                } else {
                    notice = String(localized: "Falta la clave de emisión (Salidas › Directo)"); symbol = "exclamationmark.triangle"
                }
            case .mute:
                m.audioSources.micMuted.toggle()
                notice = m.audioSources.micMuted ? String(localized: "Micrófono silenciado") : String(localized: "Micrófono activo")
                symbol = m.audioSources.micMuted ? "mic.slash.fill" : "mic.fill"
            case .webcam:
                guard m.vcam.install == .installed else { hud.show(String(localized: "La webcam virtual no está instalada"), symbol: "exclamationmark.triangle"); return }
                m.vcam.enabled.toggle()
                notice = m.vcam.enabled ? String(localized: "Webcam virtual encendida") : String(localized: "Webcam virtual apagada")
                symbol = m.vcam.enabled ? "web.camera.fill" : "web.camera"
            case .replay:
                guard m.replay.enabled else { hud.show(String(localized: "Activa la repetición instantánea (Salidas)"), symbol: "gobackward"); return }
                hud.show(String(localized: "Guardando repetición…"), symbol: "gobackward")
                Task { @MainActor in
                    let text = await m.replay.save()
                    self.hud.show(text, symbol: m.replay.error == nil ? "checkmark.circle.fill" : "exclamationmark.triangle")
                }
                return
            case .transition:
                guard m.studio.enabled else { hud.show(String(localized: "Activa el modo estudio"), symbol: "rectangle.split.2x1"); return }
                guard let s = m.studio.previewScene else { return }
                m.studio.transition()
                notice = String(localized: "Al aire: \(s.name.loc)"); symbol = "arrow.right.circle.fill"
            default:
                return
            }
        }
        Log.info("Hotkey \(a.rawValue): \(notice)")
        hud.show(notice, symbol: symbol)
    }
}

/// A small notice over every app (top centre) for a second: the shortcut did something.
@MainActor
final class HotkeyHUD {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(_ text: String, symbol: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 17, weight: .semibold)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 18)
        let size = stack.fittingSize
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            return p
        }()
        panel = p
        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.addSubview(stack)
        stack.frame = NSRect(origin: .zero, size: size)
        p.contentView = bg
        let screen = NSScreen.main?.visibleFrame ?? .zero
        p.setFrame(NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 24, width: size.width, height: size.height), display: true)
        p.alphaValue = 1
        p.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak p] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p?.animator().alphaValue = 0 }, completionHandler: { p?.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}
#endif
