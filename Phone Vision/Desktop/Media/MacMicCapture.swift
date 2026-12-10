#if os(macOS)
import Foundation
import AVFoundation

/// A microphone of this Mac (built-in, USB, AirPods, an audio interface…).
struct MacMicDevice: Identifiable, Hashable {
    let id: String
    let name: String

    /// The system's default microphone first. Private aggregate devices (Core Audio creates one
    /// for our own playback engine, "CADefaultDeviceAggregate-…") are not microphones.
    static func all() -> [MacMicDevice] {
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        return AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
            .filter { !$0.localizedName.hasPrefix("CADefaultDeviceAggregate") && !$0.uniqueID.hasPrefix("CADefaultDeviceAggregate") }
            .sorted { a, b in a.uniqueID == defaultID && b.uniqueID != defaultID }
            .map { MacMicDevice(id: $0.uniqueID, name: $0.localizedName) }
    }
}

/// Captures one Mac microphone and hands its PCM buffers, with capture times on this Mac's
/// host clock, to `onPCM` (the mixer encodes them). Also reports the input level.
final class MacMicCapture: NSObject, @unchecked Sendable, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "pv-mac-mic", qos: .userInitiated)
    private let lock = NSLock()
    private var running = false
    private var handler: ((CMSampleBuffer, Int64) -> Void)?
    private var levelDb: Float = -160

    /// PCM buffer and the host time (µs) of its first sample.
    var onPCM: ((CMSampleBuffer, Int64) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return handler }
        set { lock.lock(); handler = newValue; lock.unlock() }
    }

    /// Average input level, dBFS (about -60 silence … 0 maximum).
    var level: Float { lock.lock(); defer { lock.unlock() }; return levelDb }
    var isRunning: Bool { session.isRunning }

    /// Blocks while the microphone opens (call off the main thread).
    func start(deviceID id: String) throws {
        stop()
        guard let device = AVCaptureDevice(uniqueID: id) else { throw TransportError(String(localized: "El micrófono ya no está conectado")) }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            throw TransportError(String(localized: "No se pudo abrir \(device.localizedName): \(error.localizedDescription)"))
        }
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw TransportError(String(localized: "No se pudo usar \(device.localizedName)"))
        }
        session.addInput(input)
        if session.outputs.isEmpty {
            output.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(output) { session.addOutput(output) }
        }
        session.commitConfiguration()
        lock.lock(); running = true; levelDb = -160; lock.unlock()
        session.startRunning()
        Log.info("Mac microphone \(device.localizedName)")
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
        lock.lock(); running = false; levelDb = -160; lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        let deliver = running ? handler : nil
        if let ch = connection.audioChannels.first { levelDb = ch.averagePowerLevel }
        lock.unlock()
        // The session clock can be the audio device's (it drifts from the host clock).
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var host = pts
        if let clock = session.synchronizationClock, clock !== CMClockGetHostTimeClock() {
            let converted = CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock())
            if converted.isNumeric { host = converted }
        }
        deliver?(sampleBuffer, host.safeMicroseconds)
    }
}
#endif
