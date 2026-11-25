#if os(macOS)
import Foundation
import Combine
import AVFoundation

enum AudioSourceKind: String, CaseIterable, Identifiable, Codable, Hashable {
    case phone = "iPhone", mac = "Mac", none = "Ninguno"
    var id: String { rawValue }
}

/// Which audio goes into the Mac recordings: the iPhone's microphone, a Mac microphone, or none.
/// Independent of the scenes (like a live-production app's audio).
@MainActor
final class AudioSources: ObservableObject {
    @Published var source: AudioSourceKind { didSet { if source != oldValue { d.set(source.rawValue, forKey: "pv.audio.source"); apply() } } }
    @Published var micID: String? { didSet { if micID != oldValue { d.set(micID, forKey: "pv.audio.mic"); apply(restart: true) } } }
    @Published private(set) var devices: [MacMicDevice] = []
    @Published private(set) var running = false
    @Published var error: String?

    weak var client: PhoneClient?
    private let capture = MacMicCapture()
    private let queue = DispatchQueue(label: "pv-mac-mic-control")
    private let d = UserDefaults.standard
    private var bag: Set<AnyCancellable> = []

    /// Input level of the Mac microphone (dBFS), for the meter.
    var level: Float { capture.level }

    init() {
        source = AudioSourceKind(rawValue: d.string(forKey: "pv.audio.source") ?? "") ?? .phone
        micID = d.string(forKey: "pv.audio.mic")
        devices = MacMicDevice.all()
        let center = NotificationCenter.default
        Publishers.Merge(center.publisher(for: AVCaptureDevice.wasConnectedNotification),
                         center.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.devicesChanged() }
            .store(in: &bag)
    }

    func attach(client: PhoneClient) {
        self.client = client
        let pipeline = client.pipeline
        capture.onPacket = { pipeline.macAudio($0) }
        apply()
    }

    /// The microphone in use: the chosen one if it is connected, else the first.
    var selected: MacMicDevice? { devices.first { $0.id == micID } ?? devices.first }

    private func devicesChanged() {
        devices = MacMicDevice.all()
        if source == .mac { apply(restart: !devices.contains { $0.id == micID }) }
    }

    private func apply(restart: Bool = false) {
        guard let client else { return }
        client.audioSource = source
        client.pipeline.audioSource = source
        guard source == .mac else { stopMic(); return }
        if running && !restart { return }
        guard let mic = selected else { error = "No hay ningún micrófono en la Mac"; stopMic(); return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] ok in
                Task { @MainActor [weak self] in
                    if ok { self?.apply(restart: true) } else { self?.error = Self.deniedText }
                }
            }
            return
        default:
            error = Self.deniedText
            return
        }
        error = nil
        let capture = capture
        queue.async { [weak self] in
            let result = Result { try capture.start(deviceID: mic.id) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success: running = true
                case .failure(let e): running = false; error = e.localizedDescription
                }
                client.macMicRunning = running
            }
        }
    }

    private func stopMic() {
        running = false
        client?.macMicRunning = false
        let capture = capture
        queue.async { capture.stop() }
    }

    private static let deniedText = "PhoneVision no tiene permiso para el micrófono: actívalo en Ajustes del Sistema → Privacidad y seguridad → Micrófono"
}
#endif
