#if os(macOS)
import Foundation
import Combine
import SystemExtensions
import CoreMediaIO
import CoreMedia
import CoreVideo
import VideoToolbox

/// Installs the "PhoneVision Camera" system extension and feeds it the phone video.
///
/// The extension (CameraExtension target) publishes a source stream that other apps use and a
/// sink stream that this app fills through the CoreMediaIO client API. Frames are rotated
/// upright and letterboxed to 1920×1080 NV12 on the GPU (VideoToolbox) before being queued.
@MainActor
final class VirtualCameraController: NSObject, ObservableObject {
    enum InstallState: Equatable {
        case unknown, installing, needsApproval, installed, failed(String)
    }

    static let extensionId = "com.angelfernandez.phonevision.CameraExtension"

    @Published private(set) var install: InstallState = .unknown
    @Published private(set) var connected = false
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "pv.vcam.enabled")
            updateFeeder()
        }
    }

    let feeder = VirtualCameraFeeder()
    private var retryTimer: Timer?

    override init() {
        enabled = UserDefaults.standard.bool(forKey: "pv.vcam.enabled")
        super.init()
    }

    /// Called at launch: if the device already exists the extension is installed.
    func start() {
        if VirtualCameraFeeder.findDevice() != nil { install = .installed }
        let env = ProcessInfo.processInfo.environment
        if env["PHONEVISION_INSTALL_VCAM"] == "1" { installExtension() }
        if env["PHONEVISION_VCAM"] == "1" { enabled = true }
        updateFeeder()
    }

    var isInApplications: Bool { Bundle.main.bundlePath.hasPrefix("/Applications/") }

    /// Asks macOS to install (or update) the extension; the user approves it in System Settings.
    func installExtension() {
        install = .installing
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.extensionId, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func uninstallExtension() {
        let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: Self.extensionId, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
        enabled = false
    }

    private func updateFeeder() {
        retryTimer?.invalidate()
        retryTimer = nil
        guard enabled else {
            feeder.stop()
            connected = false
            return
        }
        connectFeeder()
        // The device appears a moment after the extension is approved/started: keep trying.
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.enabled else { return }
                if !self.feeder.isRunning { self.connectFeeder() }
                self.connected = self.feeder.isRunning
            }
        }
    }

    private func connectFeeder() {
        do {
            try feeder.start()
            connected = true
            install = .installed
        } catch {
            connected = false
            Log.info("Virtual camera not ready: \(error.localizedDescription)")
        }
    }
}

extension VirtualCameraController: OSSystemExtensionRequestDelegate {
    nonisolated func request(_ request: OSSystemExtensionRequest,
                             actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in self.install = .needsApproval }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            self.install = .installed
            self.updateFeeder()
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let ns = error as NSError
        var text = ns.localizedDescription
        if ns.domain == OSSystemExtensionErrorDomain, ns.code == OSSystemExtensionError.unsupportedParentBundleLocation.rawValue {
            text = String(localized: "Mueve PhoneVision a la carpeta Aplicaciones y vuelve a intentarlo.")
        }
        let message = text
        Task { @MainActor in self.install = .failed(message) }
    }
}

/// CoreMediaIO client side: finds the PhoneVision device, starts its sink stream and queues frames.
final class VirtualCameraFeeder: @unchecked Sendable {
    static let deviceUID = "4E9E3C56-2D1B-4F2A-9C3E-5056564341ED"

    private let lock = NSLock()
    private var device: CMIOObjectID = 0
    private var sink: CMIOStreamID = 0
    private var queue: CMSimpleQueue?
    private let work = DispatchQueue(label: "pv-vcam-feed", qos: .userInteractive)
    private var busy = false
    private var rotation: VTPixelRotationSession?
    private var transfer: VTPixelTransferSession?
    private var rotatedPool: CVPixelBufferPool?
    private var rotatedKey = ""
    private var outPool: CVPixelBufferPool?
    private(set) var framesSent: Int64 = 0
    private(set) var lastError: String?

    static let width = 1920, height = 1080

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return queue != nil }

    init() {
        // Let this process see virtual (DAL) devices published by camera extensions.
        var prop = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
                                             mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                             mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &prop, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transfer)
        if let t = transfer { VTSessionSetProperty(t, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox) }
        VTPixelRotationSessionCreate(kCFAllocatorDefault, &rotation)
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: Self.width, kCVPixelBufferHeightKey: Self.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &outPool)
    }

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func objects(_ object: CMIOObjectID, _ selector: Int) -> [CMIOObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &ids) == noErr else { return [] }
        return ids
    }

    private static func string(_ object: CMIOObjectID, _ selector: Int) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func uint32(_ object: CMIOObjectID, _ selector: Int) -> UInt32? {
        var addr = address(selector)
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr else { return nil }
        return value
    }

    static func findDevice() -> CMIOObjectID? {
        objects(CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices)
            .first { string($0, kCMIODevicePropertyDeviceUID) == deviceUID }
    }

    func start() throws {
        lock.lock()
        let running = queue != nil
        lock.unlock()
        if running { return }
        guard let dev = Self.findDevice() else {
            lastError = "no device"
            throw TransportError(String(localized: "La cámara virtual no está instalada o todavía no se activó"))
        }
        // CoreMediaIO directions are from the computer's point of view: the camera's source stream
        // is an input (1); the sink, which receives our frames, is an output (0).
        let streams = Self.objects(dev, kCMIODevicePropertyStreams)
        guard streams.count >= 2 else { throw TransportError(String(localized: "La cámara virtual no tiene stream de entrada")) }
        let sinkId = streams.first { Self.uint32($0, kCMIOStreamPropertyDirection) == 0 } ?? streams[1]
        var q: Unmanaged<CMSimpleQueue>?
        let status = CMIOStreamCopyBufferQueue(sinkId, { _, _, _ in }, nil, &q)
        guard status == noErr, let q else { lastError = "queue \(status)"; throw TransportError("No se pudo abrir la cámara virtual (\(status))") }
        let startStatus = CMIODeviceStartStream(dev, sinkId)
        guard startStatus == noErr else {
            lastError = "start \(startStatus)"
            throw TransportError(String(localized: "No se pudo iniciar la cámara virtual (\(startStatus))"))
        }
        lock.lock()
        device = dev
        sink = sinkId
        queue = q.takeUnretainedValue()
        lock.unlock()
        Log.info("Virtual camera sink started")
    }

    func stop() {
        lock.lock()
        let dev = device, s = sink, running = queue != nil
        queue = nil
        lock.unlock()
        if running { CMIODeviceStopStream(dev, s) }
    }

    /// A decoded frame (any size, rotated by `rotation` clockwise to be upright). Drops frames
    /// while the previous one is still being converted, so it never adds latency.
    func push(_ pb: CVPixelBuffer, rotation degrees: Int) {
        lock.lock()
        guard let q = queue, !busy else { lock.unlock(); return }
        busy = true
        lock.unlock()
        work.async { [self] in
            defer { lock.lock(); busy = false; lock.unlock() }
            guard CMSimpleQueueGetCount(q) < CMSimpleQueueGetCapacity(q) else { lastError = "queue full \(CMSimpleQueueGetCount(q))/\(CMSimpleQueueGetCapacity(q))"; return }
            guard let upright = rotate(pb, degrees) else { lastError = "rotate"; return }
            guard let out = letterbox(upright) else { lastError = "scale"; return }
            guard let sb = Self.sinkSampleBuffer(out) else { lastError = "sbuf"; return }
            if CMSimpleQueueEnqueue(q, element: Unmanaged.passRetained(sb).toOpaque()) == noErr {
                framesSent += 1
            } else {
                Unmanaged.passUnretained(sb).release()
            }
        }
    }

    private func rotate(_ pb: CVPixelBuffer, _ degrees: Int) -> CVPixelBuffer? {
        let rot = ((degrees % 360) + 360) % 360
        guard rot != 0, let rotation else { return pb }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let (ow, oh) = rot == 180 ? (w, h) : (h, w)
        let key = "\(ow)x\(oh)x\(rot)"
        if key != rotatedKey {
            let angle: CFString = rot == 90 ? kVTRotation_CW90 : (rot == 180 ? kVTRotation_180 : kVTRotation_CCW90)
            VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_Rotation, value: angle)
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: CVPixelBufferGetPixelFormatType(pb),
                kCVPixelBufferWidthKey: ow, kCVPixelBufferHeightKey: oh,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            rotatedPool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &rotatedPool)
            rotatedKey = key
        }
        guard let rotatedPool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, rotatedPool, &out)
        guard let out, VTPixelRotationSessionRotateImage(rotation, pb, out) == noErr else { return nil }
        return out
    }

    /// Plain sample buffer (host-time PTS, 1/30 s, no attachments): what the sink can deserialize.
    private static func sinkSampleBuffer(_ pb: CVPixelBuffer) -> CMSampleBuffer? {
        var fd: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                           formatDescriptionOut: &fd) == noErr, let fd else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, dataReady: true, makeDataReadyCallback: nil,
                                           refcon: nil, formatDescription: fd, sampleTiming: &timing, sampleBufferOut: &sb)
        return sb
    }

    /// Always copies into our own IOSurface pool (1920×1080 NV12, letterboxed): the decoder's
    /// buffers carry attachments the sink cannot deserialize.
    private func letterbox(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        guard let transfer, let outPool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, outPool, &out)
        guard let out else { return nil }
        // Black bars (video-range NV12) before the letterboxed copy.
        CVPixelBufferLockBaseAddress(out, [])
        if let y = CVPixelBufferGetBaseAddressOfPlane(out, 0), let uv = CVPixelBufferGetBaseAddressOfPlane(out, 1) {
            memset(y, 16, CVPixelBufferGetBytesPerRowOfPlane(out, 0) * CVPixelBufferGetHeightOfPlane(out, 0))
            memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(out, 1) * CVPixelBufferGetHeightOfPlane(out, 1))
        }
        CVPixelBufferUnlockBaseAddress(out, [])
        guard VTPixelTransferSessionTransferImage(transfer, from: pb, to: out) == noErr else { return nil }
        return out
    }
}
#endif
