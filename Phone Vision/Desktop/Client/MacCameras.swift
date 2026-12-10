#if os(macOS)
import Foundation
import Combine
import AVFoundation

/// The Mac's own cameras as a picture source (list, permission, start/stop, hot-plug).
@MainActor
final class MacCameras: ObservableObject {
    @Published private(set) var devices: [MacCameraDevice] = []
    @Published private(set) var activeID: String?
    @Published private(set) var startingID: String?
    @Published var error: String?
    /// macOS video effects (Control Center) applied to the open camera, e.g. «Luz de estudio».
    /// Apps can only read them; the user turns them off in the system panel.
    @Published private(set) var systemEffects: [String] = []

    weak var client: PhoneClient?
    private let capture = MacCameraCapture()
    private let queue = DispatchQueue(label: "pv-mac-camera-control")
    private var bag: Set<AnyCancellable> = []
    private var effectsTimer: Timer?

    init() {
        refresh()
        let center = NotificationCenter.default
        Publishers.Merge(center.publisher(for: AVCaptureDevice.wasConnectedNotification),
                         center.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.devicesChanged() }
            .store(in: &bag)
    }

    func refresh() { devices = MacCameraDevice.all() }

    private func devicesChanged() {
        refresh()
        if let id = activeID, !devices.contains(where: { $0.id == id }) {
            stop()
            error = String(localized: "La cámara se desconectó: vuelve la imagen del iPhone")
        }
    }

    /// `makeMain`: show it as the main picture (false when it is opened for the window).
    func use(_ d: MacCameraDevice, makeMain: Bool = true) {
        guard startingID == nil, activeID != d.id else { return }
        error = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
                Task { @MainActor [weak self] in
                    if ok { self?.use(d, makeMain: makeMain) } else { self?.error = Self.deniedText }
                }
            }
            return
        default:
            error = Self.deniedText
            return
        }
        guard let pipeline = client?.pipeline else { return }
        startingID = d.id
        let capture = capture
        capture.onFrame = { pb, us in pipeline.macFrame(pb, captureUs: us) }
        queue.async { [weak self] in
            let result = Result { try capture.start(deviceID: d.id) }
            let dims = capture.dimensions, fps = capture.fps
            Task { @MainActor [weak self] in
                guard let self else { return }
                startingID = nil
                switch result {
                case .success:
                    activeID = d.id
                    UserDefaults.standard.set(d.id, forKey: "pv.macCamera.last")
                    watchSystemEffects()
                    client?.macCameraOpened(MacCameraInfo(id: d.id, name: d.name, width: dims.width, height: dims.height, fps: fps), makeMain: makeMain)
                case .failure(let e):
                    error = e.localizedDescription
                }
            }
        }
    }

    /// For scenes: the last Mac camera used, else the built-in one, else the first. False when
    /// the Mac has no camera.
    @discardableResult
    func openDefault(makeMain: Bool = true) -> Bool {
        refresh()
        let last = UserDefaults.standard.string(forKey: "pv.macCamera.last")
        guard let d = devices.first(where: { $0.id == last })
                ?? devices.first(where: { $0.kind == "Integrada" }) ?? devices.first else { return false }
        if activeID == d.id { return true }
        use(d, makeMain: makeMain)
        return true
    }

    /// Back to the iPhone's picture; the Mac camera is closed.
    func stop() {
        client?.macCameraClosed()
        activeID = nil
        effectsTimer?.invalidate()
        effectsTimer = nil
        systemEffects = []
        let capture = capture
        queue.async { capture.stop() }
    }

    /// Opens macOS's video effects panel (Portrait, Studio Light, background…): the only way the
    /// system offers to turn them off.
    func openSystemVideoEffects() {
        AVCaptureDevice.showSystemUserInterface(.videoEffects)
    }

    /// The effects can change at any time from Control Center: poll them while a camera is open.
    private func watchSystemEffects() {
        effectsTimer?.invalidate()
        refreshSystemEffects()
        effectsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshSystemEffects() }
        }
    }

    private func refreshSystemEffects() {
        guard let id = activeID, let d = AVCaptureDevice(uniqueID: id) else { systemEffects = []; return }
        var list: [String] = []
        if d.isStudioLightActive { list.append(String(localized: "Luz de estudio")) }
        if d.isPortraitEffectActive { list.append(String(localized: "Retrato")) }
        if d.isBackgroundReplacementActive { list.append(String(localized: "Fondo")) }
        if d.isCenterStageActive { list.append(String(localized: "Encuadre centrado")) }
        if list != systemEffects {
            systemEffects = list
            Log.info("macOS video effects on \(d.localizedName): \(list.isEmpty ? "none" : list.joined(separator: ", "))")
        }
    }

    private static let deniedText = String(localized: "PhoneVision no tiene permiso para la cámara: actívalo en Ajustes del Sistema → Privacidad y seguridad → Cámara")
}
#endif
