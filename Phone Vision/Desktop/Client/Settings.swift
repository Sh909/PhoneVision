#if os(macOS)
import Foundation

/// A phone this Mac paired with over Wi-Fi.
struct TrustedPhone: Codable, Hashable, Identifiable {
    var fingerprint: String
    var name: String
    var token: String
    var lastHost: String
    var id: String { fingerprint }
}

/// Pairing secrets, kept in ~/Library/Application Support/PhoneVision/trust.json (mode 0600).
final class TrustStore: @unchecked Sendable {
    private struct File: Codable {
        var desktopId: String
        var phones: [TrustedPhone]
    }

    private let lock = NSLock()
    private let url: URL
    private var data: File

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhoneVision", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("trust.json")
        if let raw = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: raw) {
            data = f
        } else {
            data = File(desktopId: UUID().uuidString, phones: [])
            persist()
        }
    }

    var desktopId: String { lock.lock(); defer { lock.unlock() }; return data.desktopId }
    var phones: [TrustedPhone] { lock.lock(); defer { lock.unlock() }; return data.phones }

    func find(_ fingerprint: String) -> TrustedPhone? {
        lock.lock(); defer { lock.unlock() }
        return data.phones.first { $0.fingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame }
    }

    func findShort(_ shortId: String) -> TrustedPhone? {
        guard !shortId.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        return data.phones.first { $0.fingerprint.uppercased().hasPrefix(shortId.uppercased()) }
    }

    func save(_ p: TrustedPhone) {
        lock.lock()
        data.phones.removeAll { $0.fingerprint.caseInsensitiveCompare(p.fingerprint) == .orderedSame }
        data.phones.append(p)
        lock.unlock()
        persist()
    }

    func forget(_ fingerprint: String) {
        lock.lock()
        data.phones.removeAll { $0.fingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame }
        lock.unlock()
        persist()
    }

    private func persist() {
        lock.lock()
        let snapshot = data
        lock.unlock()
        guard let raw = try? JSONEncoder().encode(snapshot) else { return }
        try? raw.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Stream preset ("Videollamada 1080p30"…), optionally with camera controls.
struct StreamPreset: Codable, Hashable, Identifiable {
    var name: String
    var configBase64: String
    var controlsBase64: String?
    var builtIn = false
    var id: String { name }

    var config: StreamConfig? { Data(base64Encoded: configBase64).flatMap { try? StreamConfig(proto: $0) } }
    var controls: CameraControls? { controlsBase64.flatMap { Data(base64Encoded: $0) }.flatMap { try? CameraControls(proto: $0) } }

    init(name: String, config: StreamConfig, controls: CameraControls? = nil, builtIn: Bool = false) {
        self.name = name
        configBase64 = config.protoData().base64EncodedString()
        controlsBase64 = controls?.protoData().base64EncodedString()
        self.builtIn = builtIn
    }

    static let builtIns: [StreamPreset] = [
        StreamPreset(name: "Videollamada 1080p30", config: StreamConfig(width: 1920, height: 1080, fps: 30, bitrateBps: 8_000_000), builtIn: true),
        StreamPreset(name: "Wi-Fi ligero 720p30", config: StreamConfig(width: 1280, height: 720, fps: 30, bitrateBps: 3_000_000), builtIn: true),
        StreamPreset(name: "Fluido 1080p60", config: StreamConfig(width: 1920, height: 1080, fps: 60, bitrateBps: 12_000_000), builtIn: true),
        StreamPreset(name: "Calidad 4K30 (H.265)", config: StreamConfig(codec: .h265, width: 3840, height: 2160, fps: 30, bitrateBps: 20_000_000), builtIn: true),
    ]
}

/// Persistent desktop settings (UserDefaults; protocol values stored as protobuf base64).
final class DesktopSettings {
    private let d = UserDefaults.standard

    var streamConfig: StreamConfig {
        get { d.data(forKey: "pv.stream").flatMap { try? StreamConfig(proto: $0) } ?? StreamConfig() }
        set { d.set(newValue.protoData(), forKey: "pv.stream") }
    }

    var autoConnect: Bool {
        get { d.object(forKey: "pv.autoConnect") as? Bool ?? true }
        set { d.set(newValue, forKey: "pv.autoConnect") }
    }

    var photosDir: URL {
        get { d.url(forKey: "pv.photosDir") ?? Self.defaultDir(.picturesDirectory) }
        set { d.set(newValue, forKey: "pv.photosDir") }
    }

    var videosDir: URL {
        get { d.url(forKey: "pv.videosDir") ?? Self.defaultDir(.moviesDirectory) }
        set { d.set(newValue, forKey: "pv.videosDir") }
    }

    var userPresets: [StreamPreset] {
        get { d.data(forKey: "pv.presets").flatMap { try? JSONDecoder().decode([StreamPreset].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "pv.presets") }
    }

    /// usb serial/udid → phone identity, so a phone switching USB ↔ Wi-Fi is recognised.
    var usbIdentities: [String: String] {
        get { d.dictionary(forKey: "pv.usbIds") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "pv.usbIds") }
    }

    var usbNames: [String: String] {
        get { d.dictionary(forKey: "pv.usbNames") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "pv.usbNames") }
    }

    var canvas: CanvasSettings {
        get { d.data(forKey: "pv.canvas").flatMap { try? JSONDecoder().decode(CanvasSettings.self, from: $0) } ?? CanvasSettings() }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "pv.canvas") }
    }

    var pip: PipSettings {
        get { d.data(forKey: "pv.pip").flatMap { try? JSONDecoder().decode(PipSettings.self, from: $0) } ?? PipSettings() }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "pv.pip") }
    }

    var listenAudio: Bool {
        get { d.object(forKey: "pv.listen") as? Bool ?? true }
        set { d.set(newValue, forKey: "pv.listen") }
    }

    /// Last lens chosen on each iPhone (by its device id), so another phone or the Simulator
    /// does not make one forget its lens.
    func lens(for phoneId: String) -> String? {
        (d.dictionary(forKey: "pv.lensByPhone") as? [String: String])?[phoneId]
    }

    func setLens(_ cameraId: String, for phoneId: String) {
        var all = d.dictionary(forKey: "pv.lensByPhone") as? [String: String] ?? [:]
        all[phoneId] = cameraId
        d.set(all, forKey: "pv.lensByPhone")
    }

    var lastManualHost: String {
        get { d.string(forKey: "pv.manualHost") ?? "" }
        set { d.set(newValue, forKey: "pv.manualHost") }
    }

    private static func defaultDir(_ kind: FileManager.SearchPathDirectory) -> URL {
        FileManager.default.urls(for: kind, in: .userDomainMask)[0].appendingPathComponent("PhoneVision", isDirectory: true)
    }
}
#endif
