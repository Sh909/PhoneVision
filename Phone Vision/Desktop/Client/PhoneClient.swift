#if os(macOS)
import Foundation
import Network
import Combine
import AppKit
import CoreVideo

enum Phase: String { case disconnected, connecting, pairing, connected, streaming, reconnecting }
enum LinkTransport: String { case usb = "USB", wifi = "Wi-Fi" }

/// Where to connect: the iPhone by cable (usbmuxd) or over Wi-Fi (TLS + PIN pairing).
enum ConnectTarget: Hashable {
    case iphoneUsb(UsbIPhone)
    case wifi(endpoint: NWEndpoint, label: String, shortId: String)
    /// Plain TCP (the Simulator's loopback port when testing).
    case tcp(host: String, port: UInt16)

    var transport: LinkTransport {
        if case .wifi = self { return .wifi }
        return .usb
    }

    /// Stable key (USB serial / service name / host).
    var key: String {
        switch self {
        case .iphoneUsb(let d): return "usb:" + d.udid
        case .wifi(let e, _, _): return "wifi:\(e)"
        case .tcp(let h, let p): return "tcp:\(h):\(p)"
        }
    }

    var usbSerial: String? {
        switch self {
        case .iphoneUsb(let d): return d.udid
        case .wifi, .tcp: return nil
        }
    }
}

struct CameraUIState: Equatable {
    var capabilities: CameraCapabilities?
    var live: CameraState?
    var controls = CameraControls()
}

struct PcRecording: Equatable {
    let url: URL
    let startedAt: Date
    var bytes: Int64 = 0
}

struct CaptureUIState: Equatable {
    var photos: [PhotoResult] = []
    var phoneRecording: RecordingStatus?
    var pcRecording: PcRecording?
    var transfers: [FileReceiver.Transfer] = []
    var lastSaved: URL?
    var message: String?
}

struct AudioUIState: Equatable {
    var active = false
    var sampleRate = 48_000
    var channels = 1
    var config = Data()
    var listening = true
    var device: AudioOutputDevice?
    var volume: Float = 1
    var error: String?
}

struct MacCameraInfo: Equatable {
    let id: String
    let name: String
    let width: Int
    let height: Int
    let fps: Int
}

/// The screen capture that is running (it can be the main picture or the window).
struct ScreenInfo: Equatable {
    let name: String
    let width: Int
    let height: Int
    let fps: Int
}

enum VideoSource: Equatable {
    case phone
    case mac(id: String, name: String, width: Int, height: Int, fps: Int)
    case screen(name: String, width: Int, height: Int, fps: Int)
}

/// Mac side of a session with one iPhone. State lives on the
/// main actor; media runs in `MediaPipeline`.
@MainActor
final class PhoneClient: ObservableObject {
    @Published private(set) var phase: Phase = .disconnected
    @Published private(set) var target: ConnectTarget?
    @Published private(set) var targetLabel: String?
    @Published private(set) var phoneName: String?
    @Published private(set) var phoneId: String?
    @Published private(set) var transport: LinkTransport?
    @Published private(set) var stream: StreamStarted? { didSet { if (stream == nil) != (oldValue == nil) { updateOverlay() } } }
    /// The Mac camera that is open (it can be the main picture or the picture-in-picture window).
    @Published private(set) var macCamera: MacCameraInfo?
    /// The screen capture that is running.
    @Published private(set) var screen: ScreenInfo? { didSet { updateOverlay(); updateLocalStatsTimer() } }
    /// The source that is the main picture.
    @Published private(set) var mainSource: SourceKind = .phone
    /// The Mac camera is the main picture.
    var mainIsMac: Bool { mainSource == .mac }
    /// Picture in picture: another source in a window over the main one.
    @Published var pip = PipSettings() {
        didSet {
            guard pip != oldValue else { return }
            settings.pip = pip
            pipeline.pip = pip
            updateOverlay()
            if pip.enabled != oldValue.enabled { stopPassthroughRecording(String(localized: "cambió la composición")) }
        }
    }

    /// The source in the window: the one chosen, else the other camera (the iPhone when the
    /// screen is the main picture and it is streaming, else the Mac camera).
    var overlaySource: SourceKind? { overlay(main: mainSource, pip: pip) }

    /// The window's source for a layout (scenes compare layouts with it).
    func overlay(main: SourceKind, pip p: PipSettings) -> SourceKind? {
        guard p.enabled else { return nil }
        if let s = p.source, s != main { return s }
        switch main {
        case .phone: return .mac
        case .mac: return .phone
        case .screen: return stream != nil || macCamera == nil ? .phone : .mac
        }
    }

    private func updateOverlay() { pipeline.overlaySource = overlaySource }

    /// The source has a picture right now.
    func isAvailable(_ k: SourceKind) -> Bool {
        switch k {
        case .phone: return stream != nil
        case .mac: return macCamera != nil
        case .screen: return screen != nil
        }
    }

    /// Audio for Mac recordings (set by `AudioSources`).
    var audioSource: AudioSourceKind = .phone
    /// The Mac's mixed audio (its microphone and/or the screen audio) is being produced.
    var macMicRunning = false

    /// Fixed output canvas (recording and virtual webcam keep this size across scenes).
    @Published var canvas = CanvasSettings() {
        didSet {
            guard canvas != oldValue else { return }
            settings.canvas = canvas
            pipeline.canvas = canvas
            stopPassthroughRecording(String(localized: "cambió el lienzo"))
        }
    }

    /// Images are drawn over the output (a recording copying the iPhone stream cannot have them).
    var imagesActive = false {
        didSet { if imagesActive != oldValue { stopPassthroughRecording(String(localized: "cambió la composición")) } }
    }

    /// Size of the picture that goes out (preview, webcam, recording), when it is fixed.
    var canvasSize: CGSize? { canvas.size.size }

    /// What is on screen as the main picture.
    var videoSource: VideoSource {
        switch mainSource {
        case .mac:
            if let m = macCamera { return .mac(id: m.id, name: m.name, width: m.width, height: m.height, fps: m.fps) }
        case .screen:
            if let s = screen { return .screen(name: s.name, width: s.width, height: s.height, fps: s.fps) }
        case .phone:
            break
        }
        return .phone
    }

    /// Both sources are there, so the window has something to show.
    var pipAvailable: Bool { overlaySource.map(isAvailable) == true && isAvailable(mainSource) }

    func macCameraOpened(_ info: MacCameraInfo, makeMain: Bool = true) {
        macCamera = info
        updateOverlay()
        updateLocalStatsTimer()
        if makeMain { setMain(.mac) }
    }

    func macCameraClosed() {
        macCamera = nil
        if mainSource == .mac { setMain(screen != nil ? .screen : .phone) }
        updateOverlay()
        updateLocalStatsTimer()
    }

    /// `makeMain`: show it as the main picture (false when it was opened for the window).
    func screenOpened(_ info: ScreenInfo, makeMain: Bool) {
        screen = info
        if makeMain { setMain(.screen) }
    }

    func screenClosed() {
        screen = nil
        if mainSource == .screen { setMain(macCamera != nil ? .mac : .phone) }
    }

    /// Stats every second while a Mac source runs without the iPhone (tick() does it otherwise).
    private func updateLocalStatsTimer() {
        let needed = macCamera != nil || screen != nil
        if needed && localStatsTimer == nil {
            localStatsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, tickTimer?.isValid != true else { return } // while tick() runs, it does it
                    refreshStats()
                }
            }
        } else if !needed {
            localStatsTimer?.invalidate()
            localStatsTimer = nil
        }
    }

    /// A recording that copies the iPhone's stream cannot follow a scene change; a re-encoded
    /// one (what is on screen) goes on, unless the picture changes size (checked per frame).
    private func stopPassthroughRecording(_ reason: String) {
        if let r = pipeline.recorder, !r.reencode { stopPcRecording(reason: reason) }
    }

    /// Chooses the main picture. A recording copying the iPhone's stream is closed.
    func setMain(_ k: SourceKind) {
        guard k != mainSource else { return }
        if k == .mac && macCamera == nil { return }
        if k == .screen && screen == nil { return }
        stopPassthroughRecording(String(localized: "cambió la fuente de video"))
        mainSource = k
        pipeline.mainSource = k
        updateOverlay()
    }

    func setMain(mac: Bool) { setMain(mac ? .mac : .phone) }

    /// Stream description of what is on screen (for guides, overlays, tap mapping).
    var displayStream: StreamStarted? {
        switch videoSource {
        case .phone:
            return stream
        case .mac(_, _, let w, let h, let fps):
            return StreamStarted(codec: .h264, width: w, height: h, fps: fps, bitrateBps: 0,
                                 sensorOrientation: 0, cameraId: "", lensFacing: "external")
        case .screen(_, let w, let h, let fps):
            return StreamStarted(codec: .h264, width: w, height: h, fps: fps, bitrateBps: 0,
                                 sensorOrientation: 0, cameraId: "", lensFacing: "screen")
        }
    }
    @Published private(set) var error: String?
    @Published var notice: String?
    /// High-frequency values (stats every second, tilt ~10 Hz) live in their own object so only
    /// the views that draw them refresh, not the whole window.
    let telemetry = LiveTelemetry()
    var stats: ClientStats { telemetry.stats }
    @Published private(set) var camera = CameraUIState()
    @Published var capture = CaptureUIState()
    @Published private(set) var audio = AudioUIState()
    /// Name of the phone asking for its PIN (pairing sheet), nil when not pairing.
    @Published private(set) var pinPrompt: String?
    /// Extra clockwise rotation chosen by the user ("Girar 90°").
    var motion: MotionState? { telemetry.motion }
    @Published var userRotation = 0 { didSet { pipeline.userRotation = userRotation } }

    let pipeline = MediaPipeline()
    let trust: TrustStore
    let settings: DesktopSettings
    private(set) var config: StreamConfig
    private var connection: FramedConnection?
    private var userClosed = true
    private var reconnectTask: Task<Void, Never>?
    private var tickTimer: Timer?
    private var localStatsTimer: Timer?
    private var pingId: Int64 = 0
    private var lastControlsSent = Date.distantPast
    private var lastStatus: DeviceStatus?
    private var pinContinuation: CheckedContinuation<String?, Never>?
    private var photoRequestId = 0
    private var lensChosen = false
    private var reconnectAttempts = 0
    lazy var receiver = FileReceiver { [settings] kind in kind == "video" ? settings.videosDir : settings.photosDir }

    /// The Mac's name as the iPhone shows it (PHONEVISION_DESKTOP_NAME: a neutral name for screenshots).
    let desktopName = ProcessInfo.processInfo.environment["PHONEVISION_DESKTOP_NAME"] ?? Host.current().localizedName ?? "Mac"

    init(trust: TrustStore, settings: DesktopSettings) {
        self.trust = trust
        self.settings = settings
        config = settings.streamConfig
        pip = settings.pip
        pipeline.pip = pip
        canvas = settings.canvas
        pipeline.canvas = canvas
        if ProcessInfo.processInfo.environment["PHONEVISION_AUDIO"] == "1" { config.audio = true }
        audio.listening = settings.listenAudio
        pipeline.requestKeyframe = { [weak self] in Task { @MainActor [weak self] in self?.send(.requestKeyframe) } }
    }

    var isActive: Bool { phase != .disconnected }

    // MARK: - Connection lifecycle

    func connect(_ t: ConnectTarget, label: String) {
        closeConnection()
        target = t
        targetLabel = label
        phoneId = nil
        reconnectAttempts = 0
        userClosed = false
        reconnectTask?.cancel()
        Task { await open(reconnecting: false) }
    }

    func disconnect() {
        userClosed = true
        reconnectTask?.cancel()
        closeConnection()
        resetState()
    }

    private func resetState() {
        phase = .disconnected
        target = nil
        targetLabel = nil
        phoneName = nil
        stream = nil
        transport = nil
        error = nil
        notice = nil
        camera = CameraUIState()
        telemetry.stats = ClientStats()
        telemetry.motion = nil
    }

    private func open(reconnecting: Bool) async {
        guard let t = target else { return }
        phase = reconnecting ? .reconnecting : .connecting
        error = reconnecting ? error : nil
        var conn: FramedConnection?
        do {
            let fingerprint = FingerprintBox()
            let nw: NWConnection
            switch t {
            case .iphoneUsb(let d): nw = try await UsbMux.connect(deviceId: d.deviceId, port: WireProtocol.usbPort)
            case .wifi(let endpoint, _, _):
                nw = NWConnection(to: endpoint, using: Transports.pinLaterTLS { fingerprint.set($0) })
            case .tcp(let host, let port):
                nw = NWConnection(host: .init(host), port: .init(rawValue: port)!, using: Transports.plain())
            }
            let c = FramedConnection(connection: nw, label: "pv-client")
            conn = c
            try await c.open(timeout: 5)
            let ack: HelloAck
            if t.transport == .wifi {
                guard let fp = fingerprint.get() else { throw TransportError(String(localized: "El iPhone no presentó certificado")) }
                c.peerFingerprint = fp
                let known = trust.find(fp)
                let first = try await Handshake.asClient(c, deviceName: desktopName, deviceId: trust.desktopId, authToken: known?.token ?? "")
                if first.pairingRequired {
                    try await pair(c, ack: first, fingerprint: fp, host: hostDescription(nw))
                    var a = first
                    a.accepted = true
                    a.pairingRequired = false
                    ack = a
                } else {
                    if var k = known {
                        k.name = first.deviceName
                        k.lastHost = hostDescription(nw)
                        trust.save(k)
                    }
                    ack = first
                }
            } else {
                ack = try await Handshake.asClient(c, deviceName: desktopName, deviceId: trust.desktopId, authToken: "")
                if let serial = t.usbSerial, !ack.deviceId.isEmpty {
                    settings.usbIdentities[serial] = ack.deviceId
                    settings.usbNames[serial] = ack.deviceName
                }
            }
            guard !userClosed, target == t else { c.close(); return }
            startSession(c, ack: ack, transport: t.transport)
        } catch let e as Handshake.Rejected {
            conn?.close()
            if e.code == .busy {
                scheduleReconnect(e.message)
            } else {
                userClosed = true
                phase = .disconnected
                error = e.message
            }
        } catch let e as PairingError {
            conn?.close()
            userClosed = true
            phase = .disconnected
            pinPrompt = nil
            error = "Emparejamiento: \(e.message)"
        } catch {
            conn?.close()
            scheduleReconnect(friendly(error))
        }
    }

    private func hostDescription(_ c: NWConnection) -> String {
        if case .hostPort(let h, _) = c.currentPath?.remoteEndpoint ?? c.endpoint { return "\(h)" }
        return "\(c.endpoint)"
    }

    /// PIN pairing; the fingerprint is the one negotiated in TLS, so the channel binding detects a MITM.
    private func pair(_ c: FramedConnection, ack: HelloAck, fingerprint: String, host: String) async throws {
        phase = .pairing
        phoneName = ack.deviceName
        let name = desktopName
        let phone = ack.deviceName.isEmpty ? "el iPhone" : ack.deviceName
        let token = try await withTimeout(150, String(localized: "Tiempo de emparejamiento agotado")) { [weak self] in
            try await PairingFlow.desktop(io: c, desktopName: name, phoneFingerprintSeen: fingerprint) {
                await self?.askPin(phone) ?? nil
            }
        }
        pinPrompt = nil
        if !ack.deviceId.isEmpty && ack.deviceId.caseInsensitiveCompare(fingerprint) != .orderedSame {
            throw PairingError(String(localized: "El iPhone anunció una identidad distinta de su certificado"))
        }
        trust.save(TrustedPhone(fingerprint: fingerprint, name: ack.deviceName, token: token, lastHost: host))
        Log.info("Paired with \(ack.deviceName) (\(Fingerprint.display(fingerprint)))")
    }

    private func askPin(_ phone: String) async -> String? {
        if let pin = ProcessInfo.processInfo.environment["PHONEVISION_PIN"] { return pin }
        pinPrompt = phone
        return await withCheckedContinuation { cont in pinContinuation = cont }
    }

    /// Called by the PIN sheet (nil = cancel).
    func submitPin(_ pin: String?) {
        pinPrompt = nil
        let c = pinContinuation
        pinContinuation = nil
        c?.resume(returning: pin)
    }

    private func startSession(_ c: FramedConnection, ack: HelloAck, transport t: LinkTransport) {
        pipeline.reset()
        connection = c
        transport = t
        phoneId = ack.deviceId.isEmpty ? nil : ack.deviceId
        phoneName = ack.deviceName
        let pipe = pipeline
        let receiver = self.receiver
        c.onVideo = { pipe.video($0) }
        c.onAudio = { pipe.audio($0) }
        c.onControl = { [weak self] m in
            switch m {
            case .pong(let p): pipe.pong(p)
            case .auxFrame(let a): pipe.aux(a)
            case .fileChunk(let chunk):
                let result = Result { try receiver.accept(chunk) }
                Task { @MainActor [weak self] in self?.handleTransfer(result) }
            default: Task { @MainActor [weak self] in self?.handle(m) }
            }
        }
        c.onClosed = { [weak self, weak c] e in Task { @MainActor [weak self] in self?.connectionLost(c, e) } }
        c.startReading()
        reconnectAttempts = 0
        phase = .connected
        error = nil
        notice = nil
        // This iPhone's own lens (the saved config may hold another phone's camera id).
        if let id = phoneId, let lens = settings.lens(for: id), lens != config.cameraId {
            config.cameraId = lens
            // Only this field: another PhoneVision window may have saved newer fps/size meanwhile.
            var saved = settings.streamConfig
            saved.cameraId = lens
            settings.streamConfig = saved
        }
        c.sendControl(.startStream(StartStream(config: config)))
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        tick()
        Log.info("Connected to \(ack.deviceName) over \(t.rawValue)")
    }

    private func scheduleReconnect(_ reason: String) {
        guard !userClosed else { return }
        phase = .reconnecting
        stream = nil
        error = reason
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            // Backoff 2 → 4 → 8 → 15 s while the phone does not answer.
            let delay = min(15.0, 2.0 * pow(2.0, Double(self?.reconnectAttempts ?? 0)))
            self?.reconnectAttempts += 1
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.userClosed, self.connection == nil else { return }
            await self.open(reconnecting: true)
        }
    }

    private func closeConnection() {
        stopPcRecording(reason: "desconectado")
        stopAudio(nil)
        tickTimer?.invalidate()
        tickTimer = nil
        if let c = connection {
            connection = nil
            c.onClosed = nil
            c.sendControl(.stopStream)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { c.close() }
        }
        submitPin(nil)
        pipeline.shutdown()
    }

    private func connectionLost(_ c: FramedConnection?, _ e: Error?) {
        guard let c, connection === c else { return }
        stopPcRecording(reason: String(localized: "se perdió la conexión"))
        stopAudio(nil)
        connection = nil
        tickTimer?.invalidate()
        pipeline.shutdown()
        Log.info("Connection lost: \(e?.localizedDescription ?? "closed by phone")")
        if userClosed {
            resetState()
        } else {
            scheduleReconnect(e.map(friendly) ?? String(localized: "El iPhone cerró la conexión"))
        }
    }

    private func tick() {
        guard let c = connection else { return }
        if pipeline.sinceLastPongUs > 6_000_000 {
            Log.error("Heartbeat timeout")
            c.close()
            return
        }
        pingId += 1
        c.sendControl(.ping(Ping(id: pingId, senderTimeUs: monotonicTimeUs())))
        refreshStats()
    }

    /// Overlay numbers (and the optional stats file). Runs with the iPhone connection, and on
    /// its own while a Mac camera is the picture without an iPhone.
    private func refreshStats() {
        if let f = pipeline.recorder?.failure { stopPcRecording(reason: f) }
        let snapshot = pipeline.snapshot(phone: lastStatus)
        if snapshot != telemetry.stats { telemetry.stats = snapshot }
        if let path = ProcessInfo.processInfo.environment["PHONEVISION_STATS_FILE"] {
            let s = stats
            var luma = -1.0
            if let pb = pipeline.lastFrame {
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                if let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)?.assumingMemoryBound(to: UInt8.self) {
                    let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
                    let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
                    var sum = 0, n = 0
                    for y in Swift.stride(from: 0, to: h, by: 16) { for x in Swift.stride(from: 0, to: w, by: 16) { sum += Int(base[y * stride + x]); n += 1 } }
                    luma = Double(sum) / Double(max(n, 1))
                }
                CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            }
            let feeder = pipeline.vcam
            let caps = camera.capabilities?.controls
            let extra = "roll=\(motion.map { String($0.roll) } ?? "-") pitch=\(motion.map { String($0.pitch) } ?? "-") stab=\(caps?.stabilizationModes.map(\.rawValue) ?? []) hdr=\(caps?.videoHdr ?? false) lowlight=\(caps?.lowLightBoost ?? false) smooth=\(caps?.smoothFocus ?? false) portrait=\(caps?.portraitEffect ?? false) wbNow=\(camera.live?.kelvin ?? 0)K/\(camera.live?.tintValue ?? 0) "
            let bgs = pipeline.background?.stats
            let bgInfo = String(format: "pd=%.2f bgmac=%.1f maskfps=%.0f phonemask=%.1f depthfps=%.0f phonedepth=%.1f auxkbps=%.0f maskoff=%.1f masksz=%@ depthsz=%@ note=%@ ",
                                bgs?.personDisparity ?? -1, bgs?.macMs ?? -1, bgs?.maskFps ?? 0, bgs?.phoneMaskMs ?? -1, bgs?.depthFps ?? 0, bgs?.phoneDepthMs ?? -1,
                                bgs?.kbps ?? 0, bgs?.maskOffsetMs ?? -1, bgs?.maskSize ?? "-", bgs?.depthSize ?? "-", bgs?.note ?? "-")
            let vcamInfo = extra + bgInfo + "vcam=\(feeder?.isRunning == true ? "on" : "off") sent=\(feeder?.framesSent ?? 0) err=\(feeder?.lastError ?? "-") "
            let line = vcamInfo + String(format: "luma=%.0f rot=%d phase=%@ stream=%@ rx=%.0f shown=%.0f kbps=%lld lat=%.1f phone=%.1f net=%.1f rtt=%.1f drop=%lld dec=%@ audio=%.0f cams=%d controls=%@ msg=%@\n",
                              luma, stream?.sensorOrientation ?? -1, phase.rawValue, stream.map { "\($0.width)x\($0.height)@\($0.fps)" } ?? "-", s.receivedFps, s.displayedFps,
                              s.bitrateBps / 1000, s.latencyMs ?? -1, s.phoneLatencyMs ?? -1, s.networkLatencyMs ?? -1, s.rttMs ?? -1,
                              s.droppedPackets, s.decoder ?? "-", s.audioFps, camera.capabilities?.cameras.count ?? 0,
                              "\(camera.live?.zoomRatio ?? 0)", (capture.message ?? notice ?? error ?? "-"))
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
        }
        if let rec = pipeline.recorder, var r = capture.pcRecording {
            r.bytes = rec.bytesWritten
            capture.pcRecording = r
        }
    }

    func send(_ m: ControlMessage) { connection?.sendControl(m) }

    /// What the background effect wants computed on the phone (mask / depth); re-sent with
    /// every new stream.
    var auxRequest = AuxRequest() {
        didSet { if auxRequest != oldValue, stream != nil { send(.auxRequest(auxRequest)) } }
    }

    private func friendly(_ e: Error) -> String {
        if let ne = e as? NWError {
            switch ne {
            case .posix(let code) where code == .ECONNREFUSED:
                return String(localized: "No se pudo conectar: ¿está abierta PhoneVision en el iPhone?")
            case .posix(let code) where code == .ETIMEDOUT: return String(localized: "El iPhone no respondió a tiempo")
            case .posix(let code) where code == .ECONNRESET:
                return String(localized: "El iPhone cortó la conexión (¿se cerró o pasó a segundo plano PhoneVision en el iPhone?)")
            case .tls: return String(localized: "Error de TLS con el iPhone")
            default: break
            }
        }
        return e.localizedDescription
    }

    // MARK: - Incoming control messages (main actor)

    private func handle(_ m: ControlMessage) {
        switch m {
        case .streamStarted(let s):
            if let prev = stream, prev.codec != s.codec || prev.width != s.width || prev.height != s.height {
                stopPcRecording(reason: String(localized: "cambió el formato del stream"))
            }
            stream = s
            pipeline.setStream(s)
            if auxRequest != AuxRequest() { send(.auxRequest(auxRequest)) }
            phase = .streaming
            error = nil
        case .streamStopped(let s):
            stream = nil
            pipeline.setStream(nil)
            pipeline.flushPhonePicture()
            phase = .connected
            notice = s.reason.isEmpty ? nil : s.reason
        case .deviceStatus(let s):
            lastStatus = s
        case .motion(let m):
            telemetry.motion = m
        case .audioStarted(let a): startAudio(a)
        case .audioStopped(let a): stopAudio(a.reason.isEmpty ? nil : a.reason)
        case .cameraCapabilities(let caps):
            let same = camera.capabilities?.activeCameraId == caps.activeCameraId
            camera.capabilities = caps
            if !same { camera.controls = CameraControls() }
            // The lens actually in use on this phone is remembered for it. A lens this phone does not
            // have (another phone, the Simulator) is not erased: the phone just uses its default.
            if let id = phoneId, !caps.activeCameraId.isEmpty, caps.activeCameraId == config.cameraId {
                settings.setLens(caps.activeCameraId, for: id)
            }
            // Diagnostics: PHONEVISION_LENS=<part of the lens name> picks that camera once.
            if let want = ProcessInfo.processInfo.environment["PHONEVISION_LENS"], !lensChosen,
               let cam = caps.cameras.first(where: { $0.name.localizedCaseInsensitiveContains(want) }), cam.id != caps.activeCameraId {
                lensChosen = true
                selectCamera(cam.id)
            }
        case .cameraState(let st):
            camera.live = st
            if let c = st.controls, Date().timeIntervalSince(lastControlsSent) > 1 { camera.controls = c }
        case .photoResult(let p):
            capture.photos = Array(([p] + capture.photos).prefix(20))
            if !p.error.isEmpty { capture.message = "Foto: \(p.error)" }
            else if p.fileId.isEmpty { capture.message = String(localized: "Foto guardada en el iPhone (\(p.width)×\(p.height))") }
            else { capture.message = String(localized: "Foto \(p.width)×\(p.height): recibiendo…") }
        case .recordingStatus(let r):
            capture.phoneRecording = r
            if !r.error.isEmpty { capture.message = String(localized: "Grabación en el iPhone: \(r.error)") }
            else if !r.active && !r.fileId.isEmpty { capture.message = String(localized: "Video guardado en el iPhone: \(r.name)") }
        case .error(let e):
            Log.info("Phone error \(e.code): \(e.message)")
            if e.fatal { error = e.message } else { notice = e.message }
        default:
            break
        }
    }

    private func handleTransfer(_ result: Result<FileReceiver.Transfer, Error>) {
        switch result {
        case .success(let t):
            capture.transfers = Array((capture.transfers.filter { $0.fileId != t.fileId } + [t]).suffix(10))
            if t.done {
                capture.message = String(localized: "Guardado en la Mac: \(t.file?.path ?? t.name)")
                capture.lastSaved = t.file
            }
        case .failure(let e):
            capture.message = String(localized: "Error al guardar: \(e.localizedDescription)")
        }
    }

    // MARK: - Commands

    /// Re-reads the studio settings (a profile was switched): window, canvas and the iPhone's
    /// stream settings (the phone camera restarts only if those changed).
    func reloadStudio() {
        pip = settings.pip
        canvas = settings.canvas
        let c = settings.streamConfig
        guard c != config else { return }
        if stream != nil { updateConfig(c) } else { config = c }
    }

    func updateConfig(_ c: StreamConfig) {
        config = c
        settings.streamConfig = c
        send(.startStream(StartStream(config: c)))
    }

    /// The iPhone's microphone on or off (the stream restarts briefly on the phone).
    func setPhoneAudio(_ on: Bool) {
        guard on != config.audio else { return }
        var c = config
        c.audio = on
        updateConfig(c)
    }

    func selectCamera(_ id: String) {
        // Only a real change restarts the phone camera (SwiftUI may call pickers' setters on appear).
        guard id != camera.capabilities?.activeCameraId else { return }
        var c = config
        c.cameraId = id
        if let phone = phoneId { settings.setLens(id, for: phone) }
        updateConfig(c)
    }

    /// Complete desired state; shown immediately (optimistic).
    func setControls(_ c: CameraControls) {
        lastControlsSent = Date()
        camera.controls = c
        send(.setCameraControls(SetCameraControls(controls: c)))
    }

    func tapToFocus(x: Double, y: Double) {
        send(.tapToFocus(TapToFocus(x: Float(x), y: Float(y))))
    }

    func takePhoto(destination: CaptureDestination, burst: Int, timerSeconds: Int) {
        photoRequestId += 1
        let id = photoRequestId
        if timerSeconds > 0 { capture.message = String(localized: "Foto en \(timerSeconds) s…") }
        Task {
            if timerSeconds > 0 { try? await Task.sleep(nanoseconds: UInt64(timerSeconds) * 1_000_000_000) }
            send(.takePhoto(TakePhoto(requestId: id, destination: destination, burst: burst)))
        }
    }

    func startPhoneRecording(_ c: RecordingConfig) { send(.startRecording(StartRecording(config: c))) }
    func stopPhoneRecording() { send(.stopRecording) }

    /// Downloads a file from the phone, resuming a partial download when there is one.
    func requestFile(_ fileId: String, name: String, kind: String) {
        send(.fileRequest(FileRequest(fileId: fileId, offset: receiver.resumeOffset(kind: kind, name: name))))
    }

    func startPcRecording(_ container: RecordContainer) {
        guard pipeline.recorder == nil, videoSource != .phone || stream != nil else { return }
        let mac = videoSource != .phone
        let composed = pip.enabled || canvas.size != .auto || imagesActive
        let s = stream
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        let dir = settings.videosDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = FileReceiver.uniqueTarget(dir, "PV_MAC_\(f.string(from: Date())).\(container.ext)")
        // Audio track from the chosen source (re-encoded recordings convert the iPhone's clock).
        let spec: AudioTrackSpec?
        switch audioSource {
        case .phone where pipeline.phoneMixer != nil:
            // The iPhone's microphone mixed with the screen audio (the mixer's AAC).
            spec = AudioTrackSpec(config: AudioSpecificConfig.make(sampleRate: AudioEncoder.sampleRate, channels: AudioEncoder.channels),
                                  sampleRate: AudioEncoder.sampleRate, channels: AudioEncoder.channels)
        case .phone:
            spec = audio.active ? AudioTrackSpec(config: audio.config, sampleRate: audio.sampleRate, channels: audio.channels) : nil
        case .mac, .none:
            // The Mac's mix: its microphone and/or the screen audio.
            spec = macMicRunning ? AudioTrackSpec(config: AudioSpecificConfig.make(sampleRate: AudioEncoder.sampleRate, channels: AudioEncoder.channels),
                                                  sampleRate: AudioEncoder.sampleRate, channels: AudioEncoder.channels) : nil
        }
        // Background effect on, or the Mac camera: record what is shown (re-encoded H.264).
        let effect = pipeline.background?.isActive == true
        let reencode = effect || mac || composed
        // Re-encoded frames are already upright (the pipeline turns them); a copied iPhone stream
        // carries the turn as a playback hint.
        let rotation = reencode ? 0 : ((s?.sensorOrientation ?? 0) + userRotation) % 360
        pipeline.recorder = StreamRecorder(url: url, codec: s?.codec ?? .h264, container: container,
                                           rotation: rotation, audio: spec,
                                           reencode: reencode, bitrate: max(8_000_000, s?.bitrateBps ?? 0))
        capture.pcRecording = PcRecording(url: url, startedAt: Date())
        send(.requestKeyframe) // the file starts without waiting for the next GOP
    }

    func stopPcRecording(reason: String? = nil) {
        guard let rec = pipeline.recorder else { return }
        pipeline.recorder = nil
        capture.pcRecording = nil
        let saved = rec.close()
        if !saved {
            capture.message = rec.failure.map { String(localized: "Error al grabar: \($0)") } ?? String(localized: "No se grabó nada (no llegó ningún keyframe)")
        } else {
            capture.message = reason.map { String(localized: "Grabación detenida (\($0)): \(rec.url.lastPathComponent)") } ?? String(localized: "Grabación guardada: \(rec.url.path)")
            capture.lastSaved = rec.url
        }
    }

    func rotate() { userRotation = (userRotation + 90) % 360 }

    // MARK: - Audio

    func setListening(_ on: Bool) {
        audio.listening = on
        settings.listenAudio = on
        restartAudio()
    }

    func setOutputDevice(_ d: AudioOutputDevice?) {
        audio.device = d
        restartAudio()
    }

    func setVolume(_ v: Float) {
        audio.volume = v
        pipeline.audioPlayer?.volume = v
    }

    private func startAudio(_ a: AudioStarted) {
        audio.active = true
        audio.sampleRate = a.sampleRate
        audio.channels = a.channels
        audio.config = a.config
        pipeline.phoneAudioFormat = (a.sampleRate, a.channels)
        audio.error = nil
        restartAudio()
    }

    private func stopAudio(_ reason: String?) {
        audio.active = false
        audio.error = reason
        pipeline.setAudioPlayer(nil)
    }

    private func restartAudio() {
        pipeline.setAudioPlayer(nil)
        guard audio.active, audio.listening else { return }
        // Delay audio by the measured video/audio latency gap so lips match the image.
        let sync = Int((stats.latencyMs ?? 100) - (stats.audioLatencyMs ?? 50))
        do {
            let p = try AudioPlayer(sampleRate: audio.sampleRate, channels: audio.channels, device: audio.device,
                                    syncDelayMs: min(max(sync, 0), 200))
            p.volume = audio.volume
            pipeline.setAudioPlayer(p)
        } catch {
            audio.error = String(localized: "No se pudo reproducir el audio: \(error.localizedDescription)")
        }
    }
}

/// Values that change many times per second; observed only by the overlays that draw them.
@MainActor
final class LiveTelemetry: ObservableObject {
    @Published var stats = ClientStats()
    @Published var motion: MotionState?
}

/// Thread-safe holder for the TLS fingerprint captured in the verify block.
final class FingerprintBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ v: String) { lock.lock(); value = v; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}
#endif
