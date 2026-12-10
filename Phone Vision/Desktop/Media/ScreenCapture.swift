#if os(macOS)
import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo

/// Captures a display, a window or an application with ScreenCaptureKit and hands frames to
/// `onFrame` at a steady rate.
///
/// ScreenCaptureKit only delivers a frame when something on screen changes. A still screen
/// would then freeze everything that is driven by the main picture (the camera window over it,
/// the virtual webcam, the recording), so the latest frame is re-sent on a timer at `fps`.
final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "pv-screen", qos: .userInteractive)
    private let lock = NSLock()
    private var stream: SCStream?
    private var latest: CVPixelBuffer?
    private var timer: DispatchSourceTimer?
    private var frameHandler: ((CVPixelBuffer, Int64) -> Void)?
    private var stopHandler: ((String) -> Void)?
    private var audioHandler: ((CMSampleBuffer, Int64) -> Void)?
    private let audioQueue = DispatchQueue(label: "pv-screen-audio", qos: .userInitiated)
    private(set) var deliveredFrames: Int64 = 0

    /// Frame (BGRA) and the time it is handed over (this Mac's monotonic clock).
    var onFrame: ((CVPixelBuffer, Int64) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return frameHandler }
        set { lock.lock(); frameHandler = newValue; lock.unlock() }
    }

    /// The capture ended on its own (window closed, app quit, display unplugged, permission
    /// revoked…), with a reason for the user.
    var onStopped: ((String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return stopHandler }
        set { lock.lock(); stopHandler = newValue; lock.unlock() }
    }

    /// The captured content's audio (when the configuration asks for it), host clock.
    var onAudio: ((CMSampleBuffer, Int64) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return audioHandler }
        set { lock.lock(); audioHandler = newValue; lock.unlock() }
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return stream != nil }

    func start(filter: SCContentFilter, configuration: SCStreamConfiguration, fps: Int) async throws {
        await stop()
        let s = SCStream(filter: filter, configuration: configuration, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await s.startCapture()
        lock.withLock {
            stream = s
            deliveredFrames = 0
        }
        startTimer(fps: fps)
    }

    /// Changes what is captured or how without stopping (no black frame, no permission prompt).
    func update(filter: SCContentFilter, configuration: SCStreamConfiguration, fps: Int) async throws {
        let s = lock.withLock { stream }
        guard let s else { throw TransportError(String(localized: "La captura no está en marcha")) }
        try await s.updateContentFilter(filter)
        try await s.updateConfiguration(configuration)
        lock.withLock { latest = nil }
        startTimer(fps: fps)
    }

    /// Changes only how it is captured (region, size, fps, cursor…), same content.
    func updateConfiguration(_ configuration: SCStreamConfiguration, fps: Int) async throws {
        let s = lock.withLock { stream }
        guard let s else { throw TransportError(String(localized: "La captura no está en marcha")) }
        try await s.updateConfiguration(configuration)
        startTimer(fps: fps)
    }

    func stop() async {
        let s = lock.withLock {
            let s = stream
            stream = nil
            latest = nil
            timer?.cancel()
            timer = nil
            return s
        }
        if let s { try? await s.stopCapture() }
    }

    private func startTimer(fps: Int) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / Double(max(fps, 1))
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.emit() }
        lock.lock()
        timer?.cancel()
        timer = t
        lock.unlock()
        t.resume()
    }

    private func emit() {
        lock.lock()
        let pb = latest
        let handler = frameHandler
        if pb != nil { deliveredFrames += 1 }
        lock.unlock()
        if let pb { handler?(pb, monotonicTimeUs()) }
    }

    // MARK: SCStreamOutput / SCStreamDelegate

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            guard sb.isValid else { return }
            lock.lock(); let h = audioHandler; lock.unlock()
            h?(sb, CMSampleBufferGetPresentationTimeStamp(sb).safeMicroseconds)
            return
        }
        guard type == .screen, sb.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        switch status {
        case .complete:
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            lock.lock(); latest = pb; lock.unlock()
        case .stopped:
            ended(Self.stoppedText)
        default:
            break   // idle (nothing changed), blank, suspended: keep the last picture
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        ended(Self.describe(error))
    }

    private func ended(_ reason: String) {
        lock.lock()
        guard stream != nil else { lock.unlock(); return }
        stream = nil
        latest = nil
        timer?.cancel()
        timer = nil
        let handler = stopHandler
        lock.unlock()
        handler?(reason)
    }

    /// Reasons ScreenSource recognises to name what went away (window, app, display).
    static let stoppedText = String(localized: "La captura se detuvo")
    static let goneText = String(localized: "Ya no existe lo que se estaba capturando")

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, let code = SCStreamError.Code(rawValue: ns.code) {
            switch code {
            case .userDeclined: return String(localized: "Falta el permiso de grabación de pantalla")
            case .noWindowList, .noCaptureSource: return goneText
            case .attemptToStopStreamState, .userStopped: return stoppedText
            default: break
            }
        }
        return error.localizedDescription
    }
}
#endif
