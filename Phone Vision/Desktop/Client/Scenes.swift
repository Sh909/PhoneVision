#if os(macOS)
import Foundation
import Combine

/// One saved layout: which source is the main picture and the picture-in-picture window.
struct SceneLayout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Kept for scenes saved before screens existed (`main` wins when set).
    var mainIsMac: Bool
    var pip: PipSettings
    var main: SourceKind?

    var mainSource: SourceKind { main ?? (mainIsMac ? .mac : .phone) }

    init(name: String, main: SourceKind, pip: PipSettings) {
        self.name = name
        self.mainIsMac = main == .mac
        self.pip = pip
        self.main = main
    }
}

enum SceneTransition: String, Codable, CaseIterable, Identifiable, Hashable {
    case cut = "Corte", fade = "Fundido"
    var id: String { rawValue }
}

/// Scenes in the style of a live-production app: switch with a click or ⌘1…⌘9, with a cut
/// or a fade. Opens the Mac camera or the screen capture when a scene needs them.
@MainActor
final class Scenes: ObservableObject {
    @Published var scenes: [SceneLayout] { didSet { save() } }
    @Published var transition: SceneTransition { didSet { d.set(transition.rawValue, forKey: "pv.scenes.transition") } }
    @Published var message: String?
    /// The scene applied last (its images are the ones shown).
    @Published private(set) var activeID: UUID?

    weak var client: PhoneClient?
    weak var macCameras: MacCameras?
    weak var screen: ScreenSource?
    private let d = UserDefaults.standard
    private var pending: SceneLayout?
    private var pendingSince = Date.distantPast
    private var bag: Set<AnyCancellable> = []

    static let fadeMs = 400

    init() {
        if let data = d.data(forKey: "pv.scenes"), let list = try? JSONDecoder().decode([SceneLayout].self, from: data), !list.isEmpty {
            // Scenes saved before screen capture existed get the screen ones once.
            let added = d.bool(forKey: "pv.scenes.screenAdded") ? [] : Self.screenScenes.filter { new in !list.contains { $0.name == new.name } }
            scenes = list + added
        } else {
            scenes = Self.defaultScenes
        }
        transition = SceneTransition(rawValue: d.string(forKey: "pv.scenes.transition") ?? "") ?? .fade
        if !d.bool(forKey: "pv.scenes.screenAdded") {
            save()   // didSet does not run in init
            d.set(true, forKey: "pv.scenes.screenAdded")
        }
    }

    /// The scenes a new studio (or a new empty profile) starts with.
    static var defaultScenes: [SceneLayout] {
        var window = PipSettings()
        window.enabled = true
        return [
            SceneLayout(name: "iPhone", main: .phone, pip: PipSettings()),
            SceneLayout(name: "Mac", main: .mac, pip: PipSettings()),
            SceneLayout(name: "iPhone + Mac", main: .phone, pip: window),
            SceneLayout(name: "Mac + iPhone", main: .mac, pip: window),
        ] + screenScenes
    }

    /// Re-reads the saved scenes (a profile was switched).
    func reload() {
        let list = d.data(forKey: "pv.scenes").flatMap { try? JSONDecoder().decode([SceneLayout].self, from: $0) }
        scenes = (list?.isEmpty ?? true) ? Self.defaultScenes : list!
        transition = SceneTransition(rawValue: d.string(forKey: "pv.scenes.transition") ?? "") ?? .fade
        pending = nil
        activeID = nil
        message = nil
    }

    /// The screen alone, and the screen with each camera in the bottom-right box.
    private static var screenScenes: [SceneLayout] {
        func box(_ s: SourceKind) -> PipSettings {
            var p = PipSettings()
            p.enabled = true
            p.source = s
            p.size = 0.25
            return p
        }
        return [
            SceneLayout(name: "Pantalla", main: .screen, pip: PipSettings()),
            SceneLayout(name: "Pantalla + iPhone", main: .screen, pip: box(.phone)),
            SceneLayout(name: "Pantalla + Mac", main: .screen, pip: box(.mac)),
        ]
    }

    /// Wires the client: a scene waiting for the Mac camera or the screen is applied once
    /// everything it needs is open.
    func attach(client: PhoneClient, macCameras: MacCameras, screen: ScreenSource) {
        self.client = client
        self.macCameras = macCameras
        self.screen = screen
        Publishers.Merge(client.$macCamera.map { _ in () }, client.$screen.map { _ in () })
            .receive(on: DispatchQueue.main)   // after the value is set
            .sink { [weak self] _ in self?.applyPendingIfReady() }
            .store(in: &bag)
    }

    private func applyPendingIfReady() {
        guard let p = pending, let client else { return }
        // A source opened much later (by hand, after a failed attempt) is not this scene's.
        guard Date().timeIntervalSince(pendingSince) < 10 else { pending = nil; return }
        guard missingLocalSources(p, client).isEmpty else { return }
        pending = nil
        apply(p)
    }

    /// Mac sources the scene shows that are not open yet (the iPhone is never opened here).
    private func missingLocalSources(_ s: SceneLayout, _ client: PhoneClient) -> [SourceKind] {
        var needed = [s.mainSource]
        if let o = client.overlay(main: s.mainSource, pip: s.pip) { needed.append(o) }
        return needed.filter { $0 != .phone && !client.isAvailable($0) }
    }

    /// The scene whose images are shown: the last one applied while it is still what is on
    /// screen, else a scene matching the screen, else the last one applied.
    func currentSceneID() -> UUID? {
        if let a = activeID, let s = scenes.first(where: { $0.id == a }), isLive(s) { return a }
        return scenes.first(where: isLive)?.id ?? activeID
    }

    func isLive(_ s: SceneLayout) -> Bool {
        guard let c = client, s.mainSource == c.mainSource, s.pip.enabled == c.pip.enabled else { return false }
        guard s.pip.enabled else { return true }
        // Same window source, place and look (the stored source may be implicit).
        var a = s.pip, b = c.pip
        guard c.overlay(main: s.mainSource, pip: a) == c.overlaySource else { return false }
        a.source = nil; b.source = nil
        return a == b
    }

    func activate(_ s: SceneLayout) {
        guard let client, !isLive(s) else { return }
        message = nil
        let missing = missingLocalSources(s, client)
        guard !missing.isEmpty else { apply(s); return }
        if missing.contains(.mac) {
            guard let cams = macCameras, cams.openDefault(makeMain: false) else {
                message = String(localized: "«\(s.name.loc)» necesita una cámara de la Mac y no hay ninguna")
                return
            }
        }
        // The fade starts now from the current picture; it plays when the sources deliver.
        if transition == .fade { client.pipeline.beginTransition(ms: Self.fadeMs) }
        pending = s
        pendingSince = Date()
        if missing.contains(.screen), let screen {
            Task { [weak self] in
                guard !(await screen.ensureRunning(makeMain: false)) else { return }
                guard let self, self.pending?.id == s.id else { return }
                self.pending = nil
                self.message = String(localized: "«\(s.name.loc)»: \(screen.error ?? "no se pudo capturar la pantalla")")
            }
        }
    }

    private func apply(_ s: SceneLayout) {
        guard let client else { return }
        if transition == .fade { client.pipeline.beginTransition(ms: Self.fadeMs) }
        activeID = s.id
        client.pip = s.pip
        client.setMain(s.mainSource)
    }

    /// Saves what is on screen as a new scene.
    func saveCurrent(name: String) {
        guard let client else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        let s = SceneLayout(name: n.isEmpty ? "Escena \(scenes.count + 1)" : n, main: client.mainSource, pip: client.pip)
        scenes.append(s)
        activeID = s.id
    }

    func updateWithCurrent(_ s: SceneLayout) {
        guard let client, let i = scenes.firstIndex(where: { $0.id == s.id }) else { return }
        scenes[i].main = client.mainSource
        scenes[i].mainIsMac = client.mainSource == .mac
        scenes[i].pip = client.pip
    }

    func delete(_ s: SceneLayout) { scenes.removeAll { $0.id == s.id } }

    private func save() {
        d.set(try? JSONEncoder().encode(scenes), forKey: "pv.scenes")
    }
}
#endif
