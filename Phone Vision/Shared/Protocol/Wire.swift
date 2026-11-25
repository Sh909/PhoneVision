import Foundation
import CoreMedia

/// Wire-level constants of the PhoneVision protocol (iPhone ↔ Mac).
enum WireProtocol {
    static let version = 1
    /// Plain TCP on the iPhone loopback, reached from the Mac through usbmuxd (cable).
    static let usbPort: UInt16 = 47800
    /// TLS on every interface; requires pairing.
    static let wifiPort: UInt16 = 47801
    static let serviceType = "_phonevision._tcp"
    static let fileChunkSize = 64 * 1024
    static let maxFramePayload = 16 * 1024 * 1024
    static let frameHeaderSize = 5
    static let appVersion = "1.0-apple"
}

enum FrameType: UInt8 {
    case control = 1
    case video = 2
    case audio = 3
}

/// Microseconds on the host monotonic clock (mach_absolute_time), the clock AVFoundation uses
/// for capture timestamps, so packet times and Ping/Pong times share the same base.
@inline(__always) func monotonicTimeUs() -> Int64 {
    Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000)
}

// MARK: - Safe numeric conversions
// Camera values (times, ISO, temperatures) can be invalid/NaN for a moment, e.g. while the
// capture format changes; Int(NaN) traps. These return 0 instead.

extension CMTime {
    var safeMicroseconds: Int64 { isNumeric ? Int64(clamping: CMTimeGetSeconds(self) * 1_000_000) : 0 }
    var safeNanoseconds: Int64 { isNumeric ? Int64(clamping: CMTimeGetSeconds(self) * 1_000_000_000) : 0 }
}

extension Int64 {
    init<F: BinaryFloatingPoint>(clamping v: F) {
        if !v.isFinite { self = 0 }
        else if v >= F(Int64.max) { self = .max }
        else if v <= F(Int64.min) { self = .min }
        else { self = Int64(v) }
    }
}

extension Int {
    init<F: BinaryFloatingPoint>(safe v: F) { self = Int(Int64(clamping: v)) }
}

// MARK: - Big-endian helpers

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func readBE<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        var v: T = 0
        let start = startIndex + offset
        for i in 0..<MemoryLayout<T>.size { v = v << 8 | T(self[start + i]) }
        return v
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        var out = Data()
        var it = hex.makeIterator()
        while let a = it.next() {
            guard let b = it.next(), let v = UInt8(String([a, b]), radix: 16) else { return nil }
            out.append(v)
        }
        self = out
    }
}

enum FrameCodec {
    static func header(_ type: FrameType, length: Int) -> Data {
        var d = Data(capacity: WireProtocol.frameHeaderSize)
        d.append(type.rawValue)
        d.appendBE(UInt32(length))
        return d
    }

    static func encode(_ type: FrameType, _ payload: Data) -> Data {
        var d = header(type, length: payload.count)
        d.append(payload)
        return d
    }

    /// Validates a 5-byte header. Unknown types or oversized lengths are protocol errors.
    static func parseHeader(_ h: Data) throws -> (FrameType, Int) {
        guard h.count == WireProtocol.frameHeaderSize else { throw ProtoError("Bad frame header") }
        guard let type = FrameType(rawValue: h[h.startIndex]) else {
            throw ProtoError("Unknown frame type \(h[h.startIndex])")
        }
        let length = Int(h.readBE(UInt32.self, at: 1))
        guard length <= WireProtocol.maxFramePayload else { throw ProtoError("Invalid frame length \(length)") }
        return (type, length)
    }
}

/// One encoded access unit (Annex-B with start codes) or one raw AAC frame.
///
/// Layout (big-endian): u8 version=1, u8 flags (bit0 KEYFRAME, bit1 CONFIG), u16 reserved,
/// u32 sequence, i64 ptsUs, i64 captureTimeUs, i64 sendTimeUs, payload.
struct VideoPacket {
    static let version: UInt8 = 1
    static let headerSize = 32
    static let flagKeyframe: UInt8 = 1
    static let flagConfig: UInt8 = 2

    var flags: UInt8
    var sequence: UInt32
    var ptsUs: Int64
    var captureTimeUs: Int64
    var sendTimeUs: Int64
    var data: Data

    var isKeyframe: Bool { flags & Self.flagKeyframe != 0 }
    var isConfig: Bool { flags & Self.flagConfig != 0 }

    func encode() -> Data {
        var d = Data(capacity: Self.headerSize + data.count)
        d.append(Self.version)
        d.append(flags)
        d.append(0)
        d.append(0)
        d.appendBE(sequence)
        d.appendBE(ptsUs)
        d.appendBE(captureTimeUs)
        d.appendBE(sendTimeUs)
        d.append(data)
        return d
    }

    static func decode(_ bytes: Data) throws -> VideoPacket {
        guard bytes.count >= headerSize else { throw ProtoError("Video packet too short: \(bytes.count)") }
        let base = bytes.startIndex
        guard bytes[base] == version else { throw ProtoError("Unsupported video packet version \(bytes[base])") }
        return VideoPacket(
            flags: bytes[base + 1],
            sequence: bytes.readBE(UInt32.self, at: 4),
            ptsUs: bytes.readBE(Int64.self, at: 8),
            captureTimeUs: bytes.readBE(Int64.self, at: 16),
            sendTimeUs: bytes.readBE(Int64.self, at: 24),
            data: bytes.subdata(in: (base + headerSize)..<bytes.endIndex)
        )
    }
}

// MARK: - NAL units

enum NalUnits {
    /// NAL unit payload ranges (after each start code) of an Annex-B buffer.
    static func split(_ data: Data) -> [Range<Int>] {
        var starts: [(codeStart: Int, nalStart: Int)] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var i = 0
            while i + 2 < n {
                if p[i] == 0 && p[i + 1] == 0 {
                    if p[i + 2] == 1 {
                        starts.append((i, i + 3)); i += 3; continue
                    }
                    if i + 3 < n && p[i + 2] == 0 && p[i + 3] == 1 {
                        starts.append((i, i + 4)); i += 4; continue
                    }
                }
                i += 1
            }
        }
        var ranges: [Range<Int>] = []
        for (k, s) in starts.enumerated() {
            var end = k + 1 < starts.count ? starts[k + 1].codeStart : data.count
            // Trailing zero bytes belong to the next start code (or are padding).
            while end > s.nalStart && data[data.startIndex + end - 1] == 0 && k + 1 < starts.count { end -= 1 }
            if end > s.nalStart { ranges.append(s.nalStart..<end) }
        }
        return ranges
    }

    static func h264Type(_ first: UInt8) -> Int { Int(first & 0x1F) }
    static func h265Type(_ first: UInt8) -> Int { Int((first >> 1) & 0x3F) }

    // H.264
    static let h264Idr = 5, h264Sps = 7, h264Pps = 8, h264Aud = 9, h264Sei = 6
    // H.265
    static let h265Vps = 32, h265Sps = 33, h265Pps = 34, h265Aud = 35
}

// MARK: - Clock sync and meters

/// NTP-style estimate of `remote − local` from Ping/Pong; the minimum-RTT sample of the last
/// 16 wins (least queueing asymmetry).
final class ClockSync {
    private var samples: [(rtt: Int64, offset: Int64)] = []
    private let window: Int
    private(set) var offsetUs: Int64?
    private(set) var lastRttUs: Int64?

    init(window: Int = 16) { self.window = window }

    func addSample(localSendUs: Int64, remoteUs: Int64, localReceiveUs: Int64) {
        let rtt = localReceiveUs - localSendUs
        guard rtt >= 0 else { return }
        samples.append((rtt, remoteUs - (localSendUs + localReceiveUs) / 2))
        if samples.count > window { samples.removeFirst(samples.count - window) }
        lastRttUs = rtt
        offsetUs = samples.min { $0.rtt < $1.rtt }?.offset
    }

    func remoteToLocal(_ remoteUs: Int64) -> Int64? { offsetUs.map { remoteUs - $0 } }
    func localToRemote(_ localUs: Int64) -> Int64? { offsetUs.map { localUs + $0 } }

    func reset() {
        samples.removeAll()
        offsetUs = nil
        lastRttUs = nil
    }
}

/// Events and bytes per second over a sliding window.
final class RateMeter {
    private var events: [(t: Int64, bytes: Int)] = []
    private let windowUs: Int64

    init(windowUs: Int64 = 1_000_000) { self.windowUs = windowUs }

    func record(_ nowUs: Int64, bytes: Int = 0) {
        events.append((nowUs, bytes))
        trim(nowUs)
    }

    private func trim(_ nowUs: Int64) {
        let cutoff = nowUs - 2 * windowUs
        if let idx = events.firstIndex(where: { $0.t >= cutoff }), idx > 0 { events.removeFirst(idx) }
        else if let last = events.last, last.t < cutoff { events.removeAll() }
    }

    func eventsPerSecond(_ nowUs: Int64) -> Double {
        let recent = events.filter { $0.t > nowUs - windowUs }
        return Double(recent.count) * 1_000_000 / Double(windowUs)
    }

    func bitsPerSecond(_ nowUs: Int64) -> Int64 {
        let bytes = events.filter { $0.t > nowUs - windowUs }.reduce(0) { $0 + $1.bytes }
        return Int64(bytes) * 8 * 1_000_000 / windowUs
    }

    func reset() { events.removeAll() }
}

/// Average of the most recent latency samples.
final class LatencyStats {
    private var values: [Double] = []
    private let capacity: Int
    init(capacity: Int = 60) { self.capacity = capacity }

    func record(_ ms: Double) {
        values.append(ms)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    var averageMs: Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
    func reset() { values.removeAll() }
}

/// Fingerprints: SHA-256 of the DER certificate, uppercase hex.
enum Fingerprint {
    static func short(_ fp: String) -> String { String(fp.prefix(12)) }

    /// "A1B2 C3D4 E5F6 0789" (first 16 digits).
    static func display(_ fp: String) -> String {
        let s = Array(fp.prefix(16))
        return stride(from: 0, to: s.count, by: 4).map { String(s[$0..<min($0 + 4, s.count)]) }.joined(separator: " ")
    }
}
