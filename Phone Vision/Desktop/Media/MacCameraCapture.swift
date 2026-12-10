#if os(macOS)
import Foundation
import AVFoundation
import CoreVideo

/// A camera attached to the Mac: built-in FaceTime camera, USB webcams, Continuity Camera,
/// Desk View. Our own virtual webcam is never listed (it would loop back into itself).
struct MacCameraDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let kind: String

    static func all() -> [MacCameraDevice] {
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
            .filter { !$0.localizedName.localizedCaseInsensitiveContains("PhoneVision") && !$0.isSuspended }
            .map { d in
                let kind: String
                switch d.deviceType {
                case .builtInWideAngleCamera: kind = "Integrada"
                case .continuityCamera: kind = "Cámara de Continuidad"
                case .deskViewCamera: kind = "Vista de escritorio"
                default: kind = "USB / externa"
                }
                return MacCameraDevice(id: d.uniqueID, name: d.localizedName, kind: kind)
            }
    }
}

/// Captures one Mac camera and hands each frame (with its capture time on this Mac's clock)
/// to `onFrame`. Opens the camera once per `start`; nothing reopens it in a loop.
final class MacCameraCapture: NSObject, @unchecked Sendable, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "pv-mac-camera", qos: .userInteractive)
    private let lock = NSLock()
    private var frameHandler: ((CVPixelBuffer, Int64) -> Void)?
    private(set) var deviceID: String?
    private(set) var dimensions: (width: Int, height: Int) = (0, 0)
    private(set) var fps: Int = 30

    var onFrame: ((CVPixelBuffer, Int64) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return frameHandler }
        set { lock.lock(); frameHandler = newValue; lock.unlock() }
    }

    var isRunning: Bool { session.isRunning }

    /// Blocks while the camera opens (call off the main thread). Prefers 1080p at 30 fps.
    func start(deviceID id: String) throws {
        stop()
        guard let device = AVCaptureDevice(uniqueID: id) else { throw TransportError(String(localized: "La cámara ya no está conectada")) }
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
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            output.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(output) { session.addOutput(output) }
        }
        if session.canSetSessionPreset(.hd1920x1080) && device.supportsSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else {
            session.sessionPreset = .high
        }
        session.commitConfiguration()
        // 30 fps when the format allows it (the default may be lower in dim light on some webcams).
        if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && 30 <= $0.maxFrameRate }),
           (try? device.lockForConfiguration()) != nil {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            device.unlockForConfiguration()
        }
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        lock.lock()
        dimensions = (Int(dims.width), Int(dims.height))
        let maxRate = device.activeFormat.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        fps = Int(min(30, maxRate))
        deviceID = id
        lock.unlock()
        session.startRunning()
        Log.info("Mac camera \(device.localizedName) \(dims.width)x\(dims.height)")
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
        lock.lock(); deviceID = nil; lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Host-clock time, the same clock as `monotonicTimeUs()` here.
        let us = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).safeMicroseconds
        onFrame?(pb, us)
    }
}
#endif
