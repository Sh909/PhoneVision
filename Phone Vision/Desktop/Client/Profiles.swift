#if os(macOS)
import Foundation
import AppKit
import Combine

/// One saved studio ("Clase", "Stream de juegos"…).
struct StudioProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
}

/// Complete studio profiles, like a live-production app: scenes, camera box, canvas, screen
/// capture, images and texts, background, guides, audio, live stream settings and the iPhone's
/// stream settings. Things that belong to this Mac (paired phones, folders, shortcuts, the
/// virtual microphone, stream keys in the Keychain) are shared by every profile.
///
/// The current profile is saved when switching away, so changes are never lost. Switching
/// happens live (no restart, the iPhone camera is not reopened unless its settings differ) and
/// is not allowed while recording or streaming.
@MainActor
final class Profiles: ObservableObject {
    @Published private(set) var profiles: [StudioProfile] = []
    @Published private(set) var currentID: UUID?
    @Published var message: String?

    weak var model: DesktopModel?
    private let d = UserDefaults.standard

    /// The settings a profile holds (UserDefaults keys and key prefixes).
    static let keys = ["pv.scenes", "pv.scenes.transition", "pv.pip", "pv.canvas", "pv.screen", "pv.screen.presets",
                       "pv.images", "pv.audio.source", "pv.audio.mic", "pv.audio.screenVolume", "pv.audio.micVolume", "pv.audio.filters",
                       "pv.live", "pv.stream", "pv.presets"]
    static let prefixes = ["pv.bg.", "pv.assist."]

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhoneVision/Profiles", isDirectory: true)
    }

    var current: StudioProfile? { profiles.first { $0.id == currentID } }

    init() {
        profiles = d.data(forKey: "pv.profiles").flatMap { try? JSONDecoder().decode([StudioProfile].self, from: $0) } ?? []
        currentID = d.string(forKey: "pv.profile.current").flatMap(UUID.init)
        // First run: what is set up now becomes the first profile.
        if profiles.isEmpty || current == nil {
            let p = StudioProfile(name: "Predeterminado")
            profiles = [p] + profiles.filter { $0.id != p.id }
            currentID = p.id
            saveList()
            writeSnapshot(p.id)
        }
    }

    func attach(_ model: DesktopModel) {
        self.model = model
        model.images.filesUsedElsewhere = { [weak self] in self?.pictureFilesInOtherProfiles() ?? [] }
    }

    // MARK: Switching

    /// Why switching is not possible now (nil = it is).
    var blockedReason: String? {
        guard let m = model else { return nil }
        if m.client.capture.pcRecording != nil { return String(localized: "Detén la grabación para cambiar de perfil") }
        if m.live.isLive { return String(localized: "Termina la emisión para cambiar de perfil") }
        return nil
    }

    func switchTo(_ p: StudioProfile) {
        guard p.id != currentID else { return }
        if let why = blockedReason { message = why; return }
        // Keep what was changed in the profile we leave.
        if let c = currentID { writeSnapshot(c) }
        apply(snapshot(p.id))
        currentID = p.id
        saveList()
        message = nil
        Log.info("Profile: \(p.name)")
    }

    // MARK: Creating and editing

    /// A new profile, a copy of the current studio or empty (default settings).
    func create(name: String, empty: Bool) {
        if let why = blockedReason { message = why; return }
        if let c = currentID { writeSnapshot(c) }
        let p = StudioProfile(name: uniqueName(name))
        profiles.append(p)
        if empty {
            apply([:])
        }
        currentID = p.id
        writeSnapshot(p.id)
        saveList()
    }

    func duplicate(_ p: StudioProfile) {
        if p.id == currentID { writeSnapshot(p.id) }
        let copy = StudioProfile(name: uniqueName("\(p.name) (copia)"))
        profiles.append(copy)
        Self.write(snapshot(p.id), to: Self.file(copy.id))
        saveList()
    }

    func rename(_ p: StudioProfile, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let i = profiles.firstIndex(where: { $0.id == p.id }) else { return }
        profiles[i].name = n
        saveList()
    }

    /// The current profile cannot be deleted (switch first); the last one neither.
    func delete(_ p: StudioProfile) {
        guard p.id != currentID, profiles.count > 1 else { return }
        profiles.removeAll { $0.id == p.id }
        try? FileManager.default.removeItem(at: Self.file(p.id))
        saveList()
    }

    private func uniqueName(_ base: String) -> String {
        let b = base.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Perfil") : base.trimmingCharacters(in: .whitespaces)
        var n = b, k = 2
        while profiles.contains(where: { $0.name == n }) { n = "\(b) \(k)"; k += 1 }
        return n
    }

    // MARK: Snapshots

    private func isProfileKey(_ k: String) -> Bool {
        Self.keys.contains(k) || Self.prefixes.contains { k.hasPrefix($0) }
    }

    /// The profile's settings as they are now in UserDefaults.
    private func capture() -> [String: Any] {
        d.dictionaryRepresentation().filter { isProfileKey($0.key) }
    }

    private func writeSnapshot(_ id: UUID) {
        Self.write(capture(), to: Self.file(id))
    }

    private func snapshot(_ id: UUID) -> [String: Any] {
        guard let data = try? Data(contentsOf: Self.file(id)),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return dict
    }

    /// Puts a snapshot in UserDefaults (keys it lacks go back to their defaults) and has every
    /// part of the studio re-read its settings.
    private func apply(_ snap: [String: Any]) {
        for k in capture().keys where snap[k] == nil { d.removeObject(forKey: k) }
        for (k, v) in snap where isProfileKey(k) { d.set(v, forKey: k) }
        model?.reloadStudio()
    }

    /// Picture files referenced by the other profiles' image lists.
    private func pictureFilesInOtherProfiles() -> Set<String> {
        var files = Set<String>()
        for p in profiles where p.id != currentID {
            guard let data = snapshot(p.id)["pv.images"] as? Data,
                  let items = try? JSONDecoder().decode([ImageOverlay].self, from: data) else { continue }
            files.formUnion(items.filter { !$0.isText }.map(\.file))
        }
        return files
    }

    private static func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).plist") }

    private static func write(_ dict: [String: Any], to url: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func saveList() {
        d.set(try? JSONEncoder().encode(profiles), forKey: "pv.profiles")
        d.set(currentID?.uuidString, forKey: "pv.profile.current")
    }
}
#endif
