import Foundation

// Control messages of PhoneVision protocol v1 (iPhone ↔ Mac), protobuf-encoded.
// Never renumber or reuse a field: add new ones with fresh numbers.
//
// Encoding rules:
//  * "required" = always written.
//  * "always"   = always written even when it has its default value.
//  * otherwise the field is written only when it differs from its default.
// Decoding starts from the defaults, so omitted fields take the default values.

// MARK: - Enums

enum Role: Int { case unknown = 0, phone = 1, desktop = 2 }
enum VideoCodec: Int, CaseIterable { case h264 = 0, h265 = 1 }

enum ErrorCode: Int {
    case unknown = 0, versionMismatch = 1, rejected = 2, cameraUnavailable = 3, encoderFailure = 4
    case badRequest = 5, busy = 6, pairingRequired = 7, pairingFailed = 8
}

enum LensFacing: Int { case back = 0, front = 1, external = 2 }
enum FocusMode: Int, CaseIterable { case continuous = 0, locked = 1, manual = 2 }
enum ExposureMode: Int, CaseIterable { case auto = 0, manual = 1 }

enum WhiteBalance: Int, CaseIterable {
    case auto = 0, daylight = 1, cloudy = 2, incandescent = 3
    case fluorescent = 4, shade = 5, twilight = 6, warmFluorescent = 7
    /// Manual temperature (Kelvin) and tint: `CameraControls.wbKelvin` / `wbTint`.
    case manual = 8
}

enum CaptureDestination: Int, CaseIterable { case phone = 0, desktop = 1, both = 2 }

/// Video stabilisation modes (subset of AVCaptureVideoStabilizationMode the iPhone offers).
enum Stabilization: Int, CaseIterable {
    case off = 0, standard = 1, cinematic = 2, cinematicExtended = 3, cinematicExtendedEnhanced = 4, lowLatency = 5
}

private extension RawRepresentable where RawValue == Int {
    init(proto f: ProtoField, fallback: Self) { self = Self(rawValue: f.int) ?? fallback }
}

private extension ProtoWriter {
    mutating func enumField<E: RawRepresentable>(_ n: Int, _ v: E) where E.RawValue == Int { int(n, v.rawValue) }
    mutating func enumField<E: RawRepresentable & Equatable>(_ n: Int, _ v: E, default d: E) where E.RawValue == Int {
        if v != d { int(n, v.rawValue) }
    }
}

// MARK: - Handshake

struct Hello: ProtoMessage, Equatable {
    var protocolVersion: Int = WireProtocol.version   // required
    var role: Role = .desktop                         // required
    var deviceName: String = ""                       // required
    var appVersion: String = ""
    var deviceId: String = ""
    var authToken: String = ""

    func encode(to w: inout ProtoWriter) {
        w.int(1, protocolVersion)
        w.enumField(2, role)
        w.string(3, deviceName)
        w.string(4, appVersion, default: "")
        w.string(5, deviceId, default: "")
        w.string(6, authToken, default: "")
    }

    init(protocolVersion: Int = WireProtocol.version, role: Role = .desktop, deviceName: String = "",
         appVersion: String = "", deviceId: String = "", authToken: String = "") {
        self.protocolVersion = protocolVersion; self.role = role; self.deviceName = deviceName
        self.appVersion = appVersion; self.deviceId = deviceId; self.authToken = authToken
    }

    init(proto data: Data) throws {
        protocolVersion = 0
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: protocolVersion = f.int
            case 2: role = Role(proto: f, fallback: .unknown)
            case 3: deviceName = f.string
            case 4: appVersion = f.string
            case 5: deviceId = f.string
            case 6: authToken = f.string
            default: break
            }
        }
    }
}

struct HelloAck: ProtoMessage, Equatable {
    var accepted: Bool = false                        // required
    var protocolVersion: Int = WireProtocol.version   // required
    var deviceName: String = ""
    var errorCode: ErrorCode = .unknown
    var errorMessage: String = ""
    var deviceId: String = ""
    var pairingRequired: Bool = false

    init(accepted: Bool, protocolVersion: Int = WireProtocol.version, deviceName: String = "",
         errorCode: ErrorCode = .unknown, errorMessage: String = "", deviceId: String = "", pairingRequired: Bool = false) {
        self.accepted = accepted; self.protocolVersion = protocolVersion; self.deviceName = deviceName
        self.errorCode = errorCode; self.errorMessage = errorMessage; self.deviceId = deviceId
        self.pairingRequired = pairingRequired
    }

    func encode(to w: inout ProtoWriter) {
        w.bool(1, accepted)
        w.int(2, protocolVersion)
        w.string(3, deviceName, default: "")
        w.enumField(4, errorCode, default: .unknown)
        w.string(5, errorMessage, default: "")
        w.string(6, deviceId, default: "")
        w.bool(7, pairingRequired, default: false)
    }

    init(proto data: Data) throws {
        protocolVersion = 0
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: accepted = f.bool
            case 2: protocolVersion = f.int
            case 3: deviceName = f.string
            case 4: errorCode = ErrorCode(proto: f, fallback: .unknown)
            case 5: errorMessage = f.string
            case 6: deviceId = f.string
            case 7: pairingRequired = f.bool
            default: break
            }
        }
    }
}

// MARK: - Streaming

struct StreamConfig: ProtoMessage, Equatable, Hashable {
    var codec: VideoCodec = .h264
    var width: Int = 1920              // always
    var height: Int = 1080             // always
    var fps: Int = 30                  // always
    var bitrateBps: Int = 8_000_000    // always
    var keyframeIntervalSec: Int = 1   // always
    var cameraId: String = ""
    var audio: Bool = false

    init(codec: VideoCodec = .h264, width: Int = 1920, height: Int = 1080, fps: Int = 30,
         bitrateBps: Int = 8_000_000, keyframeIntervalSec: Int = 1, cameraId: String = "", audio: Bool = false) {
        self.codec = codec; self.width = width; self.height = height; self.fps = fps
        self.bitrateBps = bitrateBps; self.keyframeIntervalSec = keyframeIntervalSec
        self.cameraId = cameraId; self.audio = audio
    }

    func encode(to w: inout ProtoWriter) {
        w.enumField(1, codec, default: .h264)
        w.int(2, width)
        w.int(3, height)
        w.int(4, fps)
        w.int(5, bitrateBps)
        w.int(6, keyframeIntervalSec)
        w.string(7, cameraId, default: "")
        w.bool(8, audio, default: false)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: codec = VideoCodec(proto: f, fallback: .h264)
            case 2: width = f.int
            case 3: height = f.int
            case 4: fps = f.int
            case 5: bitrateBps = f.int
            case 6: keyframeIntervalSec = f.int
            case 7: cameraId = f.string
            case 8: audio = f.bool
            default: break
            }
        }
    }
}

struct StartStream: ProtoMessage, Equatable {
    var config = StreamConfig()   // always
    init(config: StreamConfig = StreamConfig()) { self.config = config }
    func encode(to w: inout ProtoWriter) { w.message(1, config) }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in if f.number == 1 { config = try f.message(StreamConfig.self) } }
    }
}

/// Messages without fields.
struct StopStream: ProtoMessage, Equatable {
    init() {}
    func encode(to w: inout ProtoWriter) {}
    init(proto data: Data) throws {}
}

struct RequestKeyframe: ProtoMessage, Equatable {
    init() {}
    func encode(to w: inout ProtoWriter) {}
    init(proto data: Data) throws {}
}

struct StopRecording: ProtoMessage, Equatable {
    init() {}
    func encode(to w: inout ProtoWriter) {}
    init(proto data: Data) throws {}
}

struct StreamStarted: ProtoMessage, Equatable {
    var codec: VideoCodec = .h264      // all required
    var width: Int = 0
    var height: Int = 0
    var fps: Int = 0
    var bitrateBps: Int = 0
    /// Clockwise rotation the viewer applies for an upright image.
    var sensorOrientation: Int = 0
    var cameraId: String = ""
    /// "back" | "front" | "external".
    var lensFacing: String = "back"

    init(codec: VideoCodec, width: Int, height: Int, fps: Int, bitrateBps: Int,
         sensorOrientation: Int, cameraId: String, lensFacing: String) {
        self.codec = codec; self.width = width; self.height = height; self.fps = fps
        self.bitrateBps = bitrateBps; self.sensorOrientation = sensorOrientation
        self.cameraId = cameraId; self.lensFacing = lensFacing
    }

    func encode(to w: inout ProtoWriter) {
        w.enumField(1, codec)
        w.int(2, width)
        w.int(3, height)
        w.int(4, fps)
        w.int(5, bitrateBps)
        w.int(6, sensorOrientation)
        w.string(7, cameraId)
        w.string(8, lensFacing)
    }

    init(proto data: Data) throws {
        lensFacing = ""
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: codec = VideoCodec(proto: f, fallback: .h264)
            case 2: width = f.int
            case 3: height = f.int
            case 4: fps = f.int
            case 5: bitrateBps = f.int
            case 6: sensorOrientation = f.int
            case 7: cameraId = f.string
            case 8: lensFacing = f.string
            default: break
            }
        }
    }
}

struct StreamStopped: ProtoMessage, Equatable {
    var reason = ""
    init(reason: String = "") { self.reason = reason }
    func encode(to w: inout ProtoWriter) { w.string(1, reason, default: "") }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in if f.number == 1 { reason = f.string } }
    }
}

struct SetBitrate: ProtoMessage, Equatable {
    var bitrateBps: Int   // required
    init(bitrateBps: Int) { self.bitrateBps = bitrateBps }
    func encode(to w: inout ProtoWriter) { w.int(1, bitrateBps) }
    init(proto data: Data) throws {
        bitrateBps = 0
        try ProtoReader.forEach(data) { f in if f.number == 1 { bitrateBps = f.int } }
    }
}

struct Ping: ProtoMessage, Equatable {
    var id: Int64            // required
    var senderTimeUs: Int64  // required
    init(id: Int64, senderTimeUs: Int64) { self.id = id; self.senderTimeUs = senderTimeUs }
    func encode(to w: inout ProtoWriter) {
        w.int64(1, id)
        w.int64(2, senderTimeUs)
    }
    init(proto data: Data) throws {
        id = 0; senderTimeUs = 0
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: id = f.int64
            case 2: senderTimeUs = f.int64
            default: break
            }
        }
    }
}

struct Pong: ProtoMessage, Equatable {
    var id: Int64                 // all required
    var echoSenderTimeUs: Int64
    var responderTimeUs: Int64
    init(id: Int64, echoSenderTimeUs: Int64, responderTimeUs: Int64) {
        self.id = id; self.echoSenderTimeUs = echoSenderTimeUs; self.responderTimeUs = responderTimeUs
    }
    func encode(to w: inout ProtoWriter) {
        w.int64(1, id)
        w.int64(2, echoSenderTimeUs)
        w.int64(3, responderTimeUs)
    }
    init(proto data: Data) throws {
        id = 0; echoSenderTimeUs = 0; responderTimeUs = 0
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: id = f.int64
            case 2: echoSenderTimeUs = f.int64
            case 3: responderTimeUs = f.int64
            default: break
            }
        }
    }
}

struct DeviceStatus: ProtoMessage, Equatable {
    var batteryPercent: Int = -1                 // always
    var charging: Bool = false
    /// Tenths of °C, Int32.min when unknown.
    var batteryTempDeciC: Int = Int(Int32.min)   // always
    /// Thermal status: 0 none, 1 light, 2 moderate, 3 severe, 4 critical, -1 unknown.
    var thermalStatus: Int = -1                  // always
    var encoderFps: Float = 0
    var sentBitrateBps: Int64 = 0
    var droppedFrames: Int64 = 0

    init(batteryPercent: Int = -1, charging: Bool = false, batteryTempDeciC: Int = Int(Int32.min), thermalStatus: Int = -1,
         encoderFps: Float = 0, sentBitrateBps: Int64 = 0, droppedFrames: Int64 = 0) {
        self.batteryPercent = batteryPercent; self.charging = charging; self.batteryTempDeciC = batteryTempDeciC
        self.thermalStatus = thermalStatus; self.encoderFps = encoderFps; self.sentBitrateBps = sentBitrateBps
        self.droppedFrames = droppedFrames
    }

    func encode(to w: inout ProtoWriter) {
        w.int(1, batteryPercent)
        w.bool(2, charging, default: false)
        w.int(3, batteryTempDeciC)
        w.int(4, thermalStatus)
        w.float(5, encoderFps, default: 0)
        w.int64(6, sentBitrateBps, default: 0)
        w.int64(7, droppedFrames, default: 0)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: batteryPercent = f.int
            case 2: charging = f.bool
            case 3: batteryTempDeciC = f.int
            case 4: thermalStatus = f.int
            case 5: encoderFps = f.float
            case 6: sentBitrateBps = f.int64
            case 7: droppedFrames = f.int64
            default: break
            }
        }
    }
}

struct ErrorMessage: ProtoMessage, Equatable {
    var code: ErrorCode = .unknown
    var message: String = ""
    /// True when the session cannot continue.
    var fatal: Bool = false

    init(code: ErrorCode = .unknown, message: String = "", fatal: Bool = false) {
        self.code = code; self.message = message; self.fatal = fatal
    }

    func encode(to w: inout ProtoWriter) {
        w.enumField(1, code, default: .unknown)
        w.string(2, message, default: "")
        w.bool(3, fatal, default: false)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: code = ErrorCode(proto: f, fallback: .unknown)
            case 2: message = f.string
            case 3: fatal = f.bool
            default: break
            }
        }
    }
}

// MARK: - Pairing

struct PairStart: ProtoMessage, Equatable {
    var desktopName = ""
    init(desktopName: String = "") { self.desktopName = desktopName }
    func encode(to w: inout ProtoWriter) { w.string(1, desktopName, default: "") }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in if f.number == 1 { desktopName = f.string } }
    }
}

/// One J-PAKE round. `values` are big-endian two's-complement integers (Java BigInteger).
struct PairStep: ProtoMessage, Equatable {
    var round: Int             // required
    var participantId: String  // required
    var values: [Data] = []

    init(round: Int, participantId: String, values: [Data] = []) {
        self.round = round; self.participantId = participantId; self.values = values
    }

    func encode(to w: inout ProtoWriter) {
        w.int(1, round)
        w.string(2, participantId)
        for v in values { w.bytes(3, v) }
    }

    init(proto data: Data) throws {
        round = 0; participantId = ""
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: round = f.int
            case 2: participantId = f.string
            case 3: values.append(f.data)
            default: break
            }
        }
    }
}

struct PairBind: ProtoMessage, Equatable {
    var mac = Data()
    init(mac: Data = Data()) { self.mac = mac }
    func encode(to w: inout ProtoWriter) { w.bytes(1, mac) }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in if f.number == 1 { mac = f.data } }
    }
}

struct PairResult: ProtoMessage, Equatable {
    var success: Bool        // required
    var authToken = ""
    var message = ""

    init(success: Bool, authToken: String = "", message: String = "") {
        self.success = success; self.authToken = authToken; self.message = message
    }

    func encode(to w: inout ProtoWriter) {
        w.bool(1, success)
        w.string(2, authToken, default: "")
        w.string(3, message, default: "")
    }

    init(proto data: Data) throws {
        success = false
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: success = f.bool
            case 2: authToken = f.string
            case 3: message = f.string
            default: break
            }
        }
    }
}

// MARK: - Camera control

struct CameraDescriptor: ProtoMessage, Equatable, Identifiable, Hashable {
    var id: String             // required
    var facing: LensFacing = .back
    var name: String = ""
    var focal35mm: Float = 0
    var logical: Bool = false
    var zoomPresets: [Float] = []

    init(id: String, facing: LensFacing = .back, name: String = "", focal35mm: Float = 0,
         logical: Bool = false, zoomPresets: [Float] = []) {
        self.id = id; self.facing = facing; self.name = name; self.focal35mm = focal35mm
        self.logical = logical; self.zoomPresets = zoomPresets
    }

    func encode(to w: inout ProtoWriter) {
        w.string(1, id)
        w.enumField(2, facing, default: .back)
        w.string(3, name, default: "")
        w.float(4, focal35mm, default: 0)
        w.bool(5, logical, default: false)
        for z in zoomPresets { w.float(6, z) }
    }

    init(proto data: Data) throws {
        id = ""
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: id = f.string
            case 2: facing = LensFacing(proto: f, fallback: .back)
            case 3: name = f.string
            case 4: focal35mm = f.float
            case 5: logical = f.bool
            case 6: zoomPresets += f.floats
            default: break
            }
        }
    }
}

struct ControlCapabilities: ProtoMessage, Equatable {
    var zoomMin: Float = 1            // always
    var zoomMax: Float = 1            // always
    var autoFocus = false
    var manualFocus = false
    /// Closest focus distance in diopters; 0 = fixed focus.
    var minFocusDistance: Float = 0
    var evMin = 0
    var evMax = 0
    var evStepNumerator = 1           // always
    var evStepDenominator = 1         // always
    var manualSensor = false
    var isoMin = 0
    var isoMax = 0
    var exposureMinNs: Int64 = 0
    var exposureMaxNs: Int64 = 0
    var whiteBalances: [WhiteBalance] = []
    var aeLock = false
    var awbLock = false
    var torch = false
    var ois = false
    var eis = false
    var afRegions = 0
    var aeRegions = 0
    /// Warmth/tint on top of the white balance.
    var colorGains = false
    /// Stabilisation modes the active lens/format supports (always includes off).
    var stabilizationModes: [Stabilization] = []
    var smoothFocus = false
    var faceDriven = false
    var videoHdr = false
    var lowLightBoost = false
    /// System background blur (Portrait video effect) is possible with this format.
    var portraitEffect = false

    init() {}

    func encode(to w: inout ProtoWriter) {
        w.float(1, zoomMin)
        w.float(2, zoomMax)
        w.bool(3, autoFocus, default: false)
        w.bool(4, manualFocus, default: false)
        w.float(5, minFocusDistance, default: 0)
        w.int(6, evMin, default: 0)
        w.int(7, evMax, default: 0)
        w.int(8, evStepNumerator)
        w.int(9, evStepDenominator)
        w.bool(10, manualSensor, default: false)
        w.int(11, isoMin, default: 0)
        w.int(12, isoMax, default: 0)
        w.int64(13, exposureMinNs, default: 0)
        w.int64(14, exposureMaxNs, default: 0)
        for wb in whiteBalances { w.int(15, wb.rawValue) }
        w.bool(16, aeLock, default: false)
        w.bool(17, awbLock, default: false)
        w.bool(18, torch, default: false)
        w.bool(19, ois, default: false)
        w.bool(20, eis, default: false)
        w.int(21, afRegions, default: 0)
        w.int(22, aeRegions, default: 0)
        w.bool(23, colorGains, default: false)
        for m in stabilizationModes { w.int(24, m.rawValue) }
        w.bool(25, smoothFocus, default: false)
        w.bool(26, faceDriven, default: false)
        w.bool(27, videoHdr, default: false)
        w.bool(28, lowLightBoost, default: false)
        w.bool(29, portraitEffect, default: false)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: zoomMin = f.float
            case 2: zoomMax = f.float
            case 3: autoFocus = f.bool
            case 4: manualFocus = f.bool
            case 5: minFocusDistance = f.float
            case 6: evMin = f.int
            case 7: evMax = f.int
            case 8: evStepNumerator = f.int
            case 9: evStepDenominator = f.int
            case 10: manualSensor = f.bool
            case 11: isoMin = f.int
            case 12: isoMax = f.int
            case 13: exposureMinNs = f.int64
            case 14: exposureMaxNs = f.int64
            case 15: whiteBalances += f.varints.compactMap { WhiteBalance(rawValue: Int(Int32(truncatingIfNeeded: $0))) }
            case 16: aeLock = f.bool
            case 17: awbLock = f.bool
            case 18: torch = f.bool
            case 19: ois = f.bool
            case 20: eis = f.bool
            case 21: afRegions = f.int
            case 22: aeRegions = f.int
            case 23: colorGains = f.bool
            case 24: stabilizationModes += f.varints.compactMap { Stabilization(rawValue: Int(Int32(truncatingIfNeeded: $0))) }
            case 25: smoothFocus = f.bool
            case 26: faceDriven = f.bool
            case 27: videoHdr = f.bool
            case 28: lowLightBoost = f.bool
            case 29: portraitEffect = f.bool
            default: break
            }
        }
    }
}

struct CameraCapabilities: ProtoMessage, Equatable {
    var cameras: [CameraDescriptor] = []
    var activeCameraId = ""
    var controls = ControlCapabilities()

    init(cameras: [CameraDescriptor] = [], activeCameraId: String = "", controls: ControlCapabilities = ControlCapabilities()) {
        self.cameras = cameras; self.activeCameraId = activeCameraId; self.controls = controls
    }

    func encode(to w: inout ProtoWriter) {
        for c in cameras { w.message(1, c) }
        w.string(2, activeCameraId, default: "")
        if controls != ControlCapabilities() { w.message(3, controls) }
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: cameras.append(try f.message(CameraDescriptor.self))
            case 2: activeCameraId = f.string
            case 3: controls = try f.message(ControlCapabilities.self)
            default: break
            }
        }
    }
}

/// Complete desired camera state (never a diff).
struct CameraControls: ProtoMessage, Equatable, Hashable {
    var zoomRatio: Float = 1                 // always
    var focusMode: FocusMode = .continuous
    /// Diopters (0 = infinity), MANUAL only.
    var focusDistance: Float = 0
    var exposureMode: ExposureMode = .auto
    var evIndex = 0
    var aeLock = false
    var iso = 0
    var exposureTimeNs: Int64 = 0
    var whiteBalance: WhiteBalance = .auto
    var awbLock = false
    var torch = false
    var ois = false
    var eis = false
    /// -1 bluer … +1 more yellow.
    var warmth: Float = 0
    /// -1 more magenta … +1 greener.
    var tint: Float = 0
    var stabilization: Stabilization = .off
    /// Manual white balance (whiteBalance == .manual): temperature in Kelvin and tint (-150…150).
    var wbKelvin = 5500
    var wbTint: Float = 0
    /// Slower, steadier autofocus (less "breathing" on video).
    var smoothFocus = true
    /// Focus and exposure follow detected faces.
    var faceDriven = true
    var videoHdr = false
    var lowLightBoost = false

    init() {}

    func encode(to w: inout ProtoWriter) {
        w.float(1, zoomRatio)
        w.enumField(2, focusMode, default: .continuous)
        w.float(3, focusDistance, default: 0)
        w.enumField(4, exposureMode, default: .auto)
        w.int(5, evIndex, default: 0)
        w.bool(6, aeLock, default: false)
        w.int(7, iso, default: 0)
        w.int64(8, exposureTimeNs, default: 0)
        w.enumField(9, whiteBalance, default: .auto)
        w.bool(10, awbLock, default: false)
        w.bool(11, torch, default: false)
        w.bool(12, ois, default: false)
        w.bool(13, eis, default: false)
        w.float(14, warmth, default: 0)
        w.float(15, tint, default: 0)
        w.enumField(16, stabilization, default: .off)
        w.int(17, wbKelvin, default: 5500)
        w.float(18, wbTint, default: 0)
        w.bool(19, smoothFocus, default: true)
        w.bool(20, faceDriven, default: true)
        w.bool(21, videoHdr, default: false)
        w.bool(22, lowLightBoost, default: false)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: zoomRatio = f.float
            case 2: focusMode = FocusMode(proto: f, fallback: .continuous)
            case 3: focusDistance = f.float
            case 4: exposureMode = ExposureMode(proto: f, fallback: .auto)
            case 5: evIndex = f.int
            case 6: aeLock = f.bool
            case 7: iso = f.int
            case 8: exposureTimeNs = f.int64
            case 9: whiteBalance = WhiteBalance(proto: f, fallback: .auto)
            case 10: awbLock = f.bool
            case 11: torch = f.bool
            case 12: ois = f.bool
            case 13: eis = f.bool
            case 14: warmth = f.float
            case 15: tint = f.float
            case 16: stabilization = Stabilization(proto: f, fallback: .off)
            case 17: wbKelvin = f.int
            case 18: wbTint = f.float
            case 19: smoothFocus = f.bool
            case 20: faceDriven = f.bool
            case 21: videoHdr = f.bool
            case 22: lowLightBoost = f.bool
            default: break
            }
        }
    }
}

struct SetCameraControls: ProtoMessage, Equatable {
    var controls = CameraControls()
    init(controls: CameraControls = CameraControls()) { self.controls = controls }
    func encode(to w: inout ProtoWriter) { if controls != CameraControls() { w.message(1, controls) } }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in if f.number == 1 { controls = try f.message(CameraControls.self) } }
    }
}

/// Point of the encoded frame (before display rotation), 0…1.
struct TapToFocus: ProtoMessage, Equatable {
    var x: Float   // required
    var y: Float   // required
    init(x: Float, y: Float) { self.x = x; self.y = y }
    func encode(to w: inout ProtoWriter) {
        w.float(1, x)
        w.float(2, y)
    }
    init(proto data: Data) throws {
        x = 0; y = 0
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: x = f.float
            case 2: y = f.float
            default: break
            }
        }
    }
}

/// Autofocus states reported in CameraState.
enum AfState {
    static let inactive = 0, passiveScan = 1, passiveFocused = 2, activeScan = 3
    static let focusedLocked = 4, notFocusedLocked = 5, passiveUnfocused = 6
}

struct CameraState: ProtoMessage, Equatable {
    var iso = 0
    var exposureTimeNs: Int64 = 0
    var focusDistance: Float = 0
    var afState = 0
    var zoomRatio: Float = 0
    var controls: CameraControls? = nil
    /// White balance the camera is using right now (to start the manual sliders from it).
    var kelvin = 0
    var tintValue: Float = 0
    /// System video effects currently on (changed by the user in the iPhone's Control Center).
    var portraitEffectActive = false
    var studioLightActive = false

    init() {}

    func encode(to w: inout ProtoWriter) {
        w.int(1, iso, default: 0)
        w.int64(2, exposureTimeNs, default: 0)
        w.float(3, focusDistance, default: 0)
        w.int(4, afState, default: 0)
        w.float(5, zoomRatio, default: 0)
        if let c = controls { w.message(6, c) }
        w.int(7, kelvin, default: 0)
        w.float(8, tintValue, default: 0)
        w.bool(9, portraitEffectActive, default: false)
        w.bool(10, studioLightActive, default: false)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: iso = f.int
            case 2: exposureTimeNs = f.int64
            case 3: focusDistance = f.float
            case 4: afState = f.int
            case 5: zoomRatio = f.float
            case 6: controls = try f.message(CameraControls.self)
            case 7: kelvin = f.int
            case 8: tintValue = f.float
            case 9: portraitEffectActive = f.bool
            case 10: studioLightActive = f.bool
            default: break
            }
        }
    }
}

// MARK: - Photos, recording, files

struct TakePhoto: ProtoMessage, Equatable {
    var requestId: Int                          // required
    var destination: CaptureDestination = .phone
    var burst = 1                               // always

    init(requestId: Int, destination: CaptureDestination = .phone, burst: Int = 1) {
        self.requestId = requestId; self.destination = destination; self.burst = burst
    }

    func encode(to w: inout ProtoWriter) {
        w.int(1, requestId)
        w.enumField(2, destination, default: .phone)
        w.int(3, burst)
    }

    init(proto data: Data) throws {
        requestId = 0
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: requestId = f.int
            case 2: destination = CaptureDestination(proto: f, fallback: .phone)
            case 3: burst = f.int
            default: break
            }
        }
    }
}

struct PhotoResult: ProtoMessage, Equatable, Identifiable {
    var requestId: Int    // required
    var index = 0
    var fileId = ""
    var name = ""
    var width = 0
    var height = 0
    var sizeBytes: Int64 = 0
    var savedOnPhone = false
    var error = ""

    var id: String { "\(requestId)-\(index)-\(name)" }

    init(requestId: Int, index: Int = 0, fileId: String = "", name: String = "", width: Int = 0, height: Int = 0,
         sizeBytes: Int64 = 0, savedOnPhone: Bool = false, error: String = "") {
        self.requestId = requestId; self.index = index; self.fileId = fileId; self.name = name
        self.width = width; self.height = height; self.sizeBytes = sizeBytes
        self.savedOnPhone = savedOnPhone; self.error = error
    }

    func encode(to w: inout ProtoWriter) {
        w.int(1, requestId)
        w.int(2, index, default: 0)
        w.string(3, fileId, default: "")
        w.string(4, name, default: "")
        w.int(5, width, default: 0)
        w.int(6, height, default: 0)
        w.int64(7, sizeBytes, default: 0)
        w.bool(8, savedOnPhone, default: false)
        w.string(9, error, default: "")
    }

    init(proto data: Data) throws {
        requestId = 0
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: requestId = f.int
            case 2: index = f.int
            case 3: fileId = f.string
            case 4: name = f.string
            case 5: width = f.int
            case 6: height = f.int
            case 7: sizeBytes = f.int64
            case 8: savedOnPhone = f.bool
            case 9: error = f.string
            default: break
            }
        }
    }
}

struct RecordingConfig: ProtoMessage, Equatable, Hashable {
    var codec: VideoCodec = .h264
    var width = 3840               // always
    var height = 2160              // always
    var fps = 30                   // always
    var bitrateBps = 40_000_000    // always

    init(codec: VideoCodec = .h264, width: Int = 3840, height: Int = 2160, fps: Int = 30, bitrateBps: Int = 40_000_000) {
        self.codec = codec; self.width = width; self.height = height; self.fps = fps; self.bitrateBps = bitrateBps
    }

    func encode(to w: inout ProtoWriter) {
        w.enumField(1, codec, default: .h264)
        w.int(2, width)
        w.int(3, height)
        w.int(4, fps)
        w.int(5, bitrateBps)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: codec = VideoCodec(proto: f, fallback: .h264)
            case 2: width = f.int
            case 3: height = f.int
            case 4: fps = f.int
            case 5: bitrateBps = f.int
            default: break
            }
        }
    }
}

struct StartRecording: ProtoMessage, Equatable {
    var config = RecordingConfig()
    init(config: RecordingConfig = RecordingConfig()) { self.config = config }
    func encode(to w: inout ProtoWriter) { if config != RecordingConfig() { w.message(1, config) } }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in if f.number == 1 { config = try f.message(RecordingConfig.self) } }
    }
}

struct RecordingStatus: ProtoMessage, Equatable {
    var active: Bool          // required
    var elapsedMs: Int64 = 0
    var fileId = ""
    var name = ""
    var sizeBytes: Int64 = 0
    var freeBytes: Int64 = 0
    var error = ""
    var width = 0
    var height = 0
    var fps = 0

    init(active: Bool, elapsedMs: Int64 = 0, fileId: String = "", name: String = "", sizeBytes: Int64 = 0,
         freeBytes: Int64 = 0, error: String = "", width: Int = 0, height: Int = 0, fps: Int = 0) {
        self.active = active; self.elapsedMs = elapsedMs; self.fileId = fileId; self.name = name
        self.sizeBytes = sizeBytes; self.freeBytes = freeBytes; self.error = error
        self.width = width; self.height = height; self.fps = fps
    }

    func encode(to w: inout ProtoWriter) {
        w.bool(1, active)
        w.int64(2, elapsedMs, default: 0)
        w.string(3, fileId, default: "")
        w.string(4, name, default: "")
        w.int64(5, sizeBytes, default: 0)
        w.int64(6, freeBytes, default: 0)
        w.string(7, error, default: "")
        w.int(8, width, default: 0)
        w.int(9, height, default: 0)
        w.int(10, fps, default: 0)
    }

    init(proto data: Data) throws {
        active = false
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: active = f.bool
            case 2: elapsedMs = f.int64
            case 3: fileId = f.string
            case 4: name = f.string
            case 5: sizeBytes = f.int64
            case 6: freeBytes = f.int64
            case 7: error = f.string
            case 8: width = f.int
            case 9: height = f.int
            case 10: fps = f.int
            default: break
            }
        }
    }
}

struct FileRequest: ProtoMessage, Equatable {
    var fileId: String     // required
    var offset: Int64 = 0

    init(fileId: String, offset: Int64 = 0) { self.fileId = fileId; self.offset = offset }

    func encode(to w: inout ProtoWriter) {
        w.string(1, fileId)
        w.int64(2, offset, default: 0)
    }

    init(proto data: Data) throws {
        fileId = ""
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: fileId = f.string
            case 2: offset = f.int64
            default: break
            }
        }
    }
}

struct FileChunk: ProtoMessage, Equatable {
    var fileId: String     // required
    var offset: Int64      // required
    var data = Data()
    var totalSize: Int64 = 0
    var last = false
    var name = ""
    /// "photo" or "video".
    var kind = ""

    init(fileId: String, offset: Int64, data: Data = Data(), totalSize: Int64 = 0, last: Bool = false,
         name: String = "", kind: String = "") {
        self.fileId = fileId; self.offset = offset; self.data = data; self.totalSize = totalSize
        self.last = last; self.name = name; self.kind = kind
    }

    func encode(to w: inout ProtoWriter) {
        w.string(1, fileId)
        w.int64(2, offset)
        w.bytes(3, data)
        w.int64(4, totalSize, default: 0)
        w.bool(5, last, default: false)
        w.string(6, name, default: "")
        w.string(7, kind, default: "")
    }

    init(proto bytes: Data) throws {
        fileId = ""; offset = 0
        try ProtoReader.forEach(bytes) { f in
            switch f.number {
            case 1: fileId = f.string
            case 2: offset = f.int64
            case 3: data = f.data
            case 4: totalSize = f.int64
            case 5: last = f.bool
            case 6: name = f.string
            case 7: kind = f.string
            default: break
            }
        }
    }
}

// MARK: - Audio

struct AudioStarted: ProtoMessage, Equatable {
    var sampleRate = 48_000   // always
    var channels = 1          // always
    var bitrateBps = 0
    /// AudioSpecificConfig.
    var config = Data()

    init(sampleRate: Int = 48_000, channels: Int = 1, bitrateBps: Int = 0, config: Data = Data()) {
        self.sampleRate = sampleRate; self.channels = channels; self.bitrateBps = bitrateBps; self.config = config
    }

    func encode(to w: inout ProtoWriter) {
        w.int(1, sampleRate)
        w.int(2, channels)
        w.int(3, bitrateBps, default: 0)
        w.bytes(4, config)
    }

    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: sampleRate = f.int
            case 2: channels = f.int
            case 3: bitrateBps = f.int
            case 4: config = f.data
            default: break
            }
        }
    }
}

struct AudioStopped: ProtoMessage, Equatable {
    var reason = ""
    init(reason: String = "") { self.reason = reason }
    func encode(to w: inout ProtoWriter) { w.string(1, reason, default: "") }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in if f.number == 1 { reason = f.string } }
    }
}

// MARK: - Motion (level)

/// iPhone tilt for the level guide, ~10 times per second while streaming. Degrees.
/// `roll`: rotation around the camera axis (0 = upright in portrait, clockwise positive);
/// `pitch`: camera pointing up (+) or down (−).
struct MotionState: ProtoMessage, Equatable {
    var roll: Float = 0
    var pitch: Float = 0
    init(roll: Float = 0, pitch: Float = 0) { self.roll = roll; self.pitch = pitch }
    func encode(to w: inout ProtoWriter) {
        w.float(1, roll, default: 0)
        w.float(2, pitch, default: 0)
    }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: roll = f.float
            case 2: pitch = f.float
            default: break
            }
        }
    }
}

/// Per-frame data computed on the phone from the uncompressed camera frame, sent next to the
/// video: the person mask (Vision) or the disparity map (dual camera). 8-bit, LZFSE.
struct AuxFrame: ProtoMessage, Equatable {
    static let kindNote = 0, kindPersonMask = 1, kindDisparity = 2
    var kind: Int = 0
    /// Same clock and value as `VideoPacket.captureTimeUs` of the matching frame.
    var captureTimeUs: Int64 = 0
    var width: Int = 0
    var height: Int = 0
    /// Clockwise degrees the phone already applied (0 = sensor orientation, like the video).
    var rotation: Int = 0
    /// LZFSE-compressed rows of `width` bytes.
    var data = Data()
    /// Disparity range mapped to 0…255.
    var minValue: Float = 0
    var maxValue: Float = 0
    var processingUs: Int = 0
    /// kindNote: status text (e.g. why depth is not available).
    var note: String = ""

    init(kind: Int = 0, captureTimeUs: Int64 = 0, width: Int = 0, height: Int = 0, rotation: Int = 0, data: Data = Data(),
         minValue: Float = 0, maxValue: Float = 0, processingUs: Int = 0, note: String = "") {
        self.kind = kind; self.captureTimeUs = captureTimeUs; self.width = width; self.height = height
        self.rotation = rotation; self.data = data; self.minValue = minValue; self.maxValue = maxValue
        self.processingUs = processingUs; self.note = note
    }
    func encode(to w: inout ProtoWriter) {
        w.int(1, kind, default: 0)
        w.int64(2, captureTimeUs, default: 0)
        w.int(3, width, default: 0)
        w.int(4, height, default: 0)
        w.int(5, rotation, default: 0)
        if !data.isEmpty { w.bytes(6, data) }
        w.float(7, minValue, default: 0)
        w.float(8, maxValue, default: 0)
        w.int(9, processingUs, default: 0)
        w.string(10, note, default: "")
    }
    init(proto data: Data) throws {
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: kind = f.int
            case 2: captureTimeUs = f.int64
            case 3: width = f.int
            case 4: height = f.int
            case 5: rotation = f.int
            case 6: self.data = f.data
            case 7: minValue = f.float
            case 8: maxValue = f.float
            case 9: processingUs = f.int
            case 10: note = f.string
            default: break
            }
        }
    }
}

/// What the Mac wants computed on the phone for its background effect.
struct AuxRequest: ProtoMessage, Equatable {
    var personMask = false
    var depth = false
    /// 0 fast, 1 balanced (Vision quality level).
    var quality: Int = 1
    init(personMask: Bool = false, depth: Bool = false, quality: Int = 1) {
        self.personMask = personMask; self.depth = depth; self.quality = quality
    }
    func encode(to w: inout ProtoWriter) {
        w.bool(1, personMask, default: false)
        w.bool(2, depth, default: false)
        w.int(3, quality, default: 1)
    }
    init(proto data: Data) throws {
        quality = 1
        try ProtoReader.forEach(data) { f in
            switch f.number {
            case 1: personMask = f.bool
            case 2: depth = f.bool
            case 3: quality = f.int
            default: break
            }
        }
    }
}

// MARK: - Envelope

/// The single message carried by a CONTROL frame (protobuf `oneof` in `Envelope`).
enum ControlMessage: Equatable {
    case hello(Hello)
    case helloAck(HelloAck)
    case startStream(StartStream)
    case stopStream
    case streamStarted(StreamStarted)
    case streamStopped(StreamStopped)
    case requestKeyframe
    case setBitrate(SetBitrate)
    case ping(Ping)
    case pong(Pong)
    case deviceStatus(DeviceStatus)
    case error(ErrorMessage)
    case pairStart(PairStart)
    case pairStep(PairStep)
    case pairBind(PairBind)
    case pairResult(PairResult)
    case cameraCapabilities(CameraCapabilities)
    case setCameraControls(SetCameraControls)
    case tapToFocus(TapToFocus)
    case cameraState(CameraState)
    case takePhoto(TakePhoto)
    case photoResult(PhotoResult)
    case startRecording(StartRecording)
    case stopRecording
    case recordingStatus(RecordingStatus)
    case fileRequest(FileRequest)
    case fileChunk(FileChunk)
    case audioStarted(AudioStarted)
    case audioStopped(AudioStopped)
    case motion(MotionState)
    case auxFrame(AuxFrame)
    case auxRequest(AuxRequest)
    /// A message from a newer protocol revision; receivers ignore it.
    case unknown(field: Int)

    var name: String {
        switch self {
        case .unknown(let f): return "unknown(\(f))"
        default: return String(describing: self).components(separatedBy: "(").first ?? "?"
        }
    }

    private var fieldAndBody: (Int, ProtoEncodable) {
        switch self {
        case .hello(let m): return (1, m)
        case .helloAck(let m): return (2, m)
        case .startStream(let m): return (3, m)
        case .stopStream: return (4, StopStream())
        case .streamStarted(let m): return (5, m)
        case .streamStopped(let m): return (6, m)
        case .requestKeyframe: return (7, RequestKeyframe())
        case .setBitrate(let m): return (8, m)
        case .ping(let m): return (9, m)
        case .pong(let m): return (10, m)
        case .deviceStatus(let m): return (11, m)
        case .error(let m): return (12, m)
        case .pairStart(let m): return (13, m)
        case .pairStep(let m): return (14, m)
        case .pairBind(let m): return (15, m)
        case .pairResult(let m): return (16, m)
        case .cameraCapabilities(let m): return (17, m)
        case .setCameraControls(let m): return (18, m)
        case .tapToFocus(let m): return (19, m)
        case .cameraState(let m): return (20, m)
        case .takePhoto(let m): return (21, m)
        case .photoResult(let m): return (22, m)
        case .startRecording(let m): return (23, m)
        case .stopRecording: return (24, StopRecording())
        case .recordingStatus(let m): return (25, m)
        case .fileRequest(let m): return (26, m)
        case .fileChunk(let m): return (27, m)
        case .audioStarted(let m): return (28, m)
        case .audioStopped(let m): return (29, m)
        case .motion(let m): return (30, m)
        case .auxFrame(let m): return (31, m)
        case .auxRequest(let m): return (32, m)
        case .unknown: return (0, StopStream())
        }
    }

    /// Protobuf bytes of the `Envelope`.
    func encode() -> Data {
        let (field, body) = fieldAndBody
        precondition(field > 0, "Cannot encode an unknown message")
        var w = ProtoWriter()
        w.message(field, body)
        return w.data
    }

    static func decode(_ data: Data) throws -> ControlMessage {
        var found: ControlMessage?
        var count = 0
        try ProtoReader.forEach(data) { f in
            let d = f.data
            let m: ControlMessage
            switch f.number {
            case 1: m = .hello(try Hello(proto: d))
            case 2: m = .helloAck(try HelloAck(proto: d))
            case 3: m = .startStream(try StartStream(proto: d))
            case 4: m = .stopStream
            case 5: m = .streamStarted(try StreamStarted(proto: d))
            case 6: m = .streamStopped(try StreamStopped(proto: d))
            case 7: m = .requestKeyframe
            case 8: m = .setBitrate(try SetBitrate(proto: d))
            case 9: m = .ping(try Ping(proto: d))
            case 10: m = .pong(try Pong(proto: d))
            case 11: m = .deviceStatus(try DeviceStatus(proto: d))
            case 12: m = .error(try ErrorMessage(proto: d))
            case 13: m = .pairStart(try PairStart(proto: d))
            case 14: m = .pairStep(try PairStep(proto: d))
            case 15: m = .pairBind(try PairBind(proto: d))
            case 16: m = .pairResult(try PairResult(proto: d))
            case 17: m = .cameraCapabilities(try CameraCapabilities(proto: d))
            case 18: m = .setCameraControls(try SetCameraControls(proto: d))
            case 19: m = .tapToFocus(try TapToFocus(proto: d))
            case 20: m = .cameraState(try CameraState(proto: d))
            case 21: m = .takePhoto(try TakePhoto(proto: d))
            case 22: m = .photoResult(try PhotoResult(proto: d))
            case 23: m = .startRecording(try StartRecording(proto: d))
            case 24: m = .stopRecording
            case 25: m = .recordingStatus(try RecordingStatus(proto: d))
            case 26: m = .fileRequest(try FileRequest(proto: d))
            case 27: m = .fileChunk(try FileChunk(proto: d))
            case 28: m = .audioStarted(try AudioStarted(proto: d))
            case 29: m = .audioStopped(try AudioStopped(proto: d))
            case 30: m = .motion(try MotionState(proto: d))
            case 31: m = .auxFrame(try AuxFrame(proto: d))
            case 32: m = .auxRequest(try AuxRequest(proto: d))
            default: m = .unknown(field: f.number)
            }
            found = m
            count += 1
        }
        guard count == 1, let message = found else {
            throw ProtoError("Envelope must carry exactly one message (got \(count))")
        }
        return message
    }
}
