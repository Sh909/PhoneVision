#if os(iOS)
import Foundation
import Network
import AVFoundation
import Combine
import UIKit

struct PairingPrompt: Equatable {
    let desktopName: String
    let pin: String
}

/// What the phone UI shows.
struct PhoneState: Equatable {
    var usbListening = false
    var wifiListening = false
    var wifiError: String?
    var addresses: [String] = []
    var peerName: String?
    var peerTransport: String?
    var stream: StreamStarted?
    var encoderFps: Double = 0
    var bitrateBps: Int64 = 0
    var droppedFrames: Int64 = 0
    var audioOn = false
    var pairing: PairingPrompt?
    var lastError: String?
    var notice: String?
    var trusted: [TrustedDesktop] = []
    var fingerprint = ""
}

/// Listens for desktops (USB through usbmuxd on loopback, Wi-Fi with TLS + pairing) and runs
/// one session at a time.
@MainActor
final class PhoneServer: ObservableObject {
    @Published private(set) var state = PhoneState()
    @Published var wifiEnabled: Bool { didSet { UserDefaults.standard.set(wifiEnabled, forKey: "pv.wifi"); restartWifi() } }
    @Published var thermalProtection: Bool { didSet { UserDefaults.standard.set(thermalProtection, forKey: "pv.thermal") } }
    @Published var testPattern: Bool { didSet { UserDefaults.standard.set(testPattern, forKey: "pv.testPattern"); camera.forceTestPattern = testPattern } }
    @Published var deviceName: String { didSet { UserDefaults.standard.set(deviceName, forKey: "pv.name") } }

    let camera = CameraStreamer()
    private let trustedStore = TrustedDesktops()
    private let throttle = PairingThrottle()
    private let networkQueue = DispatchQueue(label: "pv-listeners")
    private var usbListener: NWListener?
    private var wifiListener: NWListener?
    private var session: PhoneSession?
    private var pendingPairing: FramedConnection?
    private var started = false

    nonisolated static let simulator: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    init() {
        let d = UserDefaults.standard
        wifiEnabled = d.object(forKey: "pv.wifi") as? Bool ?? true
        thermalProtection = d.object(forKey: "pv.thermal") as? Bool ?? true
        testPattern = d.bool(forKey: "pv.testPattern")
        deviceName = d.string(forKey: "pv.name") ?? UIDevice.current.name
        camera.forceTestPattern = testPattern || Self.simulator
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        BatteryMonitor.shared.refresh()
        PhoneIdentity.shared.load(commonName: "PhoneVision \(deviceName)")
        state.fingerprint = PhoneIdentity.shared.fingerprint
        state.trusted = trustedStore.list()
        state.addresses = LocalAddresses.ipv4()
        startUsb()
        restartWifi()
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                BatteryMonitor.shared.refresh()
                self?.state.addresses = LocalAddresses.ipv4()
            }
        }
    }

    /// USB: plain TCP on loopback. The Mac reaches it through usbmuxd (the same tunnel Xcode uses).
    private func startUsb() {
        do {
            let params = Transports.plain()
            params.requiredInterfaceType = .loopback
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: WireProtocol.usbPort)!)
            l.newConnectionHandler = { [weak self] c in Task { @MainActor [weak self] in self?.accept(c, wifi: false) } }
            l.stateUpdateHandler = { [weak self] s in
                Task { @MainActor [weak self] in
                    switch s {
                    case .ready: self?.state.usbListening = true
                    case .failed(let e):
                        self?.state.usbListening = false
                        self?.state.lastError = "USB: \(e.localizedDescription)"
                        self?.usbListener?.cancel()
                        self?.usbListener = nil
                        // Retry (the port can be briefly busy after a restart).
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.startUsb() }
                    case .cancelled: self?.state.usbListening = false
                    default: break
                    }
                }
            }
            l.start(queue: networkQueue)
            usbListener = l
        } catch {
            state.lastError = "USB: \(error.localizedDescription)"
        }
    }

    private func restartWifi() {
        wifiListener?.cancel()
        wifiListener = nil
        state.wifiListening = false
        guard started, wifiEnabled else { return }
        guard let identity = PhoneIdentity.shared.identity else {
            state.wifiError = String(localized: "Sin identidad TLS: \(PhoneIdentity.shared.error ?? "?")")
            return
        }
        do {
            let params = Transports.tlsServer(identity: identity)
            params.allowLocalEndpointReuse = true
            params.includePeerToPeer = false
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: WireProtocol.wifiPort)!)
            let txt = NWTXTRecord([
                "id": Fingerprint.short(PhoneIdentity.shared.fingerprint),
                "v": String(WireProtocol.version),
                "name": deviceName,
            ])
            l.service = NWListener.Service(name: "PhoneVision \(deviceName)", type: WireProtocol.serviceType, domain: nil, txtRecord: txt.data)
            l.newConnectionHandler = { [weak self] c in Task { @MainActor [weak self] in self?.accept(c, wifi: true) } }
            l.stateUpdateHandler = { [weak self] s in
                Task { @MainActor [weak self] in
                    switch s {
                    case .ready:
                        self?.state.wifiListening = true
                        self?.state.wifiError = nil
                    case .failed(let e):
                        self?.state.wifiListening = false
                        self?.state.wifiError = e.localizedDescription
                    case .waiting(let e):
                        self?.state.wifiError = e.localizedDescription
                    case .cancelled:
                        self?.state.wifiListening = false
                    default: break
                    }
                }
            }
            l.start(queue: networkQueue)
            wifiListener = l
        } catch {
            state.wifiError = error.localizedDescription
        }
    }

    // MARK: - Connections

    private func accept(_ nw: NWConnection, wifi: Bool) {
        let conn = FramedConnection(connection: nw, label: wifi ? "pv-wifi" : "pv-usb")
        let busyWith = session?.peerName
        let name = deviceName
        let fingerprint = PhoneIdentity.shared.fingerprint
        let trusted = trustedStore
        Task {
            do {
                try await conn.open()
                let (hello, decision) = try await Handshake.asServer(conn, deviceName: name, deviceId: fingerprint) { h in
                    if let busyWith { return .reject(.busy, String(localized: "El iPhone ya está conectado a \(busyWith)")) }
                    if !wifi { return .accept }
                    if trusted.isTrusted(desktopId: h.deviceId, token: h.authToken) { return .accept }
                    if h.deviceId.isEmpty { return .reject(.badRequest, String(localized: "Falta el identificador del equipo")) }
                    return .requirePairing
                }
                if case .requirePairing = decision {
                    guard await pair(conn, desktopId: hello.deviceId) else { return }
                }
                await MainActor.run { self.startSession(conn, hello: hello, wifi: wifi) }
            } catch {
                Log.info("Handshake failed: \(error.localizedDescription)")
                conn.close()
            }
        }
    }

    private func startSession(_ conn: FramedConnection, hello: Hello, wifi: Bool) {
        if session != nil {
            conn.sendControl(.helloAck(HelloAck(accepted: false, errorCode: .busy, errorMessage: String(localized: "El iPhone ya está ocupado"))))
            conn.close()
            return
        }
        let s = PhoneSession(connection: conn, peerName: hello.deviceName.isEmpty ? "Mac" : hello.deviceName,
                             transport: wifi ? "Wi-Fi" : "USB", camera: camera)
        let thermalFlag = ThermalFlag(thermalProtection)
        thermalCancellable = $thermalProtection.sink { thermalFlag.set($0) }
        s.thermalAuto = { thermalFlag.get() }
        s.onEnded = { [weak self] ended in
            Task { @MainActor [weak self] in
                guard let self, self.session === ended else { return }
                self.session = nil
                self.state.peerName = nil
                self.state.peerTransport = nil
                self.state.stream = nil
                self.state.audioOn = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
        s.onStream = { [weak self] st in Task { @MainActor [weak self] in self?.state.stream = st } }
        s.onStats = { [weak self] fps, bps, dropped in
            Task { @MainActor [weak self] in
                self?.state.encoderFps = fps
                self?.state.bitrateBps = bps
                self?.state.droppedFrames = dropped
            }
        }
        s.onNotice = { [weak self] text in Task { @MainActor [weak self] in self?.state.notice = text } }
        s.onAudio = { [weak self] on in Task { @MainActor [weak self] in self?.state.audioOn = on } }
        session = s
        state.peerName = s.peerName
        state.peerTransport = s.transport
        state.lastError = nil
        UIApplication.shared.isIdleTimerDisabled = true
        s.start()
        Log.info("Desktop \(s.peerName) connected over \(s.transport)")
    }

    private var thermalCancellable: AnyCancellable?

    /// PIN pairing on a fresh Wi-Fi connection. Returns true when the desktop is now trusted.
    private func pair(_ conn: FramedConnection, desktopId: String) async -> Bool {
        do {
            let first = try await withTimeout(150, String(localized: "Tiempo de emparejamiento agotado")) { try await conn.readControl() }
            guard case .pairStart(let start) = first else { conn.close(); return false }
            if !throttle.allowed() {
                try? await conn.send(.pairResult(PairResult(success: false, message: String(localized: "Demasiados intentos fallidos. Espera unos minutos."))))
                conn.close()
                return false
            }
            let busy = await MainActor.run { pendingPairing != nil }
            if busy {
                try? await conn.send(.pairResult(PairResult(success: false, message: String(localized: "Hay otro emparejamiento en curso"))))
                conn.close()
                return false
            }
            let name = start.desktopName.isEmpty ? "Mac" : start.desktopName
            let pin = PairingSecrets.newPin()
            await MainActor.run {
                pendingPairing = conn
                state.pairing = PairingPrompt(desktopName: name, pin: pin)
            }
            defer { Task { @MainActor in self.pendingPairing = nil; self.state.pairing = nil } }
            let fp = PhoneIdentity.shared.fingerprint
            let token = try await withTimeout(150, String(localized: "Tiempo de emparejamiento agotado")) {
                try await PairingFlow.phone(io: conn, pin: pin, ownFingerprint: fp) { PairingSecrets.newToken() }
            }
            trustedStore.add(desktopId: desktopId, name: name, token: token)
            throttle.reset()
            await MainActor.run {
                state.trusted = trustedStore.list()
                state.lastError = nil
            }
            return true
        } catch let e as PairingError {
            throttle.recordFailure()
            await MainActor.run { state.lastError = "Emparejamiento: \(e.message)" }
            conn.close()
            return false
        } catch {
            conn.close()
            return false
        }
    }

    func rejectPairing() {
        guard let c = pendingPairing else { return }
        c.sendControl(.pairResult(PairResult(success: false, message: String(localized: "El usuario rechazó la conexión en el iPhone"))))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { c.close() }
        state.pairing = nil
    }

    func forget(_ desktop: TrustedDesktop) {
        trustedStore.forget(desktop.id)
        state.trusted = trustedStore.list()
    }

    func disconnect() {
        session?.close()
    }

    /// New TLS identity: every computer must pair again.
    func resetIdentity() {
        PhoneIdentity.shared.reset()
        trustedStore.forgetAll()
        PhoneIdentity.shared.load(commonName: "PhoneVision \(deviceName)")
        state.fingerprint = PhoneIdentity.shared.fingerprint
        state.trusted = []
        restartWifi()
    }

    func republishName() { restartWifi() }

    func clearError() { state.lastError = nil }
}

/// Thread-safe Bool read by the session queue.
final class ThermalFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ v: Bool) { value = v }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
}
#endif
