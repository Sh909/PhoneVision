#if os(iOS)
import Foundation
import AVFoundation
import CoreMotion

/// One connected Mac. Owns the camera while connected.
/// Camera work runs on a private serial queue so neither the socket nor the UI blocks.
final class PhoneSession: CameraStreamerOutput, @unchecked Sendable {
    let connection: FramedConnection
    let peerName: String
    let transport: String
    private let camera: CameraStreamer
    private let queue = DispatchQueue(label: "pv-session", qos: .userInitiated)
    private let fileQueue = DispatchQueue(label: "pv-files", qos: .utility)
    private let photoQueue = DispatchQueue(label: "pv-photo")
    private var statusTimer: DispatchSourceTimer?
    private let bitrate = AdaptiveBitrate()
    private let thermal = ThermalPolicy()
    private var lastThermalWarning = Date.distantPast

    private var currentConfig: StreamConfig?
    private var requestedConfig: StreamConfig?
    private var recordingConfig: RecordingConfig?
    private var controls = CameraControls()
    private var controlsCameraId: String?
    private var retries = 0
    private var audioWanted = false
    private var audioAnnounced = false
    private var ended = false
    private let motion = CMMotionManager()
    private var lastMotion = MotionState(roll: 999, pitch: 999)
    private var lastMotionSent = Date.distantPast

    /// Settings read from the app.
    var micAllowed: () -> Bool = { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    var thermalAuto: () -> Bool = { true }
    var onEnded: ((PhoneSession) -> Void)?
    var onStream: ((StreamStarted?) -> Void)?
    var onStats: ((Double, Int64, Int64) -> Void)?
    var onNotice: ((String?) -> Void)?
    /// The microphone is (or stopped) being sent to the Mac.
    var onAudio: ((Bool) -> Void)?

    private static let maxRetries = 5
    private static let maxBurst = 10

    init(connection: FramedConnection, peerName: String, transport: String, camera: CameraStreamer) {
        self.connection = connection
        self.peerName = peerName
        self.transport = transport
        self.camera = camera
    }

    func start() {
        camera.output = self
        camera.aux.send = { [weak self] frame in
            guard let self, !self.connection.isClosed else { return }
            self.connection.sendControl(.auxFrame(frame))
        }
        connection.onControl = { [weak self] m in self?.onControl(m) }
        connection.onClosed = { [weak self] error in self?.closed(error) }
        connection.onVideoCongestion = { [weak self] in self?.onCongestion() }
        connection.startReading()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 2.0)
        t.setEventHandler { [weak self] in self?.sendStatus() }
        t.resume()
        statusTimer = t
        startMotion()
    }

    /// Tilt for the level guide: ~10 Hz, only when it moved (or once a second).
    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 0.1
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        motion.startDeviceMotionUpdates(to: q) { [weak self] dm, _ in
            guard let self, let g = dm?.gravity, !self.connection.isClosed else { return }
            let roll = Float(atan2(g.x, -g.y) * 180 / .pi)
            let pitch = Float(asin(max(-1, min(1, g.z))) * 180 / .pi)
            let now = Date()
            if abs(roll - self.lastMotion.roll) > 0.2 || abs(pitch - self.lastMotion.pitch) > 0.5
                || now.timeIntervalSince(self.lastMotionSent) > 1 {
                self.lastMotion = MotionState(roll: (roll * 10).rounded() / 10, pitch: (pitch * 10).rounded() / 10)
                self.lastMotionSent = now
                self.connection.sendControl(.motion(self.lastMotion))
            }
        }
    }

    func close() { connection.close() }

    // MARK: - Control channel

    private func onControl(_ m: ControlMessage) {
        switch m {
        case .ping(let p):
            connection.sendControl(.pong(Pong(id: p.id, echoSenderTimeUs: p.senderTimeUs, responderTimeUs: monotonicTimeUs())))
        case .startStream(let s):
            queue.async { [self] in
                retries = 0
                requestedConfig = s.config
                audioWanted = s.config.audio
                startCamera(previewConfig(s.config))
            }
        case .stopStream:
            queue.async { [self] in stopCamera(reason: String(localized: "Detenido por la Mac")) }
        case .requestKeyframe:
            camera.requestKeyframe()
        case .setCameraControls(let c):
            queue.async { [self] in
                controls = c.controls
                camera.applyControls(c.controls)
            }
        case .tapToFocus(let t):
            queue.async { [self] in camera.tapToFocus(x: t.x, y: t.y) }
        case .takePhoto(let t):
            photoQueue.async { [self] in takePhotos(t) }
        case .startRecording(let r):
            queue.async { [self] in startRecording(r.config) }
        case .stopRecording:
            queue.async { [self] in stopRecording() }
        case .fileRequest(let f):
            sendFile(f.fileId, offset: f.offset)
        case .auxRequest(let r):
            queue.async { [self] in camera.setAux(r) }
        case .setBitrate(let b):
            queue.async { [self] in
                bitrate.reset(b.bitrateBps)
                camera.setBitrate(b.bitrateBps)
            }
        default:
            Log.debug("Ignoring \(m.name)")
        }
    }

    private func closed(_ error: Error?) {
        Log.info("Connection with \(self.peerName) closed: \(error?.localizedDescription ?? "ok")")
        queue.async { [self] in
            ended = true
            motion.stopDeviceMotionUpdates()
            statusTimer?.cancel()
            recordingConfig = nil
            camera.setAux(AuxRequest())
            camera.stop()
            _ = camera.setAudio(false)
            onStream?(nil)
            onEnded?(self)
        }
    }

    // MARK: - Camera output

    func cameraPacket(_ packet: VideoPacket) { connection.sendVideo(packet) }

    func cameraAudio(_ packet: VideoPacket) {
        if !connection.isClosed { connection.sendAudio(packet) }
    }

    func cameraState(_ state: CameraState) {
        if let c = state.controls { queue.async { self.controls = c } }
        connection.sendControl(.cameraState(state))
    }

    func cameraOverload(measuredFps: Double) {
        queue.async { [self] in
            guard let config = currentConfig, camera.recorder == nil,
                  let target = OverloadPolicy.reducedFps(current: config.fps, measured: measuredFps) else { return }
            let msg = String(localized: "El iPhone no da abasto a \(config.fps) fps; bajando a \(target) fps")
            connection.sendControl(.error(ErrorMessage(code: .encoderFailure, message: msg, fatal: false)))
            onNotice?(msg)
            var next = config
            next.fps = target
            startCamera(next)
        }
    }

    func cameraRotationChanged(_ started: StreamStarted) {
        // The Mac takes a new StreamStarted with the same size as a rotation update.
        connection.sendControl(.streamStarted(started))
        onStream?(started)
    }

    func cameraInterruption(_ message: String?, resumed: Bool) {
        if let message { connection.sendControl(.error(ErrorMessage(code: .cameraUnavailable, message: message, fatal: false))) }
        if resumed {
            connection.sendControl(.error(ErrorMessage(code: .unknown, message: String(localized: "La cámara del iPhone volvió a transmitir"), fatal: false)))
        }
        onNotice?(message)
    }

    // MARK: - Stream lifecycle (session queue)

    /// While recording, the preview is capped at 1080p / 6 Mbps and follows the recording fps.
    private func previewConfig(_ requested: StreamConfig) -> StreamConfig {
        guard let rec = recordingConfig else { return requested }
        var c = requested
        if c.width * c.height > 1920 * 1080 { c.width = 1920; c.height = 1080 }
        c.fps = rec.fps
        c.bitrateBps = min(c.bitrateBps, 6_000_000)
        return c
    }

    private func controlsFor(_ config: StreamConfig) -> CameraControls {
        let same = controlsCameraId != nil && (config.cameraId.isEmpty || config.cameraId == controlsCameraId)
        if !same { controls = CameraControls() }
        return controls
    }

    private func startCamera(_ config: StreamConfig) {
        guard !connection.isClosed, !ended else { return }
        currentConfig = config
        do {
            let wantsAudio = audioWanted && micAllowed()
            let started = try camera.start(config: config, controls: controlsFor(config), recording: recordingConfig, audio: wantsAudio)
            bitrate.reset(started.bitrateBps)
            retries = 0
            connection.sendControl(.streamStarted(started))
            controlsCameraId = started.cameraId
            connection.sendControl(.cameraCapabilities(camera.capabilities()))
            camera.requestKeyframe()
            updateAudioAnnouncement()
            onStream?(started)
            onNotice?(nil)
            Log.info("Streaming \(started.width)x\(started.height)@\(started.fps)")
        } catch let e as CameraError {
            failed(e, config: config)
        } catch {
            failed(CameraError(code: .unknown, message: error.localizedDescription), config: config)
        }
    }

    private func updateAudioAnnouncement() {
        if audioWanted && !micAllowed() {
            connection.sendControl(.audioStopped(AudioStopped(reason: String(localized: "Falta el permiso de micrófono en el iPhone"))))
            audioAnnounced = false
            onAudio?(false)
            return
        }
        let running = camera.isAudioRunning
        if running && !audioAnnounced, let s = camera.audioStartedInfo {
            connection.sendControl(.audioStarted(s))
            audioAnnounced = true
            onAudio?(true)
        } else if !audioWanted && audioAnnounced {
            _ = camera.setAudio(false)
            connection.sendControl(.audioStopped(AudioStopped()))
            audioAnnounced = false
            onAudio?(false)
        } else if audioWanted && !running {
            connection.sendControl(.audioStopped(AudioStopped(reason: String(localized: "No se pudo abrir el micrófono del iPhone"))))
        }
    }

    private func failed(_ error: CameraError, config: StreamConfig) {
        Log.error("Camera failure: \(error.message)")
        camera.stop()
        onStream?(nil)
        let waitForCamera = error.code == .cameraUnavailable && !error.message.contains("Permiso")
        if retries < Self.maxRetries || waitForCamera {
            retries += 1
            let fast = retries <= Self.maxRetries
            let text = fast ? String(localized: "\(error.message). Reintentando (\(retries)/\(Self.maxRetries))…") : String(localized: "Esperando a que la cámara quede libre…")
            if fast || retries == Self.maxRetries + 1 {
                connection.sendControl(.error(ErrorMessage(code: error.code, message: text, fatal: false)))
            }
            onNotice?(text)
            // Exponential backoff (2, 4, 8, 16, 30 s): never reopen the camera in a tight loop.
            let delay = min(30.0, 2.0 * pow(2.0, Double(retries - 1)))
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.currentConfig == config else { return }
                self.startCamera(config)
            }
        } else {
            currentConfig = nil
            connection.sendControl(.error(ErrorMessage(code: error.code, message: error.message, fatal: false)))
            connection.sendControl(.streamStopped(StreamStopped(reason: error.message)))
        }
    }

    private func stopCamera(reason: String?) {
        currentConfig = nil
        let wasRunning = camera.isRunning
        camera.stop()
        connection.videoQueue.clear()
        onStream?(nil)
        if wasRunning, let reason { connection.sendControl(.streamStopped(StreamStopped(reason: reason))) }
    }

    func onCongestion() {
        camera.requestKeyframe()
        queue.async { [self] in
            if let bps = bitrate.onCongestion(nowMs: Int64(Date().timeIntervalSince1970 * 1000)) {
                Log.info("Congestion: bitrate -> \(bps / 1000) kbps")
                camera.setBitrate(bps)
            }
        }
    }

    // MARK: - Status (every 2 s)

    private func sendStatus() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if let bps = bitrate.onTick(nowMs: nowMs) { camera.setBitrate(bps) }
        if let r = camera.recorder {
            connection.sendControl(.recordingStatus(RecordingStatus(
                active: true, elapsedMs: r.elapsedMs, name: r.name, sizeBytes: r.bytesWritten,
                freeBytes: camera.storage.freeBytes(), error: r.error ?? "", width: r.width, height: r.height, fps: r.fps)))
        }
        let (fps, bps) = camera.encoderStats
        let dropped = connection.videoQueue.dropped
        let battery = BatteryMonitor.shared.snapshot
        let thermalStatus = DeviceThermal.protocolStatus()
        connection.sendControl(.deviceStatus(DeviceStatus(
            batteryPercent: battery.percent, charging: battery.charging, batteryTempDeciC: Int(Int32.min),
            thermalStatus: thermalStatus, encoderFps: Float(fps), sentBitrateBps: bps, droppedFrames: dropped)))
        onStats?(fps, bps, dropped)
        checkThermal(thermalStatus, nowMs: nowMs)
    }

    private func checkThermal(_ status: Int, nowMs: Int64) {
        guard let current = currentConfig else { return }
        let requested = previewConfig(requestedConfig ?? current)
        if status >= ThermalPolicy.severe && Date().timeIntervalSince(lastThermalWarning) > 60 {
            lastThermalWarning = Date()
            if !thermalAuto() || camera.recorder != nil {
                connection.sendControl(.error(ErrorMessage(code: .unknown,
                    message: String(localized: "El iPhone está muy caliente: considera bajar la resolución o los fps"), fatal: false)))
            }
        }
        // Never restart while recording on the phone: it would split the file.
        guard thermalAuto(), camera.recorder == nil,
              let next = thermal.evaluate(status: status, current: current, requested: requested, nowMs: nowMs) else { return }
        let text = thermal.throttled
            ? String(localized: "El iPhone se está calentando: bajando a \(ThermalPolicy.describe(next))")
            : String(localized: "Temperatura normal: vuelve \(ThermalPolicy.describe(next))")
        connection.sendControl(.error(ErrorMessage(code: .unknown, message: text, fatal: false)))
        onNotice?(text)
        startCamera(next)
    }

    // MARK: - Photos, recording, files

    private func takePhotos(_ request: TakePhoto) {
        let keep = request.destination != .desktop
        let send = request.destination != .phone
        let count = min(max(request.burst, 1), Self.maxBurst)
        for index in 0..<count {
            let done = DispatchSemaphore(value: 0)
            var result: Result<CameraStreamer.Photo, Error> = .failure(CameraError(code: .unknown, message: String(localized: "Sin respuesta")))
            camera.takePhoto { r in result = r; done.signal() }
            if done.wait(timeout: .now() + 10) == .timedOut {
                result = .failure(CameraError(code: .unknown, message: String(localized: "La cámara no respondió a tiempo")))
            }
            do {
                let photo = try result.get()
                let ref = try camera.storage.savePhoto(photo.jpeg, keepOnPhone: keep)
                connection.sendControl(.photoResult(PhotoResult(
                    requestId: request.requestId, index: index, fileId: send ? ref.id : "", name: ref.name,
                    width: photo.width, height: photo.height, sizeBytes: Int64(photo.jpeg.count), savedOnPhone: keep)))
                if send { sendFile(ref.id, offset: 0) }
            } catch {
                connection.sendControl(.photoResult(PhotoResult(requestId: request.requestId, index: index,
                                                                error: error.localizedDescription)))
                return
            }
        }
    }

    private func startRecording(_ config: RecordingConfig) {
        guard camera.recorder == nil else { return }
        let requested = requestedConfig ?? currentConfig ?? StreamConfig()
        recordingConfig = config
        startCamera(previewConfig(requested))
        if camera.recorder == nil {
            recordingConfig = nil
            connection.sendControl(.recordingStatus(RecordingStatus(active: false, error: String(localized: "No se pudo iniciar la grabación en el iPhone"))))
            startCamera(requested)
        }
    }

    private func stopRecording() {
        guard recordingConfig != nil else { return }
        recordingConfig = nil
        let rec = camera.recorder
        let elapsed = rec?.elapsedMs ?? 0
        let ref = camera.stop() // finishes the MP4 before the camera is reconfigured
        let size = ref.map { camera.storage.size($0) } ?? 0
        connection.sendControl(.recordingStatus(RecordingStatus(
            active: false, elapsedMs: elapsed, fileId: ref?.id ?? "", name: ref?.name ?? rec?.name ?? "", sizeBytes: size,
            freeBytes: camera.storage.freeBytes(),
            error: ref == nil ? String(localized: "La grabación no produjo ningún archivo") : (rec?.error ?? ""),
            width: rec?.width ?? 0, height: rec?.height ?? 0, fps: rec?.fps ?? 0)))
        if let r = requestedConfig { startCamera(r) }
    }

    /// Streams a file in 64 KiB chunks from `offset` (resume), interleaved with the video.
    private func sendFile(_ fileId: String, offset: Int64) {
        fileQueue.async { [self] in
            guard let ref = camera.storage.find(fileId) else {
                connection.sendControl(.error(ErrorMessage(code: .badRequest, message: String(localized: "El archivo ya no está disponible en el iPhone"))))
                return
            }
            do {
                let total = camera.storage.size(ref)
                let handle = try FileHandle(forReadingFrom: ref.url)
                defer { try? handle.close() }
                var pos = min(max(offset, 0), total)
                try handle.seek(toOffset: UInt64(pos))
                repeat {
                    if connection.isClosed { return }
                    let chunk = try handle.read(upToCount: WireProtocol.fileChunkSize) ?? Data()
                    let last = pos + Int64(chunk.count) >= total
                    // Wait for the chunk to leave before reading the next: bounded memory.
                    let sent = DispatchSemaphore(value: 0)
                    Task {
                        try? await connection.send(.fileChunk(FileChunk(fileId: ref.id, offset: pos, data: chunk, totalSize: total,
                                                                         last: last, name: ref.name, kind: ref.kind)))
                        sent.signal()
                    }
                    sent.wait()
                    pos += Int64(chunk.count)
                    if last || chunk.isEmpty { break }
                } while true
                if ref.deleteAfterSend { camera.storage.forget(ref.id) }
            } catch {
                connection.sendControl(.error(ErrorMessage(code: .unknown, message: String(localized: "Error enviando \(ref.name): \(error.localizedDescription)"))))
            }
        }
    }
}
#endif
