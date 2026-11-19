import Foundation
setvbuf(stdout, nil, _IONBF, 0)

func check(_ cond: Bool, _ msg: String) { print((cond ? "PASS " : "FAIL ") + msg); if !cond { failures += 1 } }
var failures = 0

// --- Bignum sanity ---
let t0 = Date()
let m = Montgomery(modulus: JPakeParticipant.p)
check(m.pow(JPakeParticipant.g, JPakeParticipant.q) == BigUInt(1), "g^q mod p == 1")
check(m.multiply(BigUInt(3), BigUInt(5)) == BigUInt(15), "3*5 mod p")
check((BigUInt(1000) * BigUInt(1000)).mod(BigUInt(997)) == BigUInt(1000000 % 997), "mod small")
print("bignum time \(Date().timeIntervalSince(t0))s")

// --- Message vectors (re-encoded by Kotlin) ---
var caps = ControlCapabilities()
caps.zoomMin = 0.5; caps.zoomMax = 15; caps.autoFocus = true; caps.manualFocus = true; caps.minFocusDistance = 10
caps.evMin = -24; caps.evMax = 24; caps.evStepDenominator = 3; caps.manualSensor = true; caps.isoMin = 32; caps.isoMax = 3200
caps.exposureMinNs = 14000; caps.exposureMaxNs = 1_000_000_000; caps.whiteBalances = [.auto, .daylight, .cloudy]
caps.aeLock = true; caps.awbLock = true; caps.torch = true; caps.eis = true; caps.afRegions = 1; caps.aeRegions = 1
var ctl = CameraControls(); ctl.zoomRatio = 2.5; ctl.focusMode = .manual; ctl.focusDistance = 1.5; ctl.exposureMode = .manual
ctl.iso = 400; ctl.exposureTimeNs = 16_666_666; ctl.whiteBalance = .cloudy; ctl.torch = true; ctl.evIndex = -3
var st = CameraState(); st.iso = 100; st.exposureTimeNs = 1000; st.afState = 2; st.zoomRatio = 1; st.controls = CameraControls()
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
]
let mode = CommandLine.arguments.dropFirst().first ?? "all"
let javaBin = "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java"
let javaDir = CommandLine.arguments[2] // folder with cp.txt and the compiled Harness
let cp = (try! String(contentsOfFile: javaDir + "/cp.txt", encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines) + ":" + javaDir

func runJava(_ args: [String]) -> (Process, FileHandle, FileHandle) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: javaBin)
    p.arguments = ["-cp", cp, "Harness"] + args
    let inPipe = Pipe(), outPipe = Pipe()
    p.standardInput = inPipe; p.standardOutput = outPipe
    try! p.run()
    return (p, inPipe.fileHandleForWriting, outPipe.fileHandleForReading)
}

final class LineReader {
    let h: FileHandle; var buf = Data()
    init(_ h: FileHandle) { self.h = h }
    func line() -> String? {
        while true {
            if let i = buf.firstIndex(of: 10) { let l = buf[buf.startIndex..<i]; buf = Data(buf[(i + 1)...]); return String(decoding: l, as: UTF8.self) }
            let d = h.availableData; if d.isEmpty { return nil }; buf.append(d)
        }
    }
}

if mode == "all" || mode == "vectors" {
    let (p, w, r) = runJava(["roundtrip"])
    let reader = LineReader(r)
    for msg in msgs {
        let hex = msg.encode().hex
        w.write((hex + "\n").data(using: .utf8)!)
        let reply = reader.line() ?? "EOF"
        let kotlinHex = String(reply.split(separator: " ").first ?? "")
        check(kotlinHex == hex, "bytes \(msg.name): \(reply.dropFirst(kotlinHex.count).prefix(150))")
        if kotlinHex != hex { print("   swift  \(hex)\n   kotlin \(kotlinHex)") }
        // And Swift decodes Kotlin's bytes back to the same value.
        if let d = Data(hex: kotlinHex), let back = try? ControlMessage.decode(d) { check(back == msg, "decode \(msg.name)") }
    }
    try? w.close(); p.waitUntilExit()
}

final class PipeIO: MessageIO {
    let w: FileHandle; let r: LineReader
    init(w: FileHandle, r: LineReader) { self.w = w; self.r = r }
    func send(_ message: ControlMessage) async throws { w.write((message.encode().hex + "\n").data(using: .utf8)!) }
    func receive() async throws -> ControlMessage {
        guard let l = r.line(), let d = Data(hex: l) else { throw PairingError("EOF") }
        return try ControlMessage.decode(d)
    }
}

func pairing(swiftRole: Role, swiftPin: String, javaPin: String, swiftFp: String, javaFp: String) async -> (Bool, Int32) {
    let (p, w, r) = runJava([swiftRole == .phone ? "desktop" : "phone", javaPin, javaFp])
    let io = PipeIO(w: w, r: LineReader(r))
    var ok = false
    let start = Date()
    do {
        if swiftRole == .phone {
            guard case .pairStart = try await io.receive() else { throw PairingError("expected PairStart") }
            let t = try await PairingFlow.phone(io: io, pin: swiftPin, ownFingerprint: swiftFp) { "token-from-swift" }
            print("   swift phone issued \(t)"); ok = true
        } else {
            let t = try await PairingFlow.desktop(io: io, desktopName: "SwiftMac", phoneFingerprintSeen: swiftFp) { swiftPin }
            print("   swift desktop got \(t)"); ok = (t == "token-from-java")
        }
    } catch { print("   swift error: \(error.localizedDescription)") }
    try? w.close(); p.waitUntilExit()
    print("   (\(String(format: "%.2f", Date().timeIntervalSince(start)))s)")
    return (ok, p.terminationStatus)
}

if mode == "all" || mode == "pair" {
    let fp = "AABBCCDDEEFF00112233445566778899AABBCCDDEEFF00112233445566778899"
    for _ in 0..<3 {
        var (ok, js) = await pairing(swiftRole: .phone, swiftPin: "123456", javaPin: "123456", swiftFp: fp, javaFp: fp)
        check(ok && js == 0, "Swift phone <-> Kotlin desktop, same PIN")
        (ok, js) = await pairing(swiftRole: .desktop, swiftPin: "000917", javaPin: "000917", swiftFp: fp, javaFp: fp)
        check(ok && js == 0, "Swift desktop <-> Kotlin phone, same PIN")
    }
    var (ok, js) = await pairing(swiftRole: .phone, swiftPin: "123456", javaPin: "654321", swiftFp: fp, javaFp: fp)
    check(!ok && js != 0, "wrong PIN rejected (Swift phone)")
    (ok, js) = await pairing(swiftRole: .desktop, swiftPin: "123456", javaPin: "123450", swiftFp: fp, javaFp: fp)
    check(!ok && js != 0, "wrong PIN rejected (Swift desktop)")
    (ok, js) = await pairing(swiftRole: .desktop, swiftPin: "123456", javaPin: "123456", swiftFp: fp, javaFp: "11" + fp.dropFirst(2))
    check(!ok && js != 0, "MITM fingerprint mismatch rejected")
}
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
