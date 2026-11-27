import Foundation
setvbuf(stdout, nil, _IONBF, 0)

// PhoneVision protocol and pairing self-tests (iPhone ↔ Mac, all in Swift). Run: Tests/Protocol/run.sh

var failures = 0
func check(_ cond: Bool, _ msg: String) { print((cond ? "PASS " : "FAIL ") + msg); if !cond { failures += 1 } }

// --- Bignum / group sanity ---
let m = Montgomery(modulus: JPakeParticipant.p)
check(m.pow(JPakeParticipant.g, JPakeParticipant.q) == BigUInt(1), "g^q mod p == 1")
check(m.multiply(BigUInt(3), BigUInt(5)) == BigUInt(15), "3·5 mod p")
check((BigUInt(1000) * BigUInt(1000)).mod(BigUInt(997)) == BigUInt(1000000 % 997), "mod small")

// --- Every message type: encode → decode gives the same value ---
var caps = ControlCapabilities()
caps.zoomMin = 0.5; caps.zoomMax = 15; caps.autoFocus = true; caps.manualFocus = true; caps.minFocusDistance = 10
caps.evMin = -24; caps.evMax = 24; caps.evStepDenominator = 3; caps.manualSensor = true; caps.isoMin = 32; caps.isoMax = 3200
caps.exposureMinNs = 14000; caps.exposureMaxNs = 1_000_000_000; caps.whiteBalances = [.auto, .daylight, .cloudy]
caps.stabilizationModes = [.off, .standard, .lowLatency]; caps.smoothFocus = true; caps.videoHdr = true; caps.portraitEffect = true
caps.aeLock = true; caps.awbLock = true; caps.torch = true; caps.eis = true; caps.afRegions = 1; caps.aeRegions = 1
var ctl = CameraControls(); ctl.zoomRatio = 2.5; ctl.focusMode = .manual; ctl.focusDistance = 1.5; ctl.exposureMode = .manual
ctl.stabilization = .cinematicExtended; ctl.wbKelvin = 3200; ctl.wbTint = -12.5; ctl.smoothFocus = false; ctl.faceDriven = false; ctl.videoHdr = true; ctl.lowLightBoost = true
ctl.iso = 400; ctl.exposureTimeNs = 16_666_666; ctl.whiteBalance = .cloudy; ctl.torch = true; ctl.evIndex = -3
var st = CameraState(); st.iso = 100; st.exposureTimeNs = 1000; st.afState = 2; st.zoomRatio = 1; st.controls = CameraControls(); st.kelvin = 5100; st.tintValue = 3; st.portraitEffectActive = true
let msgs: [ControlMessage] = [
    .hello(Hello(deviceName: "Mac", appVersion: "1.0", deviceId: "abc", authToken: "")),
    .hello(Hello(protocolVersion: 1, role: .desktop, deviceName: "")),
    .helloAck(HelloAck(accepted: false, deviceName: "iPhone", errorCode: .pairingRequired, errorMessage: "x", deviceId: "FP", pairingRequired: true)),
    .helloAck(HelloAck(accepted: true)),
    .startStream(StartStream()),
    .startStream(StartStream(config: StreamConfig(codec: .h265, width: 3840, height: 2160, fps: 60, bitrateBps: 20_000_000, keyframeIntervalSec: 2, cameraId: "cam", audio: true))),
    .stopStream, .requestKeyframe, .stopRecording,
    .streamStarted(StreamStarted(codec: .h264, width: 1920, height: 1080, fps: 30, bitrateBps: 8_000_000, sensorOrientation: 0, cameraId: "", lensFacing: "")),
    .streamStarted(StreamStarted(codec: .h265, width: 1280, height: 720, fps: 60, bitrateBps: 1, sensorOrientation: 270, cameraId: "x", lensFacing: "front")),
    .streamStopped(StreamStopped(reason: "bye")), .streamStopped(StreamStopped()),
    .setBitrate(SetBitrate(bitrateBps: 0)),
    .ping(Ping(id: 0, senderTimeUs: 0)), .ping(Ping(id: 7, senderTimeUs: 123456789012)),
    .pong(Pong(id: 7, echoSenderTimeUs: -5, responderTimeUs: 99)),
    .deviceStatus(DeviceStatus()), .deviceStatus(DeviceStatus(batteryPercent: 80, charging: true, batteryTempDeciC: 312, thermalStatus: 2, encoderFps: 29.5, sentBitrateBps: 8_000_000, droppedFrames: 3)),
    .error(ErrorMessage(code: .encoderFailure, message: "m", fatal: true)), .error(ErrorMessage()),
    .pairStart(PairStart(desktopName: "PC")),
    .pairStep(PairStep(round: 1, participantId: "p", values: [Data([0x00, 0x80]), Data([0x7f])])),
    .pairBind(PairBind(mac: Data([1, 2, 3]))), .pairResult(PairResult(success: false)), .pairResult(PairResult(success: true, authToken: "t", message: "ok")),
    .cameraCapabilities(CameraCapabilities(cameras: [CameraDescriptor(id: "0", facing: .front, name: "Frontal", focal35mm: 26, logical: true, zoomPresets: [0.5, 1, 3]), CameraDescriptor(id: "")], activeCameraId: "0", controls: caps)),
    .cameraCapabilities(CameraCapabilities()),
    .setCameraControls(SetCameraControls(controls: ctl)), .setCameraControls(SetCameraControls()),
    .tapToFocus(TapToFocus(x: 0, y: 0.75)),
    .cameraState(st), .cameraState(CameraState()),
    .takePhoto(TakePhoto(requestId: 0)), .takePhoto(TakePhoto(requestId: 3, destination: .both, burst: 5)),
    .photoResult(PhotoResult(requestId: 0)), .photoResult(PhotoResult(requestId: 1, index: 2, fileId: "f", name: "n.jpg", width: 4032, height: 3024, sizeBytes: 123456, savedOnPhone: true, error: "")),
    .startRecording(StartRecording()), .startRecording(StartRecording(config: RecordingConfig(codec: .h265, width: 1920, height: 1080, fps: 60, bitrateBps: 1))),
    .recordingStatus(RecordingStatus(active: false)), .recordingStatus(RecordingStatus(active: true, elapsedMs: 1000, fileId: "a", name: "b", sizeBytes: 5, freeBytes: 6, error: "", width: 3840, height: 2160, fps: 30)),
    .fileRequest(FileRequest(fileId: "x")), .fileRequest(FileRequest(fileId: "", offset: 65536)),
    .fileChunk(FileChunk(fileId: "x", offset: 0)), .fileChunk(FileChunk(fileId: "x", offset: 65536, data: Data([9, 9]), totalSize: 70000, last: true, name: "v.mp4", kind: "video")),
    .audioStarted(AudioStarted()), .audioStarted(AudioStarted(sampleRate: 44100, channels: 2, bitrateBps: 128000, config: Data([0x11, 0x88]))),
    .audioStopped(AudioStopped()), .audioStopped(AudioStopped(reason: "perm")),
    .motion(MotionState()), .motion(MotionState(roll: -3.5, pitch: 12)),
    .auxFrame(AuxFrame()), .auxFrame(AuxFrame(kind: 2, captureTimeUs: 123_456_789, width: 320, height: 180, rotation: 90, data: Data([1, 2, 3]), minValue: 0.25, maxValue: 1.5, processingUs: 9000, note: "x")),
    .auxRequest(AuxRequest()), .auxRequest(AuxRequest(personMask: true, depth: true, quality: 0)),
    .setCameraControls(SetCameraControls(controls: { var c = CameraControls(); c.whiteBalance = .manual; c.wbKelvin = 2800; return c }())),
]
for msg in msgs {
    let back = try? ControlMessage.decode(msg.encode())
    check(back == msg, "roundtrip \(msg.name)")
}
let pkt = VideoPacket(flags: VideoPacket.flagKeyframe, sequence: 42, ptsUs: 1, captureTimeUs: -2, sendTimeUs: 3, data: Data([0, 0, 0, 1, 0x65]))
if let back = try? VideoPacket.decode(pkt.encode()) {
    check(back.sequence == 42 && back.isKeyframe && back.captureTimeUs == -2 && back.data == pkt.data, "VideoPacket roundtrip")
} else { check(false, "VideoPacket roundtrip") }
check((try? FrameCodec.parseHeader(FrameCodec.header(.video, length: 100)))?.1 == 100, "frame header")
check((try? FrameCodec.parseHeader(Data([9, 0, 0, 0, 1]))) == nil, "unknown frame type rejected")

// --- PIN pairing over an in-memory channel ---
final class Pipe: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ControlMessage] = []
    private var waiter: CheckedContinuation<ControlMessage, Error>?
    func put(_ m: ControlMessage) {
        lock.lock()
        if let w = waiter { waiter = nil; lock.unlock(); w.resume(returning: m); return }
        items.append(m); lock.unlock()
    }
    func take() async throws -> ControlMessage {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            if !items.isEmpty { let m = items.removeFirst(); lock.unlock(); c.resume(returning: m) }
            else { waiter = c; lock.unlock() }
        }
    }
}
final class End: MessageIO, @unchecked Sendable {
    let inbox: Pipe, outbox: Pipe
    init(_ i: Pipe, _ o: Pipe) { inbox = i; outbox = o }
    func send(_ message: ControlMessage) async throws { outbox.put(message) }
    func receive() async throws -> ControlMessage { try await inbox.take() }
}

func pair(phonePin: String, macPin: String, phoneFp: String, macSeesFp: String) async -> (String?, String?) {
    let a = Pipe(), b = Pipe()
    let phoneEnd = End(a, b), macEnd = End(b, a)
    async let phone: String? = {
        guard case .pairStart = try? await phoneEnd.receive() else { return nil }
        return try? await PairingFlow.phone(io: phoneEnd, pin: phonePin, ownFingerprint: phoneFp) { "token-123" }
    }()
    async let mac: String? = try? await PairingFlow.desktop(io: macEnd, desktopName: "Mac", phoneFingerprintSeen: macSeesFp) { macPin }
    return await (phone, mac)
}

let fp = String(repeating: "AB", count: 32)
let t0 = Date()
var (p, d) = await pair(phonePin: "123456", macPin: "123456", phoneFp: fp, macSeesFp: fp)
check(p == "token-123" && d == "token-123", String(format: "pairing with the right PIN (%.2f s)", Date().timeIntervalSince(t0)))
(p, d) = await pair(phonePin: "123456", macPin: "654321", phoneFp: fp, macSeesFp: fp)
check(p == nil && d == nil, "wrong PIN rejected")
(p, d) = await pair(phonePin: "000001", macPin: "000001", phoneFp: fp, macSeesFp: "11" + fp.dropFirst(2))
check(p == nil && d == nil, "man in the middle (different certificate) rejected")

// MARK: Timeouts (a body that ignores cancellation, like an NWConnection stuck in .preparing)
let timeoutStart = Date()
var timedOut = false
do {
    _ = try await withTimeout(0.3, "timeout") {
        try await withCheckedThrowingContinuation { (_: CheckedContinuation<Int, Error>) in }  // never resumes
    }
} catch let e as TransportError { timedOut = e.message == "timeout" }
check(timedOut && Date().timeIntervalSince(timeoutStart) < 2, "timeout returns even if the body ignores cancellation")
let quick = try? await withTimeout(2, "timeout") { 42 }
check(quick == 42, "timeout passes the result through")

// MARK: Tap to focus on a fixed canvas (geometry)
func near(_ a: (Double, Double)?, _ b: (Double, Double), _ eps: Double = 0.005) -> Bool {
    guard let a else { return false }
    return abs(a.0 - b.0) < eps && abs(a.1 - b.1) < eps
}
// 1920×1080 landscape canvas, 1000×600 view → canvas 1000×562.5 at y 18.75.
// Portrait iPhone (sensor 1920×1080, rotation 90), fitted: picture 316.4×562.5 centred at x 341.8.
let g1 = FrameGeometry.viewToCanvasFrame(px: 500, py: 300, viewW: 1000, viewH: 600, canvasW: 1920, canvasH: 1080, fill: false,
                                         frameW: 1920, frameH: 1080, rotation: 90)
check(near(g1, (0.5, 0.5)), "canvas tap: centre of a fitted portrait picture")
let g2 = FrameGeometry.viewToCanvasFrame(px: 342.5, py: 19.5, viewW: 1000, viewH: 600, canvasW: 1920, canvasH: 1080, fill: false,
                                         frameW: 1920, frameH: 1080, rotation: 90)
check(near(g2, (0, 1), 0.01), "canvas tap: top-left of the upright picture is the sensor's (0, 1) at 90°")
check(FrameGeometry.viewToCanvasFrame(px: 100, py: 300, viewW: 1000, viewH: 600, canvasW: 1920, canvasH: 1080, fill: false,
                                      frameW: 1920, frameH: 1080, rotation: 90) == nil, "canvas tap: the blurred side band is ignored")
check(FrameGeometry.viewToCanvasFrame(px: 500, py: 5, viewW: 1000, viewH: 600, canvasW: 1920, canvasH: 1080, fill: false,
                                      frameW: 1920, frameH: 1080, rotation: 90) == nil, "canvas tap: outside the canvas is ignored")
// Filled: the portrait picture is 1920 wide on the canvas (3413 tall, cropped); top edge centre → v ≈ 0.342.
let g3 = FrameGeometry.viewToCanvasFrame(px: 500, py: 18.75, viewW: 1000, viewH: 600, canvasW: 1920, canvasH: 1080, fill: true,
                                         frameW: 1920, frameH: 1080, rotation: 90)
check(near(g3, (0.3418, 0.5), 0.01), "canvas tap: filled portrait picture, top edge centre")
// Same aspect, no rotation: identity.
let g4 = FrameGeometry.viewToCanvasFrame(px: 250, py: 159.375, viewW: 1000, viewH: 600, canvasW: 1920, canvasH: 1080, fill: false,
                                         frameW: 1920, frameH: 1080, rotation: 0)
check(near(g4, (0.25, 0.25)), "canvas tap: landscape picture on a landscape canvas is identity")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
