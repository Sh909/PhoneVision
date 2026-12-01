#if os(macOS)
import Foundation
import AppKit
import Combine
import Network

/// App-wide state of the Mac app: discovery (iPhones by cable and over Bonjour) and automatic
/// connection (prefers the cable; switches cable ↔ Wi-Fi for the same iPhone).
@MainActor
final class DesktopModel: ObservableObject {
    static let shared = DesktopModel()

    let settings = DesktopSettings()
    let trust = TrustStore()
    let client: PhoneClient
    let wifi = WifiDiscovery()
    let vcam = VirtualCameraController()
    let assists = PreviewAssists()
    let background = BackgroundEffects()
    let macCameras = MacCameras()
    let screenSource = ScreenSource()
    let images = ImageSources()
    let live = LiveController()
    let virtualMic = VirtualMicrophone()
    let hotkeys = Hotkeys()
    let profiles = Profiles()
    let studio = StudioMode()
    let replay = ReplayController()
    let scenes = Scenes()
    let audioSources = AudioSources()

    @Published private(set) var iphones: [UsbIPhone] = []
    @Published private(set) var trusted: [TrustedPhone] = []
    @Published var autoConnect: Bool { didSet { settings.autoConnect = autoConnect; autoPaused = false } }
    @Published var manualHost: String
    /// Set when the user disconnects, so auto-connect does not immediately reconnect.
    private var autoPaused = false
    /// USB devices that never answered (PhoneVision not open there): skipped by auto-connect
    /// until they are unplugged, so a paired phone on Wi-Fi can be used instead.
    private var silentUsb: Set<String> = []
    private var usbMisses: [String: Int] = [:]
    private var pollTimer: Timer?
    private var bag: Set<AnyCancellable> = []

    private init() {
        client = PhoneClient(trust: trust, settings: settings)
        autoConnect = settings.autoConnect
        manualHost = settings.lastManualHost
        trusted = trust.phones
        // Views observe the client, the assists and the telemetry directly: forwarding their
        // (frequent) changes here would redraw the whole window several times a second.
        vcam.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        client.pipeline.vcam = vcam.feeder
        client.pipeline.analyzer = assists.analyzer
        client.pipeline.background = background.processor
        macCameras.client = client
        screenSource.client = client
        images.attach(client: client, scenes: scenes)
        live.client = client
        scenes.attach(client: client, macCameras: macCameras, screen: screenSource)
        audioSources.attach(client: client, screen: screenSource)
        virtualMic.attach(audioSources)
        profiles.attach(self)
        studio.attach(self)
        replay.attach(client)
        studio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        // Profile changes are rare: the window title shows the current one.
        profiles.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        client.$mainSource.sink { [weak self] k in self?.background.macSourceActive = k == .mac }.store(in: &bag)
        background.onAuxRequest = { [weak self] r in self?.client.auxRequest = r }
        client.auxRequest = background.auxRequest
        wifi.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
    }

    /// A profile was switched: every part of the studio re-reads its settings.
    func reloadStudio() {
        scenes.reload()
        client.reloadStudio()
        screenSource.reload()
        images.reload()
        audioSources.reload()
        background.reload()
        assists.reload()
        live.reload()
    }

    func start() {
        guard pollTimer == nil else { return }
        wifi.start()
        vcam.start()
        hotkeys.attach(self)
        let env = ProcessInfo.processInfo.environment
        if let host = env["PHONEVISION_CONNECT"] { manualHost = host; connectManual() }
        if let hp = env["PHONEVISION_CONNECT_TCP"], let colon = hp.lastIndex(of: ":"), let port = UInt16(hp[hp.index(after: colon)...]) {
            connect(.tcp(host: String(hp[..<colon]), port: port), label: hp)
        }
        // Diagnostics: start the saved screen capture at launch.
        if env["PHONEVISION_SCREEN"] == "1" { Task { await screenSource.start(makeMain: true) } }
        // Diagnostics: start the live stream (server and key from the environment).
        if live.diagnosticsRequested {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.live.start() }
        }
        // Diagnostics: add images at launch (paths separated by ":").
        if let paths = env["PHONEVISION_ADD_IMAGE"] { images.add(paths.split(separator: ":").map { URL(fileURLWithPath: String($0)) }) }
        poll()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.poll() }
        }
    }

    private func poll() {
        Task {
            let ii = await UsbMux.list()
            if ii != iphones { iphones = ii }
            trusted = trust.phones
            autoConnectIfNeeded()
        }
    }

    // MARK: Labels

    func label(_ d: UsbIPhone) -> String { settings.usbNames[d.udid] ?? "iPhone" }

    func isTrusted(_ p: WifiPhone) -> Bool { trust.findShort(p.shortId) != nil }

    func isCurrent(_ t: ConnectTarget) -> Bool { client.target == t && client.isActive }

    // MARK: Actions

    func connect(_ t: ConnectTarget, label: String) {
        autoPaused = false
        client.connect(t, label: label)
    }

    func connectManual() {
        var host = manualHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        settings.lastManualHost = host
        var port = WireProtocol.wifiPort
        if let colon = host.lastIndex(of: ":"), let p = UInt16(host[host.index(after: colon)...]) {
            port = p
            host = String(host[..<colon])
        }
        connect(.wifi(endpoint: .hostPort(host: .init(host), port: .init(rawValue: port)!), label: host, shortId: ""), label: host)
    }

    func disconnect() {
        autoPaused = true
        client.disconnect()
    }

    func forget(_ p: TrustedPhone) {
        trust.forget(p.fingerprint)
        trusted = trust.phones
    }

    // MARK: Auto-connect

    private func autoConnectIfNeeded() {
        // Diagnostics: a second instance for tests leaves the iPhone alone.
        guard autoConnect, ProcessInfo.processInfo.environment["PHONEVISION_NO_AUTOCONNECT"] != "1" else { return }
        let allUsb: [(ConnectTarget, String)] = iphones.map { (.iphoneUsb($0), label($0)) }
        silentUsb.formIntersection(allUsb.map(\.0.key))
        let usbTargets = allUsb.filter { !silentUsb.contains($0.0.key) }

        if client.isActive, let current = client.target {
            // On Wi-Fi and the same phone appears on USB → switch to the cable.
            if current.transport == .wifi, let id = client.phoneId,
               let usb = usbTargets.first(where: { settings.usbIdentities[$0.0.usbSerial ?? ""]?.caseInsensitiveCompare(id) == .orderedSame }) {
                Log.info("Same phone on USB: switching from Wi-Fi")
                client.connect(usb.0, label: usb.1)
                return
            }
            // On USB but the device never answered (app not open there): try a paired phone on Wi-Fi.
            if current.transport == .usb, client.phase == .reconnecting, client.phoneId == nil {
                usbMisses[current.key, default: 0] += 1
                if usbMisses[current.key]! >= 3, let w = wifi.phones.first(where: isTrusted) {
                    usbMisses[current.key] = 0
                    silentUsb.insert(current.key)
                    Log.info("USB device does not answer: using \(w.name) over Wi-Fi")
                    client.connect(.wifi(endpoint: w.endpoint, label: w.name, shortId: w.shortId), label: w.name)
                    return
                }
            } else {
                usbMisses[current.key] = 0
            }
            // On USB, cable gone, and the phone is visible and trusted on Wi-Fi → switch.
            if current.transport == .usb, client.phase == .reconnecting, let id = client.phoneId,
               !usbTargets.contains(where: { $0.0 == current }),
               let w = wifi.phones.first(where: { !$0.shortId.isEmpty && id.uppercased().hasPrefix($0.shortId.uppercased()) && isTrusted($0) }) {
                Log.info("Cable unplugged: continuing over Wi-Fi")
                client.connect(.wifi(endpoint: w.endpoint, label: w.name, shortId: w.shortId), label: w.name)
            }
            return
        }
        // A hard failure (rejected, wrong PIN, version) leaves an error: wait for the user.
        guard !autoPaused, client.phase == .disconnected, client.error == nil else { return }
        if usbTargets.count == 1 {
            client.connect(usbTargets[0].0, label: usbTargets[0].1)
        } else if usbTargets.isEmpty, let w = wifi.phones.first(where: isTrusted) {
            client.connect(.wifi(endpoint: w.endpoint, label: w.name, shortId: w.shortId), label: w.name)
        }
    }
}
#endif
