#if os(macOS)
import Foundation
import Combine

/// Studio mode, like a live-production app: scenes are prepared in a "Vista previa" that only
/// the operator sees, then sent to the "Programa" (what is recorded, streamed and on the
/// webcam) with the transition button (or ⌃⌥⌘T from any app).
@MainActor
final class StudioMode: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "pv.studioMode")
            enabled ? start() : stop()
        }
    }
    /// The scene in the preview.
    @Published private(set) var previewID: UUID?
    /// The preview's main source has no picture yet.
    @Published private(set) var waitingFor: SourceKind?

    weak var model: DesktopModel?
    private(set) var renderer: StudioPreviewRenderer?
    private var bag: Set<AnyCancellable> = []

    init() {
        enabled = UserDefaults.standard.bool(forKey: "pv.studioMode")
    }

    func attach(_ model: DesktopModel) {
        self.model = model
        let r = StudioPreviewRenderer(pipeline: model.client.pipeline)
        r.onWaiting = { [weak self] k in Task { @MainActor [weak self] in self?.waitingFor = k } }
        renderer = r
        // The preview follows edits to its scene, the images and the camera box sources.
        Publishers.Merge4(model.scenes.$scenes.map { _ in () }, model.images.$items.map { _ in () },
                          model.client.$macCamera.map { _ in () }, model.client.$screen.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateLayout() }
            .store(in: &bag)
        if enabled { start() }
    }

    var previewScene: SceneLayout? { model?.scenes.scenes.first { $0.id == previewID } }

    private func start() {
        guard let m = model else { return }
        // The preview starts with what is on air.
        if previewID == nil || previewScene == nil { previewID = m.scenes.currentSceneID() ?? m.scenes.scenes.first?.id }
        renderer?.start()
        // Opens what the preview scene needs (Mac camera, screen) and draws it.
        if let s = previewScene { setPreview(s) } else { updateLayout() }
    }

    private func stop() {
        renderer?.stop()
        renderer?.set(nil)
    }

    /// Puts a scene in the preview (opening the Mac camera or the screen capture it needs,
    /// without changing what is on air).
    func setPreview(_ s: SceneLayout) {
        guard let m = model else { return }
        previewID = s.id
        let client = m.client
        var needed = [s.mainSource]
        if let o = client.overlay(main: s.mainSource, pip: s.pip) { needed.append(o) }
        for k in needed where !client.isAvailable(k) {
            switch k {
            case .mac: m.macCameras.openDefault(makeMain: false)
            case .screen: Task { await m.screenSource.ensureRunning(makeMain: false) }
            case .phone: break
            }
        }
        updateLayout()
    }

    /// Sends the preview to air with the chosen transition (cut or fade).
    func transition() {
        guard enabled, let m = model, let s = previewScene else { return }
        m.scenes.activate(s)
    }

    private func updateLayout() {
        guard enabled, let m = model, let s = previewScene else { renderer?.set(nil); return }
        let overlay = m.client.overlay(main: s.mainSource, pip: s.pip)
        renderer?.set(.init(main: s.mainSource, overlay: overlay, pip: s.pip, images: m.images.layers(forScene: s.id)))
    }
}
#endif
