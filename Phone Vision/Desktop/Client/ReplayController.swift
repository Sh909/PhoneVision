#if os(macOS)
import Foundation
import AppKit
import Combine

/// Instant replay: keeps the last 30 s / 1 min / 2 min of the program and saves them on demand
/// (button, or ⌃⌥⌘S from any app) as an MP4 in the videos folder.
@MainActor
final class ReplayController: ObservableObject {
    @Published var enabled: Bool { didSet { if enabled != oldValue { d.set(enabled, forKey: "pv.replay.enabled"); restart() } } }
    @Published var seconds: Int { didSet { if seconds != oldValue { d.set(seconds, forKey: "pv.replay.seconds"); restart() } } }
    @Published private(set) var saving = false
    @Published private(set) var lastSaved: URL?
    @Published var error: String?

    static let choices = [30, 60, 120]

    weak var client: PhoneClient?
    private var buffer: ReplayBuffer?
    private let d = UserDefaults.standard

    init() {
        enabled = d.bool(forKey: "pv.replay.enabled")
        let s = d.integer(forKey: "pv.replay.seconds")
        seconds = Self.choices.contains(s) ? s : 30
    }

    func attach(_ client: PhoneClient) {
        self.client = client
        restart()
    }

    /// Seconds held now (for the panel).
    var heldSeconds: Double { buffer?.heldSeconds ?? 0 }

    private func restart() {
        client?.pipeline.replay = nil
        buffer?.stop()
        buffer = nil
        guard enabled, let client else { return }
        do {
            let b = try ReplayBuffer(seconds: seconds)
            buffer = b
            client.pipeline.replay = b
            error = nil
        } catch {
            self.error = String(localized: "No se pudo preparar la repetición: \(error.localizedDescription)")
        }
    }

    /// Saves what is held now. Returns a short message for the notice.
    @discardableResult
    func save() async -> String {
        guard enabled, let buffer, let client else { return String(localized: "Activa la repetición instantánea") }
        guard !saving else { return String(localized: "Ya se está guardando") }
        saving = true
        defer { saving = false }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        let dir = client.settings.videosDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = FileReceiver.uniqueTarget(dir, "PV_REPETICION_\(f.string(from: Date())).mp4")
        do {
            let duration = try await buffer.save(to: url)
            lastSaved = url
            error = nil
            Log.info("Replay saved: \(url.lastPathComponent) (\(String(format: "%.1f", duration)) s)")
            return String(format: String(localized: "Repetición guardada (%.0f s)"), duration)
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            self.error = text
            return text
        }
    }

    func reveal() {
        if let u = lastSaved { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }
}
#endif
