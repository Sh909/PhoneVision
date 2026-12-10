#if os(iOS)
import Foundation
import AVFoundation
import UIKit
import CoreImage

struct CameraError: Error, LocalizedError {
    let code: ErrorCode
    let message: String
    var errorDescription: String? { message }
}

protocol CameraStreamerOutput: AnyObject {
    func cameraPacket(_ packet: VideoPacket)
    func cameraAudio(_ packet: VideoPacket)
    func cameraState(_ state: CameraState)
    func cameraOverload(measuredFps: Double)
    /// The phone was turned: same stream, new clockwise rotation for an upright image.
    func cameraRotationChanged(_ started: StreamStarted)
    /// The capture session was interrupted (app in background, camera taken by another app…) or resumed.
    func cameraInterruption(_ message: String?, resumed: Bool)
}

/// One selectable camera: a physical lens or a virtual multi-lens device.
struct CameraEntry {
    let device: AVCaptureDevice
    let descriptor: CameraDescriptor
}

/// Camera → hardware encoder pipeline.
///
/// Frames arrive unrotated (sensor orientation); the rotation needed for an upright image is
/// followed live and sent in `StreamStarted.sensor_orientation`.
/// Control methods are called from the session's serial queue; sample buffers arrive on
/// private queues and only touch the pipeline under `pipelineLock`.
final class CameraStreamer: NSObject, @unchecked Sendable {
    weak var output: CameraStreamerOutput?
    let storage = MediaStorage()

    let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "pv-video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "pv-audio", qos: .userInitiated)
    private let stateQueue = DispatchQueue(label: "pv-camera-state")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    /// Dual-camera disparity for the Mac's background effect (only while it asks for it).
    private let depthOutput = AVCaptureDepthDataOutput()
    private let depthQueue = DispatchQueue(label: "pv-depth", qos: .userInitiated)
    private var depthProbed = Set<String>()
    /// Person mask / disparity computed here and sent next to the video.
    let aux = AuxProcessor()
    private var outputsAdded = false
    private var configuredKey = ""
    private var lastRuntimeRestart = Date.distantPast

    /// `device` and `active` are set on the session queue and read on the video, state and
    /// photo queues: behind `stateLock` (a reference or a struct with strings read while it is
    /// being replaced can crash).
    private let stateLock = NSLock()
    private var deviceValue: AVCaptureDevice?
    private var activeValue: StreamStarted?
    private(set) var device: AVCaptureDevice? {
        get { stateLock.withLock { deviceValue } }
        set { stateLock.withLock { deviceValue = newValue } }
    }
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var pendingRotation: DispatchWorkItem?

    private let pipelineLock = NSLock()
    private var encoder: VideoEncoder?
    private var recorderRef: PhoneRecorder?
    private var audioEncoder: AudioEncoder?

    private(set) var rotation = 0
    private(set) var controls = CameraControls()
    private(set) var active: StreamStarted? {
        get { stateLock.withLock { activeValue } }
        set { stateLock.withLock { activeValue = newValue } }
    }
    private var stateTimer: DispatchSourceTimer?
    private var lockedByTap = false
    private var photoDelegates: [Int64: PhotoDelegate] = [:]
    private var photoCounter: Int64 = 0
    private let pattern = TestPattern()
    private var diagFrames = 0
    private let diagNoEncoder = ProcessInfo.processInfo.environment["PV_DIAG_NOENCODER"] == "1"
    private let diagClock = ProcessInfo.processInfo.environment["PV_DIAG_CLOCK"] == "1"

    /// Every ~10 s: brightness of the raw camera frame and the iOS camera state (diagnostics).
    private func logCameraDiagnostics(_ pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        var mean = -1
        if let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)?.assumingMemoryBound(to: UInt8.self) {
            let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
            let st = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            var sum = 0, n = 0
            for r in stride(from: 0, to: h, by: 32) { for c in stride(from: 0, to: w, by: 32) { sum += Int(y[r * st + c]); n += 1 } }
            mean = sum / max(n, 1)
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        guard let d = device else { return }
        let auth = AVCaptureDevice.authorizationStatus(for: .video).rawValue
        Log.info("CamDiag luma=\(mean) \(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb)) auth=\(auth) suspended=\(d.isSuspended) connected=\(d.isConnected) interrupted=\(session.isInterrupted) running=\(session.isRunning) pressure=\(d.systemPressureState.level.rawValue) iso=\(d.iso) exp=\(CMTimeGetSeconds(d.exposureDuration)) ae=\(d.exposureMode.rawValue) centerStage=\(AVCaptureDevice.isCenterStageEnabled) portrait=\(AVCaptureDevice.isPortraitEffectEnabled) studio=\(AVCaptureDevice.isStudioLightEnabled) bgReplace=\(AVCaptureDevice.isBackgroundReplacementEnabled) reactions=\(AVCaptureDevice.reactionEffectsEnabled)")
    }
    /// Stream the synthetic test pattern instead of the camera (diagnostics; always on in the Simulator).
    var forceTestPattern = false

    var recorder: PhoneRecorder? { pipelineLock.lock(); defer { pipelineLock.unlock() }; return recorderRef }
    var isRunning: Bool { active != nil }
    var isAudioRunning: Bool { pipelineLock.lock(); defer { pipelineLock.unlock() }; return audioEncoder != nil }
    var audioStartedInfo: AudioStarted? { pipelineLock.lock(); defer { pipelineLock.unlock() }; return audioEncoder?.started }

    var encoderStats: (fps: Double, bitrate: Int64) {
        pipelineLock.lock(); defer { pipelineLock.unlock() }
        return encoder?.stats ?? (0, 0)
    }

    override init() {
        super.init()
        session.automaticallyConfiguresApplicationAudioSession = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVCaptureSession.wasInterruptedNotification, object: session)
        nc.addObserver(self, selector: #selector(interruptionEnded(_:)), name: AVCaptureSession.interruptionEndedNotification, object: session)
        nc.addObserver(self, selector: #selector(runtimeError(_:)), name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    // MARK: - Catalog

    static func catalog() -> [CameraEntry] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
            .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .external,
        ]
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        let backVirtual = devices.first { $0.position == .back && $0.isVirtualDevice }
        var entries: [CameraEntry] = []
        for d in devices {
            // Only one virtual device (the most capable one comes first in the list).
            if d.isVirtualDevice && d.uniqueID != backVirtual?.uniqueID { continue }
            let facing: LensFacing = d.position == .front ? .front : (d.position == .back ? .back : .external)
            let name: String
            switch (d.position, d.deviceType) {
            case (.front, _): name = String(localized: "Frontal")
            case (_, .external): name = d.localizedName
            case (_, .builtInUltraWideCamera): name = String(localized: "Gran angular")
            case (_, .builtInTelephotoCamera): name = String(localized: "Teleobjetivo")
            case (_, .builtInWideAngleCamera): name = backVirtual == nil ? String(localized: "Principal") : String(localized: "Principal fija")
            default: name = String(localized: "Principal")
            }
            let mult = Double(d.displayVideoZoomFactorMultiplier)
            var presets: [Float] = []
            if d.isVirtualDevice {
                let factors = [d.minAvailableVideoZoomFactor] + d.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
                presets = factors.map { Float((Double($0) * mult * 10).rounded() / 10) }
                if !presets.contains(1) { presets.append(1) }
                presets = Array(Set(presets)).sorted()
            }
            let fov = Double(d.activeFormat.videoFieldOfView)
            let focal = fov > 0 ? 18 / tan(fov * .pi / 360) / max(mult, 0.01) : 0
            entries.append(CameraEntry(device: d, descriptor: CameraDescriptor(
                id: d.uniqueID, facing: facing, name: name, focal35mm: Float((focal * 10).rounded() / 10),
                logical: d.isVirtualDevice, zoomPresets: presets)))
        }
        // Default (virtual back camera, else the back wide) first.
        return entries.sorted { a, b in rank(a) < rank(b) }
    }

    private static func rank(_ e: CameraEntry) -> Int {
        // Default: the physical main lens (the most common, best-supported configuration);
        // the virtual multi-lens camera is available but has to be chosen.
        if e.device.position == .back && e.device.deviceType == .builtInWideAngleCamera { return 0 }
        if e.device.position == .back && e.device.isVirtualDevice { return 1 }
        if e.device.position == .back { return 2 }
        if e.device.position == .front { return 3 }
        return 4
    }

    private var entries: [CameraEntry] = []

    // MARK: - Start / stop

    /// (Re)starts the stream. Called on the session queue; blocks while the camera opens.
    func start(config requested: StreamConfig, controls wanted: CameraControls, recording: RecordingConfig?,
               audio: Bool) throws -> StreamStarted {
        if entries.isEmpty { entries = Self.catalog() }
        // The pattern is only offered (and honoured) without cameras or when forced in the app settings.
        if forceTestPattern || entries.isEmpty {
            stopPipeline(finishRecording: false)
            if let input = videoInput {
                session.beginConfiguration()
                session.removeInput(input)
                session.commitConfiguration()
                videoInput = nil
            }
            device = nil
            // No AVCaptureSession here (the Simulator has none): the pattern brings its own tone.
            if session.isRunning { session.stopRunning() }
            if let input = audioInput { session.removeInput(input); audioInput = nil }
            pipelineLock.lock(); audioEncoder = nil; pipelineLock.unlock()
            let started = try startTestPattern(requested, pattern: pattern)
            active = started
            startStateTimer()
            return started
        }
        pattern.stop()
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            throw CameraError(code: .cameraUnavailable, message: String(localized: "Permiso de cámara denegado en el iPhone"))
        }
        guard let entry = entries.first(where: { $0.descriptor.id == requested.cameraId }) ?? entries.first else {
            throw CameraError(code: .cameraUnavailable, message: String(localized: "No hay cámaras disponibles"))
        }
        let d = entry.device
        stopPipeline(finishRecording: false)

        // The capture format must cover the recording; the preview encoder scales down.
        let captureW = recording?.width ?? requested.width
        let captureH = recording?.height ?? requested.height
        let fps = recording?.fps ?? requested.fps
        guard let format = Self.chooseFormat(d, width: captureW, height: captureH, fps: fps) else {
            throw CameraError(code: .cameraUnavailable, message: String(localized: "La cámara no ofrece un formato de video compatible"))
        }
        let maxFps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        let actualFps = max(1, min(fps, Int(maxFps)))

        let env = ProcessInfo.processInfo.environment
        // Standard sizes up to 30 fps use a session preset (what most camera apps do); a manual
        // format only when the preset cannot give the size or frame rate.
        let preset = Self.preset(width: captureW, height: captureH)
        let diagPreset = env["PV_DIAG_PRESET"] == "1" || (env["PV_FORCE_FORMAT"] != "1" && actualFps <= 30 && preset.map {
            d.supportsSessionPreset($0) && session.canSetSessionPreset($0)
        } == true)
        // Same camera, format, fps and audio: keep the running session untouched (no reopen),
        // only the encoder is rebuilt (e.g. new bitrate or codec).
        let key = "\(d.uniqueID)|\(ObjectIdentifier(format).hashValue)|\(actualFps)|\(audio)|\(diagPreset)"
        let reconfigure = key != configuredKey || !session.isRunning || videoInput?.device.uniqueID != d.uniqueID
        if reconfigure { Log.info("Camera \(d.localizedName) format \(format)") }
        if reconfigure {
        session.beginConfiguration()
        // Depth is re-added after the new camera/format is in place (see `configureDepth`).
        if session.outputs.contains(depthOutput) { session.removeOutput(depthOutput) }
        session.sessionPreset = diagPreset ? (preset ?? .hd1920x1080) : .inputPriority
        if videoInput?.device.uniqueID != d.uniqueID {
            if let old = videoInput { session.removeInput(old) }
            do {
                let input = try AVCaptureDeviceInput(device: d)
                guard session.canAddInput(input) else {
                    session.commitConfiguration()
                    throw CameraError(code: .cameraUnavailable, message: String(localized: "No se pudo abrir la cámara \(entry.descriptor.name)"))
                }
                session.addInput(input)
                videoInput = input
            } catch let e as CameraError {
                throw e
            } catch {
                session.commitConfiguration()
                throw CameraError(code: .cameraUnavailable, message: String(localized: "No se pudo abrir la cámara: \(error.localizedDescription)"))
            }
            lockedByTap = false
        }
        if !outputsAdded {
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            if env["PV_DIAG_NOPHOTO"] != "1", session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            outputsAdded = true
        }
        let subtype = diagPreset ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : CMFormatDescriptionGetMediaSubType(format.formatDescription)
        if env["PV_DIAG_DEFAULTPIXELS"] != "1" {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: subtype]
        }
        configureAudio(audio)
        if !diagPreset { do {
            try d.lockForConfiguration()
            d.activeFormat = format
            let frame = CMTime(value: 1, timescale: CMTimeScale(actualFps))
            d.activeVideoMinFrameDuration = frame
            d.activeVideoMaxFrameDuration = frame
            d.unlockForConfiguration()
        } catch {
            session.commitConfiguration()
            throw CameraError(code: .cameraUnavailable, message: String(localized: "No se pudo configurar la cámara: \(error.localizedDescription)"))
        } }
        if diagPreset {
            // A session preset picks the size but leaves the camera at its default 30 fps: set the
            // requested rate too, or 24 / 15 fps would silently stream at 30.
            let target = Double(actualFps)
            if d.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= target && target <= $0.maxFrameRate }),
               (try? d.lockForConfiguration()) != nil {
                let frame = CMTime(value: 1, timescale: CMTimeScale(actualFps))
                d.activeVideoMinFrameDuration = frame
                d.activeVideoMaxFrameDuration = frame
                d.unlockForConfiguration()
            }
        }
        if let conn = videoOutput.connection(with: .video) {
            if conn.isVideoRotationAngleSupported(0) { conn.videoRotationAngle = 0 }
            if conn.isVideoMirroringSupported { conn.automaticallyAdjustsVideoMirroring = false; conn.isVideoMirrored = false }
        }
        session.commitConfiguration()
        configuredKey = key
        }

        device = d
        let dims = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
        let capW = Int(dims.width), capH = Int(dims.height)
        if let maxPhoto = d.activeFormat.supportedMaxPhotoDimensions.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            if session.outputs.contains(photoOutput) { photoOutput.maxPhotoDimensions = maxPhoto }
        }
        stateQueue.sync { pendingRotation?.cancel(); pendingRotation = nil }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)
        rotationCoordinator = coordinator
        rotation = Int(coordinator.videoRotationAngleForHorizonLevelCapture) % 360
        // Follow the phone's orientation while streaming (it used to be measured only at start).
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] c, _ in
            self?.rotationMoved(Int(c.videoRotationAngleForHorizonLevelCapture) % 360)
        }

        // Preview size: the capture size, or (while recording) the requested size capped at 1080p.
        var encW = capW, encH = capH
        if recording != nil {
            let reqArea = requested.width * requested.height
            let cap = min(reqArea, 1920 * 1080)
            if capW * capH > cap {
                let scale = (Double(cap) / Double(capW * capH)).squareRoot()
                encW = Int(Double(capW) * scale) & ~1
                encH = Int(Double(capH) * scale) & ~1
            }
        }
        let bitrate = recording != nil ? min(requested.bitrateBps, 6_000_000) : requested.bitrateBps
        let enc: VideoEncoder
        do {
            enc = try VideoEncoder(codec: requested.codec, width: encW, height: encH, fps: actualFps, bitrate: bitrate,
                                   keyframeIntervalSec: requested.keyframeIntervalSec) { [weak self] packet in
                self?.output?.cameraPacket(packet)
            }
        } catch {
            throw CameraError(code: .encoderFailure, message: error.localizedDescription)
        }
        enc.onOverload = { [weak self] fps in self?.output?.cameraOverload(measuredFps: fps) }

        var newRecorder: PhoneRecorder?
        if let recording {
            do {
                newRecorder = try PhoneRecorder(config: recording, width: capW, height: capH, rotation: rotation,
                                                url: storage.newVideoURL(), withAudio: audio)
            } catch {
                Log.error("Recorder: \(error.localizedDescription)")
            }
        }
        pipelineLock.lock()
        encoder = enc
        recorderRef = newRecorder
        pipelineLock.unlock()

        if aux.wanted.depth && !session.outputs.contains(depthOutput) { configureDepth(true) }
        if !session.isRunning { session.startRunning() }
        if env["PV_DIAG_NOCONTROLS"] != "1" { applyControls(wanted) }
        startStateTimer()

        let facing: String
        switch entry.descriptor.facing {
        case .front: facing = "front"
        case .back: facing = "back"
        case .external: facing = "external"
        }
        let started = StreamStarted(codec: requested.codec, width: encW, height: encH, fps: actualFps, bitrateBps: bitrate,
                                    sensorOrientation: rotation, cameraId: entry.descriptor.id, lensFacing: facing)
        active = started
        return started
    }

    // MARK: - Mask / depth for the Mac

    /// Called on the session queue. Depth changes the session outputs (not the camera input),
    /// and only when the request changes.
    func setAux(_ r: AuxRequest) {
        let before = aux.wanted
        aux.setRequest(r)
        guard device != nil, r.depth != before.depth || (r.depth && !session.outputs.contains(depthOutput)) else { return }
        configureDepth(r.depth)
    }

    private func configureDepth(_ on: Bool) {
        guard let d = device else { return }
        probeDepth(d)
        if !on {
            if session.outputs.contains(depthOutput) {
                session.beginConfiguration()
                session.removeOutput(depthOutput)
                session.commitConfiguration()
                Log.info("Depth off")
            }
            return
        }
        let current = d.activeFormat.supportedDepthDataFormats
        guard !current.isEmpty else {
            aux.note(d.isVirtualDevice
                     ? String(localized: "Este formato de la cámara no da profundidad. Prueba 1080p a 30 fps.")
                     : String(localized: "La profundidad necesita la lente «Principal» (cámara doble)."))
            return
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if !session.outputs.contains(depthOutput) {
            guard session.canAddOutput(depthOutput) else { aux.note(String(localized: "No se pudo añadir la salida de profundidad")); return }
            session.addOutput(depthOutput)
        }
        depthOutput.isFilteringEnabled = true
        depthOutput.alwaysDiscardsLateDepthData = true
        depthOutput.setDelegate(self, callbackQueue: depthQueue)
        // Largest disparity map available for this video format.
        let preferred = current.filter {
            let t = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return t == kCVPixelFormatType_DisparityFloat16 || t == kCVPixelFormatType_DisparityFloat32
        }
        let pick = (preferred.isEmpty ? current : preferred).max { a, b in
            CMVideoFormatDescriptionGetDimensions(a.formatDescription).width < CMVideoFormatDescriptionGetDimensions(b.formatDescription).width
        }
        do {
            try d.lockForConfiguration()
            if let pick { d.activeDepthDataFormat = pick }
            d.unlockForConfiguration()
        } catch {
            aux.note(String(localized: "No se pudo configurar la profundidad: \(error.localizedDescription)"))
        }
        if let c = depthOutput.connection(with: .depthData) {
            c.isEnabled = true
            if c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        }
        Log.info("Depth on: \(d.activeDepthDataFormat.map { "\($0)" } ?? "none") video \(d.activeFormat)")
    }

    /// Once per camera: which formats offer depth (for the test notes).
    private func probeDepth(_ d: AVCaptureDevice) {
        guard !depthProbed.contains(d.uniqueID) else { return }
        depthProbed.insert(d.uniqueID)
        var lines: [String] = []
        for f in d.formats where !f.supportedDepthDataFormats.isEmpty {
            let v = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let fps = Int(f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
            let depth = f.supportedDepthDataFormats.map { df -> String in
                let dd = CMVideoFormatDescriptionGetDimensions(df.formatDescription)
                return "\(dd.width)x\(dd.height):\(Self.fourCC(CMFormatDescriptionGetMediaSubType(df.formatDescription)))"
            }
            lines.append("\(v.width)x\(v.height)@\(fps) \(Self.fourCC(CMFormatDescriptionGetMediaSubType(f.formatDescription))) -> \(Set(depth).sorted().joined(separator: ","))")
        }
        Log.info("DepthProbe \(d.localizedName): \(lines.count) of \(d.formats.count) formats with depth")
        for l in Set(lines).sorted() { Log.info("DepthProbe   \(l)") }
    }

    private static func fourCC(_ c: FourCharCode) -> String {
        String(bytes: [UInt8(c >> 24 & 255), UInt8(c >> 16 & 255), UInt8(c >> 8 & 255), UInt8(c & 255)], encoding: .ascii) ?? "\(c)"
    }

    /// Stops streaming. Returns the finished recording, if one was running.
    /// Debounced (0.6 s) so turning the phone does not send a burst of updates.
    private func rotationMoved(_ value: Int) {
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.pendingRotation?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, var started = self.active, value != self.rotation else { return }
                Log.info("Rotation \(self.rotation) -> \(value)")
                self.rotation = value
                started.sensorOrientation = value
                self.active = started
                self.output?.cameraRotationChanged(started)
            }
            self.pendingRotation = work
            self.stateQueue.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }

    @discardableResult
    func stop() -> MediaRef? {
        rotationObservation = nil
        stateQueue.sync { pendingRotation?.cancel(); pendingRotation = nil }
        pattern.stop()
        let ref = stopPipeline(finishRecording: true)
        stateTimer?.cancel()
        stateTimer = nil
        active = nil
        setTorch(false)
        if session.isRunning { session.stopRunning() }
        configuredKey = ""
        return ref
    }

    @discardableResult
    private func stopPipeline(finishRecording: Bool) -> MediaRef? {
        pipelineLock.lock()
        let enc = encoder
        let rec = recorderRef
        encoder = nil
        recorderRef = nil
        pipelineLock.unlock()
        enc?.invalidate()
        guard let rec else { return nil }
        if rec.finish() { return storage.finishVideo(rec.url) }
        return nil
    }

    private func configureAudio(_ wanted: Bool) {
        if wanted && audioInput == nil {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  let mic = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) else { return }
            session.addInput(input)
            audioInput = input
            if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
                audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
                session.addOutput(audioOutput)
            }
            let enc = AudioEncoder { [weak self] packet in self?.output?.cameraAudio(packet) }
            pipelineLock.lock(); audioEncoder = enc; pipelineLock.unlock()
        } else if !wanted, let input = audioInput {
            session.removeInput(input)
            session.removeOutput(audioOutput)
            audioInput = nil
            pipelineLock.lock(); audioEncoder = nil; pipelineLock.unlock()
        }
    }

    /// Starts/stops the microphone without restarting the video (reconfigures the session).
    func setAudio(_ wanted: Bool) -> AudioStarted? {
        session.beginConfiguration()
        configureAudio(wanted)
        session.commitConfiguration()
        pipelineLock.lock(); defer { pipelineLock.unlock() }
        return audioEncoder?.started
    }

    func installTestAudio(_ enc: AudioEncoder) {
        pipelineLock.lock(); audioEncoder = enc; pipelineLock.unlock()
    }

    func installTestEncoder(_ enc: VideoEncoder) {
        pipelineLock.lock(); encoder = enc; pipelineLock.unlock()
    }

    func requestKeyframe() {
        pipelineLock.lock(); encoder?.requestKeyframe(); pipelineLock.unlock()
    }

    func setBitrate(_ bps: Int) {
        pipelineLock.lock(); encoder?.setBitrate(bps); pipelineLock.unlock()
    }

    // MARK: - Format selection

    static func preset(width: Int, height: Int) -> AVCaptureSession.Preset? {
        switch (max(width, height), min(width, height)) {
        case (3840, 2160): return .hd4K3840x2160
        case (1920, 1080): return .hd1920x1080
        case (1280, 720): return .hd1280x720
        case (640, 480): return .vga640x480
        default: return nil
        }
    }

    /// Exact size, else the largest of the
    /// same aspect that is not larger, else the largest not larger, else the smallest.
    static func chooseFormat(_ d: AVCaptureDevice, width: Int, height: Int, fps: Int) -> AVCaptureDevice.Format? {
        let rw = max(width, height), rh = min(width, height)
        let usable = d.formats.filter {
            let st = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return st == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || st == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        guard !usable.isEmpty else { return nil }
        func dims(_ f: AVCaptureDevice.Format) -> (Int, Int) {
            let x = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return (Int(x.width), Int(x.height))
        }
        func maxFps(_ f: AVCaptureDevice.Format) -> Double { f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        // Sizes that reach the frame rate (or, if none do, every size).
        let fast = usable.filter { maxFps($0) >= Double(fps) - 0.5 }
        let pool = fast.isEmpty ? usable : fast
        let sizes = Set(pool.map { dims($0).0 * 100_000 + dims($0).1 }).map { ($0 / 100_000, $0 % 100_000) }
        let reqArea = rw * rh
        let reqAspect = Double(rw) / Double(rh)
        let chosen: (Int, Int) = {
            if let exact = sizes.first(where: { $0 == (rw, rh) }) { return exact }
            let notLarger = sizes.filter { $0.0 * $0.1 <= reqArea }
            if let sameAspect = notLarger.filter({ abs(Double($0.0) / Double($0.1) - reqAspect) / reqAspect < 0.02 })
                .max(by: { $0.0 * $0.1 < $1.0 * $1.1 }) { return sameAspect }
            if let largest = notLarger.max(by: { $0.0 * $0.1 < $1.0 * $1.1 }) { return largest }
            return sizes.min(by: { $0.0 * $0.1 < $1.0 * $1.1 })!
        }()
        let candidates = pool.filter { dims($0) == chosen }
        // Prefer video range, then the biggest still photos, then no binning.
        return candidates.max { a, b in score(a) < score(b) }
    }

    private static func score(_ f: AVCaptureDevice.Format) -> Double {
        let st = CMFormatDescriptionGetMediaSubType(f.formatDescription)
        var s = st == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ? 1e12 : 0
        let photo = f.supportedMaxPhotoDimensions.map { Double($0.width) * Double($0.height) }.max() ?? 0
        s += photo
        if f.isVideoBinned { s -= 1e9 }
        return s
    }

    // MARK: - Capabilities and controls

    func capabilities() -> CameraCapabilities {
        if entries.isEmpty { entries = Self.catalog() }
        var c = ControlCapabilities()
        let all = entries.map(\.descriptor) + (entries.isEmpty || forceTestPattern ? [TestPattern.descriptor] : [])
        guard let d = device else {
            // Test pattern: simulated controls (ranges like an iPhone's main lens) so the Mac UI can
            // be exercised without a camera. They are echoed back but change nothing in the picture.
            if active?.cameraId == TestPattern.cameraId { c = Self.simulatedCapabilities }
            return CameraCapabilities(cameras: all, activeCameraId: active?.cameraId ?? "", controls: c)
        }
        let mult = Float(d.displayVideoZoomFactorMultiplier)
        c.zoomMin = Float(d.minAvailableVideoZoomFactor) * mult
        c.zoomMax = min(Float(min(d.maxAvailableVideoZoomFactor, d.activeFormat.videoMaxZoomFactor)) * mult, 20)
        c.autoFocus = d.isFocusModeSupported(.continuousAutoFocus)
        c.manualFocus = d.isLockingFocusWithCustomLensPositionSupported
        c.minFocusDistance = c.manualFocus ? maxDiopters(d) : 0
        c.evStepNumerator = 1
        c.evStepDenominator = 3
        c.evMin = Int(safe: (d.minExposureTargetBias * 3).rounded(.up))
        c.evMax = Int(safe: (d.maxExposureTargetBias * 3).rounded(.down))
        c.manualSensor = d.isExposureModeSupported(.custom)
        c.isoMin = Int(safe: d.activeFormat.minISO)
        c.isoMax = Int(safe: d.activeFormat.maxISO)
        c.exposureMinNs = d.activeFormat.minExposureDuration.safeNanoseconds
        c.exposureMaxNs = d.activeFormat.maxExposureDuration.safeNanoseconds
        let customWb = d.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        c.whiteBalances = customWb ? WhiteBalance.allCases : [.auto]
        c.aeLock = d.isExposureModeSupported(.locked)
        c.awbLock = d.isWhiteBalanceModeSupported(.locked)
        c.torch = d.hasTorch && d.isTorchModeSupported(.on)
        c.ois = false   // iOS does not expose OIS separately for video
        c.eis = d.activeFormat.isVideoStabilizationModeSupported(.standard)
        c.afRegions = d.isFocusPointOfInterestSupported ? 1 : 0
        c.aeRegions = d.isExposurePointOfInterestSupported ? 1 : 0
        c.colorGains = customWb
        let f = d.activeFormat
        c.stabilizationModes = [.off] + Self.stabilizationMap.filter { f.isVideoStabilizationModeSupported($0.1) }.map(\.0)
        c.smoothFocus = d.isSmoothAutoFocusSupported
        c.faceDriven = Self.supportsFaceDrivenFocus(d) || Self.supportsFaceDrivenExposure(d)
        c.videoHdr = f.isVideoHDRSupported
        c.lowLightBoost = d.isLowLightBoostSupported
        c.portraitEffect = f.isPortraitEffectSupported
        return CameraCapabilities(cameras: all, activeCameraId: d.uniqueID, controls: c)
    }

    /// Closest focus in diopters (1/m); iOS reports the minimum focus distance in millimetres.
    private func maxDiopters(_ d: AVCaptureDevice) -> Float {
        let mm = d.minimumFocusDistance
        return mm > 0 ? Float(1000.0 / Double(mm)) : 10
    }

    /// Applies the complete desired state (clamped to the capabilities) without restarting the encoder.
    static let simulatedCapabilities: ControlCapabilities = {
        var c = ControlCapabilities()
        c.zoomMin = 1; c.zoomMax = 10
        c.autoFocus = true; c.manualFocus = true; c.minFocusDistance = 10
        c.evMin = -6; c.evMax = 6; c.evStepNumerator = 1; c.evStepDenominator = 3
        c.manualSensor = true; c.isoMin = 50; c.isoMax = 3200
        c.exposureMinNs = 125_000; c.exposureMaxNs = 33_333_333
        c.whiteBalances = WhiteBalance.allCases
        c.aeLock = true; c.awbLock = true; c.torch = true
        c.afRegions = 1; c.aeRegions = 1; c.colorGains = true
        c.stabilizationModes = [.off, .standard, .cinematic, .lowLatency]
        c.smoothFocus = true; c.faceDriven = true; c.videoHdr = true; c.lowLightBoost = true
        return c
    }()

    /// Clamps like a real camera would, so the echo behaves like an iPhone's.
    private func simulateControls(_ wanted: CameraControls) {
        let k = Self.simulatedCapabilities
        var c = wanted
        c.zoomRatio = min(max(c.zoomRatio, k.zoomMin), k.zoomMax)
        c.evIndex = min(max(c.evIndex, k.evMin), k.evMax)
        c.iso = c.iso == 0 ? 0 : min(max(c.iso, k.isoMin), k.isoMax)
        c.exposureTimeNs = c.exposureTimeNs == 0 ? 0 : min(max(c.exposureTimeNs, k.exposureMinNs), k.exposureMaxNs)
        c.focusDistance = min(max(c.focusDistance, 0), k.minFocusDistance)
        c.wbKelvin = min(max(c.wbKelvin, 2000), 12000)
        c.wbTint = min(max(c.wbTint, -150), 150)
        c.warmth = min(max(c.warmth, -1), 1)
        c.tint = min(max(c.tint, -1), 1)
        controls = c
    }

    func applyControls(_ wanted: CameraControls) {
        guard let d = device else {
            if active?.cameraId == TestPattern.cameraId { simulateControls(wanted) } else { controls = wanted }
            return
        }
        var c = wanted
        do { try d.lockForConfiguration() } catch { return }
        defer { d.unlockForConfiguration() }

        // Zoom (display ratio → device factor).
        let mult = Double(d.displayVideoZoomFactorMultiplier)
        let maxFactor = min(d.maxAvailableVideoZoomFactor, d.activeFormat.videoMaxZoomFactor, CGFloat(20 / mult))
        let factor = min(max(CGFloat(Double(c.zoomRatio) / mult), d.minAvailableVideoZoomFactor), maxFactor)
        d.videoZoomFactor = factor
        c.zoomRatio = Float(Double(factor) * mult)

        // Focus.
        switch c.focusMode {
        case .continuous:
            lockedByTap = false
            if d.isFocusModeSupported(.continuousAutoFocus) {
                if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                d.focusMode = .continuousAutoFocus
            }
        case .locked:
            if !lockedByTap && d.isFocusModeSupported(.locked) { d.focusMode = .locked }
        case .manual:
            lockedByTap = false
            if d.isLockingFocusWithCustomLensPositionSupported {
                let maxD = maxDiopters(d)
                c.focusDistance = min(max(c.focusDistance, 0), maxD)
                let lens = 1 - c.focusDistance / maxD   // 0 = closest, 1 = farthest
                d.setFocusModeLocked(lensPosition: min(max(lens, 0), 1), completionHandler: nil)
            } else {
                c.focusMode = .continuous
            }
        }

        // Exposure.
        switch c.exposureMode {
        case .auto:
            let bias = min(max(Float(c.evIndex) / 3, d.minExposureTargetBias), d.maxExposureTargetBias)
            c.evIndex = Int(safe: (bias * 3).rounded())
            if c.aeLock && d.isExposureModeSupported(.locked) {
                d.exposureMode = .locked
            } else if d.isExposureModeSupported(.continuousAutoExposure) {
                c.aeLock = false
                d.exposureMode = .continuousAutoExposure
            }
            d.setExposureTargetBias(bias, completionHandler: nil)
        case .manual:
            if d.isExposureModeSupported(.custom) {
                let f = d.activeFormat
                let iso = c.iso > 0 ? Float(c.iso) : d.iso
                let clampedIso = min(max(iso, f.minISO), f.maxISO)
                let ns = c.exposureTimeNs > 0 ? c.exposureTimeNs : d.exposureDuration.safeNanoseconds
                let minNs = f.minExposureDuration.safeNanoseconds
                let maxNs = f.maxExposureDuration.safeNanoseconds
                let clampedNs = min(max(ns, minNs), maxNs)
                c.iso = Int(safe: clampedIso)
                c.exposureTimeNs = clampedNs
                d.setExposureModeCustom(duration: CMTime(value: clampedNs, timescale: 1_000_000_000), iso: clampedIso, completionHandler: nil)
            } else {
                c.exposureMode = .auto
            }
        }

        // White balance (+ warmth / tint on top).
        applyWhiteBalance(d, &c)

        // Torch.
        if d.hasTorch {
            if c.torch, d.isTorchModeSupported(.on) {
                try? d.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
            } else if d.torchMode != .off {
                d.torchMode = .off
            }
        } else {
            c.torch = false
        }

        // Stabilisation (adds latency and crops; off by default). `eis` is kept for older peers.
        c.ois = false
        if c.stabilization == .off && c.eis { c.stabilization = .standard }
        if let conn = videoOutput.connection(with: .video), conn.isVideoStabilizationSupported,
           let wanted = Self.stabilizationMap.first(where: { $0.0 == c.stabilization })?.1,
           d.activeFormat.isVideoStabilizationModeSupported(wanted) {
            conn.preferredVideoStabilizationMode = wanted
        } else {
            videoOutput.connection(with: .video)?.preferredVideoStabilizationMode = .off
            c.stabilization = .off
        }
        c.eis = c.stabilization != .off

        // Video-friendly focus and exposure.
        if d.isSmoothAutoFocusSupported { d.isSmoothAutoFocusEnabled = c.smoothFocus } else { c.smoothFocus = false }
        // Face-driven AF/AE throw (NSInvalidArgumentException → crash) on cameras without
        // autofocus / exposure point of interest, e.g. the iPhone 15 fixed-focus ultra-wide.
        let faceAF = Self.supportsFaceDrivenFocus(d)
        let faceAE = Self.supportsFaceDrivenExposure(d)
        if !faceAF && !faceAE { c.faceDriven = false }
        if faceAF {
            d.automaticallyAdjustsFaceDrivenAutoFocusEnabled = c.faceDriven
            if !c.faceDriven { d.isFaceDrivenAutoFocusEnabled = false }
        }
        if faceAE {
            d.automaticallyAdjustsFaceDrivenAutoExposureEnabled = c.faceDriven
            if !c.faceDriven { d.isFaceDrivenAutoExposureEnabled = false }
        }
        if d.activeFormat.isVideoHDRSupported {
            d.automaticallyAdjustsVideoHDREnabled = false
            d.isVideoHDREnabled = c.videoHdr
        } else {
            c.videoHdr = false
        }
        if d.isLowLightBoostSupported {
            d.automaticallyEnablesLowLightBoostWhenAvailable = c.lowLightBoost
        } else {
            c.lowLightBoost = false
        }
        controls = c
    }

    static func supportsFaceDrivenFocus(_ d: AVCaptureDevice) -> Bool {
        d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.continuousAutoFocus)
    }

    static func supportsFaceDrivenExposure(_ d: AVCaptureDevice) -> Bool {
        d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure)
    }

    static let stabilizationMap: [(Stabilization, AVCaptureVideoStabilizationMode)] = [
        (.standard, .standard), (.cinematic, .cinematic), (.cinematicExtended, .cinematicExtended),
        (.cinematicExtendedEnhanced, .cinematicExtendedEnhanced), (.lowLatency, .lowLatency),
    ]

    private static let presetKelvin: [WhiteBalance: Float] = [
        .daylight: 5500, .cloudy: 6500, .incandescent: 2850, .fluorescent: 4000,
        .shade: 7500, .twilight: 4000, .warmFluorescent: 3000,
    ]

    private func applyWhiteBalance(_ d: AVCaptureDevice, _ c: inout CameraControls) {
        let custom = d.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        c.warmth = min(max(c.warmth, -1), 1)
        c.tint = min(max(c.tint, -1), 1)
        let needsCustom = custom && (c.whiteBalance != .auto || c.warmth != 0 || c.tint != 0)
        if custom && c.whiteBalance == .manual {
            // Manual: the temperature/tint of the light (like a cinema camera's white balance).
            c.wbKelvin = min(max(c.wbKelvin, 2000), 12000)
            c.wbTint = min(max(c.wbTint, -150), 150)
            let target = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: Float(c.wbKelvin), tint: c.wbTint)
            d.setWhiteBalanceModeLocked(with: normalized(d.deviceWhiteBalanceGains(for: target), max: d.maxWhiteBalanceGain),
                                        completionHandler: nil)
            c.awbLock = false
        } else if needsCustom {
            // Base: the preset temperature, or what auto white balance is using right now.
            var base = Self.currentTemperatureAndTint(d) ?? .init(temperature: 5500, tint: 0)
            if let k = Self.presetKelvin[c.whiteBalance] { base = .init(temperature: k, tint: 0) }
            // Telling the camera the light is bluer makes the picture warmer (and vice versa).
            let target = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                temperature: min(max(base.temperature * pow(1.6, c.warmth), 1500), 15000),
                tint: min(max(base.tint - c.tint * 80, -150), 150))
            let gains = normalized(d.deviceWhiteBalanceGains(for: target), max: d.maxWhiteBalanceGain)
            d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            c.awbLock = c.whiteBalance == .auto ? c.awbLock : false
        } else {
            c.whiteBalance = .auto
            if c.awbLock && d.isWhiteBalanceModeSupported(.locked) {
                d.whiteBalanceMode = .locked
            } else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                c.awbLock = false
                d.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    private func normalized(_ g: AVCaptureDevice.WhiteBalanceGains, max maxGain: Float) -> AVCaptureDevice.WhiteBalanceGains {
        var g = g
        let lowest = min(g.redGain, g.greenGain, g.blueGain)
        if lowest < 1 { g.redGain /= lowest; g.greenGain /= lowest; g.blueGain /= lowest }
        g.redGain = min(max(g.redGain, 1), maxGain)
        g.greenGain = min(max(g.greenGain, 1), maxGain)
        g.blueGain = min(max(g.blueGain, 1), maxGain)
        return g
    }

    /// White balance the camera uses now, or nil while its gains are out of range (they are for a
    /// moment when the format changes, and AVFoundation raises an exception for them).
    static func currentTemperatureAndTint(_ d: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceTemperatureAndTintValues? {
        let g = d.deviceWhiteBalanceGains
        let maxGain = d.maxWhiteBalanceGain
        for v in [g.redGain, g.greenGain, g.blueGain] where !(v.isFinite && v >= 1 && v <= maxGain) { return nil }
        return d.temperatureAndTintValues(for: g)
    }

    private func setTorch(_ on: Bool) {
        guard let d = device, d.hasTorch, !on, d.torchMode != .off else { return }
        if (try? d.lockForConfiguration()) != nil {
            d.torchMode = .off
            d.unlockForConfiguration()
        }
    }

    /// AF/AE at a point of the encoded (unrotated) frame, then hold focus (LOCKED).
    func tapToFocus(x: Float, y: Float) {
        guard let d = device, (try? d.lockForConfiguration()) != nil else { return }
        defer { d.unlockForConfiguration() }
        let p = CGPoint(x: CGFloat(min(max(x, 0), 1)), y: CGFloat(min(max(y, 0), 1)))
        if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) {
            d.focusPointOfInterest = p
            d.focusMode = .autoFocus
            lockedByTap = true
            controls.focusMode = .locked
        }
        if d.isExposurePointOfInterestSupported && controls.exposureMode == .auto && !controls.aeLock {
            d.exposurePointOfInterest = p
            d.exposureMode = .continuousAutoExposure
        }
    }

    // MARK: - Live state

    private func startStateTimer() {
        stateTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: stateQueue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.reportState() }
        t.resume()
        stateTimer = t
    }

    private func reportState() {
        if device == nil, active?.cameraId == TestPattern.cameraId {
            var s = CameraState()
            s.iso = controls.exposureMode == .manual && controls.iso > 0 ? controls.iso : 200
            s.exposureTimeNs = controls.exposureMode == .manual && controls.exposureTimeNs > 0 ? controls.exposureTimeNs : 16_666_667
            s.afState = AfState.passiveFocused
            s.zoomRatio = controls.zoomRatio
            s.controls = controls
            s.kelvin = controls.whiteBalance == .manual ? controls.wbKelvin : 5200
            s.tintValue = controls.whiteBalance == .manual ? controls.wbTint : 4
            output?.cameraState(s)
            return
        }
        guard let d = device, active != nil else { return }
        var s = CameraState()
        s.iso = Int(safe: d.iso)
        s.exposureTimeNs = d.exposureDuration.safeNanoseconds
        s.focusDistance = (1 - d.lensPosition) * maxDiopters(d)
        switch d.focusMode {
        case .continuousAutoFocus: s.afState = d.isAdjustingFocus ? AfState.passiveScan : AfState.passiveFocused
        case .autoFocus: s.afState = d.isAdjustingFocus ? AfState.activeScan : AfState.focusedLocked
        case .locked: s.afState = lockedByTap ? AfState.focusedLocked : AfState.inactive
        @unknown default: s.afState = AfState.inactive
        }
        s.zoomRatio = Float(d.videoZoomFactor * d.displayVideoZoomFactorMultiplier)
        s.controls = controls
        if let tt = Self.currentTemperatureAndTint(d) {
            if tt.temperature.isFinite { s.kelvin = Int(safe: tt.temperature.rounded()) }
            if tt.tint.isFinite { s.tintValue = (tt.tint * 10).rounded() / 10 }
        }
        s.portraitEffectActive = d.isPortraitEffectActive
        s.studioLightActive = d.isStudioLightActive
        output?.cameraState(s)
    }

    // MARK: - Photos

    struct Photo {
        let jpeg: Data
        let width: Int
        let height: Int
    }

    /// Full-resolution still (not a frame of the stream); the video keeps running.
    func takePhoto(completion: @escaping (Result<Photo, Error>) -> Void) {
        if active?.cameraId == TestPattern.cameraId, let pb = pattern.lastFrame {
            // Test pattern: a JPEG of the last synthetic frame (exercises the transfer path).
            let image = CIImage(cvPixelBuffer: pb)
            if let data = CIContext().jpegRepresentation(of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) {
                completion(.success(Photo(jpeg: data, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))))
            } else {
                completion(.failure(CameraError(code: .unknown, message: String(localized: "No se pudo generar la foto de prueba"))))
            }
            return
        }
        guard session.isRunning, photoOutput.connection(with: .video) != nil else {
            completion(.failure(CameraError(code: .cameraUnavailable, message: String(localized: "La cámara no está transmitiendo"))))
            return
        }
        let settings = photoOutput.availablePhotoCodecTypes.contains(.jpeg)
            ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            : AVCapturePhotoSettings()
        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        settings.photoQualityPrioritization = .balanced
        if photoOutput.supportedFlashModes.contains(.off) { settings.flashMode = .off }
        if let conn = photoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(CGFloat(rotation)) {
            conn.videoRotationAngle = CGFloat(rotation)
        }
        photoCounter += 1
        let key = photoCounter
        let delegate = PhotoDelegate { [weak self] result in
            self?.stateQueue.async { self?.photoDelegates[key] = nil }
            completion(result)
        }
        stateQueue.sync { photoDelegates[key] = delegate }
        photoOutput.capturePhoto(with: settings, delegate: delegate)
    }

    private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
        let completion: (Result<Photo, Error>) -> Void
        init(_ c: @escaping (Result<Photo, Error>) -> Void) { completion = c }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            if let error { completion(.failure(error)); return }
            guard let data = photo.fileDataRepresentation() else {
                completion(.failure(CameraError(code: .unknown, message: String(localized: "La foto no tiene datos"))))
                return
            }
            let dims = photo.resolvedSettings.photoDimensions
            completion(.success(Photo(jpeg: data, width: Int(dims.width), height: Int(dims.height))))
        }
    }

    // MARK: - Interruptions

    @objc private func interrupted(_ n: Notification) {
        var text = String(localized: "La cámara del iPhone se pausó")
        if let raw = n.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
           let reason = AVCaptureSession.InterruptionReason(rawValue: raw) {
            switch reason {
            case .videoDeviceNotAvailableInBackground:
                text = String(localized: "PhoneVision pasó a segundo plano en el iPhone: la cámara se pausó hasta que vuelvas a abrir la app")
            case .videoDeviceInUseByAnotherClient: text = String(localized: "Otra app está usando la cámara del iPhone")
            case .videoDeviceNotAvailableDueToSystemPressure: text = String(localized: "El iPhone está muy caliente: la cámara se pausó")
            case .audioDeviceInUseByAnotherClient: text = String(localized: "Otra app está usando el micrófono del iPhone")
            default: break
            }
        }
        output?.cameraInterruption(text, resumed: false)
    }

    @objc private func interruptionEnded(_ n: Notification) {
        requestKeyframe()
        output?.cameraInterruption(nil, resumed: true)
    }

    @objc private func runtimeError(_ n: Notification) {
        let error = n.userInfo?[AVCaptureSessionErrorKey] as? AVError
        Log.error("Capture runtime error: \(error?.localizedDescription ?? "?")")
        // Restart at most once every 10 s, after a pause: an immediate restart that fails again
        // would reopen the camera in a loop.
        if error?.code == .mediaServicesWereReset, active != nil, Date().timeIntervalSince(lastRuntimeRestart) > 10 {
            lastRuntimeRestart = Date()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.active != nil, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        }
        output?.cameraInterruption(String(localized: "Error de la cámara: \(error?.localizedDescription ?? "desconocido")"), resumed: false)
    }
}

// MARK: - Sample buffers

extension CameraStreamer {
    /// Capture timestamps are on the session's clock, which can be the audio device's clock
    /// (it drifts from the host clock: after hours, tens of ms, and the Mac then showed a
    /// negative latency). Converted to the host clock, the one `monotonicTimeUs()` and the
    /// Mac's clock sync use.
    func hostTime(_ t: CMTime) -> CMTime {
        guard t.isNumeric, let clock = session.synchronizationClock else { return t }
        let host = CMClockGetHostTimeClock()
        if clock === host { return t }
        let converted = CMSyncConvertTime(t, from: clock, to: host)
        return converted.isNumeric ? converted : t
    }
}

extension CameraStreamer: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            pipelineLock.lock()
            let enc = encoder
            let rec = recorderRef
            pipelineLock.unlock()
            diagFrames += 1
            if diagFrames % 300 == 1 { logCameraDiagnostics(pb) }
            rec?.append(pb, time: pts)
            // The Mac measures latency and matches masks against its host clock: send host time.
            // (The phone recording keeps the session clock, shared by its video and audio.)
            let host = hostTime(pts)
            if diagClock && diagFrames % 300 == 1 {
                // PV_DIAG_CLOCK=1: how far the session clock is from the host clock.
                print("ClockDiag hostClock=\(session.synchronizationClock === CMClockGetHostTimeClock()) offsetMs=\(String(format: "%.3f", (host.seconds - pts.seconds) * 1000)) frames=\(diagFrames)")
            }
            if !diagNoEncoder { enc?.encode(pb, captureTime: host) }
            aux.submitVideo(pb, pts: host, rotation: rotation)
        } else {
            pipelineLock.lock()
            let enc = audioEncoder
            let rec = recorderRef
            pipelineLock.unlock()
            rec?.appendAudio(sampleBuffer)
            enc?.encode(sampleBuffer, hostTime: hostTime(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
        }
    }
}
#endif

#if os(iOS)
extension CameraStreamer: AVCaptureDepthDataOutputDelegate {
    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime,
                         connection: AVCaptureConnection) {
        aux.submitDepth(depthData, timestamp: hostTime(timestamp))
    }
}
#endif
