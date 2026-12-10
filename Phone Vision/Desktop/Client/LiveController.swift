#if os(macOS)
import Foundation
import Combine
import Security

enum LiveService: String, Codable, CaseIterable, Identifiable, Hashable {
    case youtube = "YouTube", twitch = "Twitch", facebook = "Facebook", custom = "Otro"
    var id: String { rawValue }

    /// The usual ingest server (the user can change it).
    var defaultServer: String {
        switch self {
        case .youtube: return "rtmp://a.rtmp.youtube.com/live2"
        case .twitch: return "rtmp://live.twitch.tv/app"
        case .facebook: return "rtmps://live-api-s.facebook.com:443/rtmp"
        case .custom: return "rtmp://"
        }
    }

    /// Where to find the stream key.
    var keyHelp: String {
        switch self {
        case .youtube: return String(localized: "YouTube Studio → Emitir en directo → Clave de transmisión.")
        case .twitch: return String(localized: "Panel de control del creador → Configuración → Transmisión → Clave de transmisión principal.")
        case .facebook: return String(localized: "Facebook → Vídeo en directo → Usar clave de transmisión.")
        case .custom: return String(localized: "La clave o nombre de la emisión que indique tu servidor.")
        }
    }
}

enum LiveResolution: String, Codable, CaseIterable, Identifiable, Hashable {
    case p1080 = "1080p", p720 = "720p"
    var id: String { rawValue }
    var size: (Int, Int) { self == .p1080 ? (1920, 1080) : (1280, 720) }
}

struct LiveSettings: Codable, Equatable {
    var service: LiveService = .youtube
    var servers: [String: String] = [:]
    var resolution: LiveResolution = .p1080
    var fps = 30
    var bitrateKbps = 6000

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LiveSettings()
        service = try c.decodeIfPresent(LiveService.self, forKey: .service) ?? d.service
        servers = try c.decodeIfPresent([String: String].self, forKey: .servers) ?? d.servers
        resolution = try c.decodeIfPresent(LiveResolution.self, forKey: .resolution) ?? d.resolution
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? d.fps
        bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? d.bitrateKbps
    }

    var server: String { servers[service.rawValue] ?? service.defaultServer }
}

/// Live streaming (RTMP/RTMPS): settings, the stream key (in the Keychain, one per service),
/// start/stop and automatic reconnection while live.
@MainActor
final class LiveController: ObservableObject {
    enum Phase: Equatable { case idle, connecting, live, reconnecting, failed(String) }

    @Published var settings: LiveSettings { didSet { if settings != oldValue { save() } } }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var startedAt: Date?
    @Published private(set) var stats = LiveStreamer.Stats(fps: 0, kbps: 0, dropped: 0, queuedMs: 0)
    @Published private(set) var message: String?

    weak var client: PhoneClient?
    private var rtmp: RTMPClient?
    private var streamer: LiveStreamer?
    private var statsTimer: Timer?
    private var retryTask: Task<Void, Never>?
    private var attempts = 0
    private let d = UserDefaults.standard

    var isLive: Bool { phase == .live || phase == .reconnecting || phase == .connecting }

    init() {
        settings = d.data(forKey: "pv.live").flatMap { try? JSONDecoder().decode(LiveSettings.self, from: $0) } ?? LiveSettings()
    }

    /// Re-reads the saved stream settings (a profile was switched; never while live).
    func reload() {
        settings = d.data(forKey: "pv.live").flatMap { try? JSONDecoder().decode(LiveSettings.self, from: $0) } ?? LiveSettings()
    }

    // MARK: Stream key (Keychain)

    private static let keychainService = "com.angelfernandez.phonevision.live"

    var streamKey: String {
        get { Self.readKey(settings.service.rawValue) ?? "" }
        set { Self.writeKey(newValue, account: settings.service.rawValue); objectWillChange.send() }
    }

    var hasKey: Bool { !effectiveKey.isEmpty }

    /// Diagnostics: PHONEVISION_LIVE_URL / PHONEVISION_LIVE_KEY override the server and key for
    /// this run (nothing is saved, the Keychain is not touched).
    private let envServer = ProcessInfo.processInfo.environment["PHONEVISION_LIVE_URL"]
    private let envKey = ProcessInfo.processInfo.environment["PHONEVISION_LIVE_KEY"]
    private var effectiveKey: String { envKey ?? streamKey }
    var diagnosticsRequested: Bool { envServer != nil && envKey != nil }

    private static func readKey(_ account: String) -> String? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService,
                                  kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeKey(_ key: String, account: String) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService, kSecAttrAccount: account]
        SecItemDelete(q as CFDictionary)
        guard !key.isEmpty else { return }
        var add = q
        add[kSecValueData] = Data(key.utf8)
        add[kSecAttrLabel] = "PhoneVision: clave de emisión (\(account))"
        SecItemAdd(add as CFDictionary, nil)
    }

    // MARK: Start / stop

    func start() {
        guard !isLive else { return }
        guard hasKey else { phase = .failed(String(localized: "Escribe la clave de transmisión")); return }
        attempts = 0
        message = nil
        Task { await connect(first: true) }
    }

    func stop() {
        retryTask?.cancel()
        retryTask = nil
        teardown()
        phase = .idle
        startedAt = nil
        message = String(localized: "Emisión terminada")
    }

    private func connect(first: Bool) async {
        guard let client else { return }
        phase = first ? .connecting : .reconnecting
        let s = settings
        let (w, h) = s.resolution.size
        let rtmp = RTMPClient()
        self.rtmp = rtmp
        do {
            try await rtmp.connect(url: envServer ?? s.server, key: effectiveKey)
            let streamer = try LiveStreamer(client: rtmp, width: w, height: h, fps: s.fps, bitrate: s.bitrateKbps * 1000)
            let audio: (Int, Int)? = client.audioSource == .phone && client.pipeline.phoneMixer == nil
                ? client.pipeline.phoneAudioFormat.map { ($0.rate, $0.channels) }
                : (client.macMicRunning ? (AudioEncoder.sampleRate, AudioEncoder.channels) : nil)
            rtmp.sendMetadata(width: w, height: h, fps: s.fps, videoKbps: s.bitrateKbps, audio: audio)
            rtmp.onClosed = { [weak self] reason in Task { @MainActor [weak self] in self?.dropped(reason) } }
            self.streamer = streamer
            client.pipeline.live = streamer
            attempts = 0
            phase = .live
            if startedAt == nil { startedAt = Date() }
            message = nil
            startStats()
            Log.info("Live: publishing to \(envServer ?? s.service.rawValue) \(w)x\(h)@\(s.fps) \(s.bitrateKbps) kbps")
        } catch {
            rtmp.close()
            self.rtmp = nil
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Log.info("Live: \(text)")
            if first {
                phase = .failed(text)
                startedAt = nil
            } else {
                retry(text)
            }
        }
    }

    /// The connection dropped while live: try again (2, 4, 8… up to 15 s), keeping the timer.
    private func dropped(_ reason: String) {
        guard phase == .live else { return }
        teardown()
        retry(reason)
    }

    private func retry(_ reason: String) {
        phase = .reconnecting
        message = String(localized: "Se cortó la emisión (\(reason)). Reconectando…")
        attempts += 1
        guard attempts <= 10 else {
            phase = .failed(String(localized: "No se pudo reconectar: \(reason)"))
            startedAt = nil
            return
        }
        let delay = min(15.0, 2.0 * pow(2.0, Double(attempts - 1)))
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.phase == .reconnecting else { return }
            await self.connect(first: false)
        }
    }

    private func teardown() {
        statsTimer?.invalidate()
        statsTimer = nil
        client?.pipeline.live = nil
        streamer?.stop()
        streamer = nil
        rtmp?.onClosed = nil
        rtmp?.close()
        rtmp = nil
    }

    private func startStats() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let s = self.streamer?.stats else { return }
                self.stats = s
            }
        }
    }

    private func save() {
        d.set(try? JSONEncoder().encode(settings), forKey: "pv.live")
    }
}
#endif
