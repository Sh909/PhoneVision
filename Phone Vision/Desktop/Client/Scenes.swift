#if os(macOS)
import Foundation
import Combine

/// One saved layout: which source is the main picture and the picture-in-picture window.
struct SceneLayout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var mainIsMac: Bool
    var pip: PipSettings

    /// Same picture as the live state (window details only count while the window is on).
    func matches(mainIsMac m: Bool, pip p: PipSettings) -> Bool {
        guard mainIsMac == m, pip.enabled == p.enabled else { return false }
        return !pip.enabled || pip == p
    }
}

enum SceneTransition: String, Codable, CaseIterable, Identifiable, Hashable {
    case cut = "Corte", fade = "Fundido"
    var id: String { rawValue }
}

/// Scenes in the style of a live-production app: switch with a click or ⌘1…⌘9, with a cut
/// or a fade. Opens the Mac camera when a scene needs it.
@MainActor
final class Scenes: ObservableObject {
    @Published var scenes: [SceneLayout] { didSet { save() } }
    @Published var transition: SceneTransition { didSet { d.set(transition.rawValue, forKey: "pv.scenes.transition") } }
    @Published var message: String?

    weak var client: PhoneClient?
    weak var macCameras: MacCameras?
    private let d = UserDefaults.standard
    private var pending: SceneLayout?
    private var pendingSince = Date.distantPast
    private var bag: Set<AnyCancellable> = []

    static let fadeMs = 400

    init() {
        if let data = d.data(forKey: "pv.scenes"), let list = try? JSONDecoder().decode([SceneLayout].self, from: data), !list.isEmpty {
            scenes = list
        } else {
            var window = PipSettings()
            window.enabled = true
            scenes = [
                SceneLayout(name: "iPhone", mainIsMac: false, pip: PipSettings()),
                SceneLayout(name: "Mac", mainIsMac: true, pip: PipSettings()),
                SceneLayout(name: "iPhone + Mac", mainIsMac: false, pip: window),
                SceneLayout(name: "Mac + iPhone", mainIsMac: true, pip: window),
            ]
        }
        transition = SceneTransition(rawValue: d.string(forKey: "pv.scenes.transition") ?? "") ?? .fade
    }

    /// Wires the client: a scene waiting for the Mac camera is applied once it is open.
    func attach(client: PhoneClient, macCameras: MacCameras) {
        self.client = client
        self.macCameras = macCameras
        client.$macCamera
            .receive(on: DispatchQueue.main)   // after the value is set
            .sink { [weak self] cam in
                guard let self, cam != nil, let p = pending else { return }
                pending = nil
                // A camera opened much later (by hand, after a failed attempt) is not this scene's.
                if Date().timeIntervalSince(pendingSince) < 10 { apply(p) }
            }
            .store(in: &bag)
    }

    func isLive(_ s: SceneLayout) -> Bool {
        guard let c = client else { return false }
        return s.matches(mainIsMac: c.mainIsMac, pip: c.pip)
    }

    func activate(_ s: SceneLayout) {
        guard let client, !isLive(s) else { return }
        message = nil
        let needsMac = s.mainIsMac || s.pip.enabled
        if needsMac && client.macCamera == nil {
            guard let cams = macCameras, cams.openDefault() else {
                message = "«\(s.name)» necesita una cámara de la Mac y no hay ninguna"
                return
            }
            // The fade starts now from the current picture; it plays when the camera delivers.
            if transition == .fade { client.pipeline.beginTransition(ms: Self.fadeMs) }
            pending = s
            pendingSince = Date()
            return
        }
        apply(s)
    }

    private func apply(_ s: SceneLayout) {
        guard let client else { return }
        if transition == .fade { client.pipeline.beginTransition(ms: Self.fadeMs) }
        client.pip = s.pip
        client.setMain(mac: s.mainIsMac)
    }

    /// Saves what is on screen as a new scene.
    func saveCurrent(name: String) {
        guard let client else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        scenes.append(SceneLayout(name: n.isEmpty ? "Escena \(scenes.count + 1)" : n, mainIsMac: client.mainIsMac, pip: client.pip))
    }

    func updateWithCurrent(_ s: SceneLayout) {
        guard let client, let i = scenes.firstIndex(where: { $0.id == s.id }) else { return }
        scenes[i].mainIsMac = client.mainIsMac
        scenes[i].pip = client.pip
    }

    func delete(_ s: SceneLayout) { scenes.removeAll { $0.id == s.id } }

    private func save() {
        d.set(try? JSONEncoder().encode(scenes), forKey: "pv.scenes")
    }
}
#endif
