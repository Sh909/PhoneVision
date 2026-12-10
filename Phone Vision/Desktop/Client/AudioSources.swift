#if os(macOS)
import Foundation
import Combine
import AVFoundation

enum AudioSourceKind: String, CaseIterable, Identifiable, Codable, Hashable {
    case phone = "iPhone", mac = "Mac", none = "Ninguno"
    var id: String { rawValue }
}

/// Which audio goes into the Mac recordings: the iPhone's microphone, a Mac microphone, or none,
/// plus (optionally) the screen capture's audio, mixed with the Mac microphone or on its own.
/// Independent of the scenes (like a live-production app's audio).
@MainActor
final class AudioSources: ObservableObject {
    @Published var source: AudioSourceKind { didSet { if source != oldValue { d.set(source.rawValue, forKey: "pv.audio.source"); apply() } } }
    @Published var micID: String? { didSet { if micID != oldValue { d.set(micID, forKey: "pv.audio.mic"); apply(restart: true) } } }
    @Published private(set) var devices: [MacMicDevice] = []
    @Published private(set) var running = false
    @Published var error: String?
    /// Volume of the screen audio in the mix (0…1.5).
    @Published var screenVolume: Float { didSet { d.set(screenVolume, forKey: "pv.audio.screenVolume"); updateMixer() } }
    /// The screen audio is going into the recordings now.
    @Published private(set) var screenAudioActive = false
    /// Microphone filters (gain, high-pass, gate, compressor, limiter).
    @Published var filters: AudioFilterSettings {
        didSet {
            guard filters != oldValue else { return }
            d.set(try? JSONEncoder().encode(filters), forKey: "pv.audio.filters")
            mixer.setFilters(filters)
            if filters.enabled != oldValue.enabled { updateMixer() }
        }
    }

    /// The microphone is muted (recordings, live stream and virtual microphone); the screen
    /// audio keeps going. Not saved: every session starts unmuted.
    @Published var micMuted = false { didSet { if micMuted != oldValue { updateMixer() } } }
    /// Microphone volume in the mix (0…1.5), the mixer strip's fader.
    @Published var micVolume: Float { didSet { if micVolume != oldValue { d.set(micVolume, forKey: "pv.audio.micVolume"); updateMixer() } } }
    /// The screen audio is muted (not saved).
    @Published var screenMuted = false { didSet { if screenMuted != oldValue { updateMixer() } } }

    /// The virtual microphone is on: there must be a mix even without screen audio (the
    /// iPhone's microphone is then decoded and mixed too).
    var virtualMicOn = false { didSet { if virtualMicOn != oldValue { updateMixer() } } }

    weak var client: PhoneClient?
    weak var screen: ScreenSource?
    let mixer = AudioMixer()
    private let capture = MacMicCapture()
    private let queue = DispatchQueue(label: "pv-mac-mic-control")
    private let d = UserDefaults.standard
    private var bag: Set<AnyCancellable> = []

    /// Input level of the Mac microphone (dBFS), for the meter.
    var level: Float { capture.level }

    init() {
        source = AudioSourceKind(rawValue: d.string(forKey: "pv.audio.source") ?? "") ?? .phone
        micID = d.string(forKey: "pv.audio.mic")
        screenVolume = d.object(forKey: "pv.audio.screenVolume") as? Float ?? 1
        micVolume = d.object(forKey: "pv.audio.micVolume") as? Float ?? 1
        filters = d.data(forKey: "pv.audio.filters").flatMap { try? JSONDecoder().decode(AudioFilterSettings.self, from: $0) } ?? AudioFilterSettings()
        devices = MacMicDevice.all()
        let center = NotificationCenter.default
        Publishers.Merge(center.publisher(for: AVCaptureDevice.wasConnectedNotification),
                         center.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.devicesChanged() }
            .store(in: &bag)
    }

    /// Re-reads the saved audio settings (a profile was switched).
    func reload() {
        source = AudioSourceKind(rawValue: d.string(forKey: "pv.audio.source") ?? "") ?? .phone
        micID = d.string(forKey: "pv.audio.mic")
        screenVolume = d.object(forKey: "pv.audio.screenVolume") as? Float ?? 1
        micVolume = d.object(forKey: "pv.audio.micVolume") as? Float ?? 1
        filters = d.data(forKey: "pv.audio.filters").flatMap { try? JSONDecoder().decode(AudioFilterSettings.self, from: $0) } ?? AudioFilterSettings()
    }

    func attach(client: PhoneClient, screen: ScreenSource) {
        self.client = client
        self.screen = screen
        let pipeline = client.pipeline
        let mixer = mixer
        mixer.setFilters(filters)
        mixer.onPacket = { pipeline.macAudio($0) }
        capture.onPCM = { sb, us in mixer.push(.mic, sb, hostUs: us) }
        screen.capture.onAudio = { sb, us in mixer.push(.app, sb, hostUs: us) }
        Publishers.Merge3(screen.$running.map { _ in () }, screen.$settings.map { _ in () },
                          client.$audio.map(\.active).removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateMixer() }
            .store(in: &bag)
        apply()
    }

    /// Screen audio level (dBFS), for the meter.
    var screenLevel: Float { mixer.appLevelDb }

    /// Feeds the mixer what is on: the microphone (the Mac's, or the iPhone's while it sends
    /// audio) and the screen audio. Without screen audio the iPhone's microphone is recorded
    /// as it arrives (no re-encoding), as before.
    private func updateMixer() {
        guard let client else { return }
        let screenOn = screen.map { $0.running && $0.settings.audio } == true
        // The iPhone's microphone always goes through the mixer (meter, volume, mute, filters,
        // screen audio and the virtual microphone work the same as with the Mac's); its AAC is
        // decoded and encoded again.
        let phoneMix = source == .phone && client.audio.active
        // With the iPhone chosen but silent, the screen audio alone is not recorded either
        // (the recording follows the iPhone's audio switch).
        let appOn = screenOn && (source != .phone || phoneMix)
        mixer.configure(mic: (source == .mac && running) || phoneMix, app: appOn,
                        micGain: micMuted ? 0 : micVolume, appGain: screenMuted ? 0 : screenVolume)
        client.pipeline.phoneMixer = phoneMix ? mixer : nil
        // The mixer's output is what gets recorded, streamed and kept for the replay, the
        // iPhone's microphone included (alone it used to be dropped here: silent clips).
        let mixing = (source == .mac && running) || appOn || phoneMix
        client.pipeline.macAudioOn = mixing
        client.macMicRunning = mixing
        if screenAudioActive != appOn { screenAudioActive = appOn }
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
        updateMixer()
        guard source == .mac else { stopMic(); return }
        if running && !restart { return }
        guard let mic = selected else { error = String(localized: "No hay ningún micrófono en la Mac"); stopMic(); return }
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
                updateMixer()
            }
        }
    }

    private func stopMic() {
        running = false
        updateMixer()
        let capture = capture
        queue.async { capture.stop() }
    }

    private static let deniedText = String(localized: "PhoneVision no tiene permiso para el micrófono: actívalo en Ajustes del Sistema → Privacidad y seguridad → Micrófono")
}
#endif
