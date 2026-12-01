#if os(macOS)
import Foundation

// RTMP building blocks shared by the client and the test server (Tests/Live): AMF0 values and
// the chunk stream (reading and writing messages).

/// AMF0 value (the subset RTMP commands use).
enum AMF0: Equatable {
    case number(Double)
    case bool(Bool)
    case string(String)
    case object([(String, AMF0)])
    case ecmaArray([(String, AMF0)])
    case null
    case undefined

    static func == (a: AMF0, b: AMF0) -> Bool {
        switch (a, b) {
        case (.number(let x), .number(let y)): return x == y
        case (.bool(let x), .bool(let y)): return x == y
        case (.string(let x), .string(let y)): return x == y
        case (.null, .null), (.undefined, .undefined): return true
        case (.object(let x), .object(let y)), (.ecmaArray(let x), .ecmaArray(let y)):
            return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var number: Double? { if case .number(let n) = self { return n }; return nil }

    /// A property of an object or ECMA array.
    subscript(key: String) -> AMF0? {
        switch self {
        case .object(let p), .ecmaArray(let p): return p.first { $0.0 == key }?.1
        default: return nil
        }
    }

    func encode(into d: inout Data) {
        switch self {
        case .number(let n):
            d.append(0)
            d.appendBE(n.bitPattern)
        case .bool(let b):
            d.append(1)
            d.append(b ? 1 : 0)
        case .string(let s):
            let bytes = Data(s.utf8)
            d.append(2)
            d.appendBE(UInt16(min(bytes.count, 0xFFFF)))
            d.append(bytes.prefix(0xFFFF))
        case .object(let props):
            d.append(3)
            Self.properties(props, into: &d)
        case .ecmaArray(let props):
            d.append(8)
            d.appendBE(UInt32(props.count))
            Self.properties(props, into: &d)
        case .null:
            d.append(5)
        case .undefined:
            d.append(6)
        }
    }

    private static func properties(_ props: [(String, AMF0)], into d: inout Data) {
        for (k, v) in props {
            let key = Data(k.utf8)
            d.appendBE(UInt16(key.count))
            d.append(key)
            v.encode(into: &d)
        }
        d.append(contentsOf: [0, 0, 9])   // object end
    }

    static func encode(_ values: [AMF0]) -> Data {
        var d = Data()
        for v in values { v.encode(into: &d) }
        return d
    }

    /// Decodes a sequence of values (a command message body). Unknown types stop decoding.
    static func decode(_ data: Data) -> [AMF0] {
        var r = Reader(data)
        var out: [AMF0] = []
        while r.remaining > 0, let v = r.value() { out.append(v) }
        return out
    }

    private struct Reader {
        let d: Data
        var i: Int
        init(_ d: Data) { self.d = d; i = d.startIndex }
        var remaining: Int { d.endIndex - i }

        mutating func u8() -> UInt8? { guard remaining >= 1 else { return nil }; defer { i += 1 }; return d[i] }
        mutating func u16() -> Int? { guard remaining >= 2 else { return nil }; defer { i += 2 }; return Int(d[i]) << 8 | Int(d[i + 1]) }
        mutating func u32() -> Int? {
            guard remaining >= 4 else { return nil }
            defer { i += 4 }
            return Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
        }
        mutating func str(_ n: Int) -> String? {
            guard remaining >= n else { return nil }
            defer { i += n }
            return String(decoding: d[i..<(i + n)], as: UTF8.self)
        }

        mutating func props() -> [(String, AMF0)]? {
            var out: [(String, AMF0)] = []
            while true {
                guard let n = u16() else { return nil }
                if n == 0 {
                    guard u8() == 9 else { return nil }
                    return out
                }
                guard let k = str(n), let v = value() else { return nil }
                out.append((k, v))
            }
        }

        mutating func value() -> AMF0? {
            guard let t = u8() else { return nil }
            switch t {
            case 0:
                guard remaining >= 8 else { return nil }
                var bits: UInt64 = 0
                for k in 0..<8 { bits = bits << 8 | UInt64(d[i + k]) }
                i += 8
                return .number(Double(bitPattern: bits))
            case 1: return u8().map { .bool($0 != 0) }
            case 2: guard let n = u16(), let s = str(n) else { return nil }; return .string(s)
            case 3: return props().map { .object($0) }
            case 5: return .null
            case 6: return .undefined
            case 8: guard u32() != nil else { return nil }; return props().map { .ecmaArray($0) }
            case 12: guard let n = u32(), let s = str(n) else { return nil }; return .string(s)   // long string
            default: return nil
            }
        }
    }
}

/// One RTMP message.
struct RTMPMessage {
    var type: UInt8
    var streamID: UInt32
    var timestamp: UInt32
    var payload: Data

    static let setChunkSize: UInt8 = 1
    static let abort: UInt8 = 2
    static let acknowledgement: UInt8 = 3
    static let userControl: UInt8 = 4
    static let windowAckSize: UInt8 = 5
    static let setPeerBandwidth: UInt8 = 6
    static let audio: UInt8 = 8
    static let video: UInt8 = 9
    static let dataAMF0: UInt8 = 18
    static let commandAMF0: UInt8 = 20
}

/// Splits outgoing messages into chunks (a full type-0 header each, then type-3 continuations).
struct RTMPChunkWriter {
    var chunkSize = 128

    func chunks(_ m: RTMPMessage, csid: UInt8) -> Data {
        var d = Data()
        let extended = m.timestamp >= 0xFFFFFF
        let ts = extended ? 0xFFFFFF : m.timestamp
        d.append(csid & 0x3F)   // fmt 0
        d.append(UInt8(ts >> 16 & 0xFF)); d.append(UInt8(ts >> 8 & 0xFF)); d.append(UInt8(ts & 0xFF))
        let n = UInt32(m.payload.count)
        d.append(UInt8(n >> 16 & 0xFF)); d.append(UInt8(n >> 8 & 0xFF)); d.append(UInt8(n & 0xFF))
        d.append(m.type)
        d.append(UInt8(m.streamID & 0xFF)); d.append(UInt8(m.streamID >> 8 & 0xFF))
        d.append(UInt8(m.streamID >> 16 & 0xFF)); d.append(UInt8(m.streamID >> 24 & 0xFF))   // little endian
        if extended { d.appendBE(m.timestamp) }
        var offset = m.payload.startIndex
        var first = true
        while offset < m.payload.endIndex || first {
            if !first {
                d.append(0xC0 | (csid & 0x3F))   // fmt 3
                if extended { d.appendBE(m.timestamp) }
            }
            let end = min(offset + chunkSize, m.payload.endIndex)
            d.append(m.payload[offset..<end])
            offset = end
            first = false
        }
        return d
    }
}

/// Reassembles incoming chunks into messages. Feed it bytes as they arrive.
struct RTMPChunkReader {
    var chunkSize = 128
    private var buffer = Data()
    private struct Stream {
        var timestamp: UInt32 = 0
        var delta: UInt32 = 0
        var length = 0
        var type: UInt8 = 0
        var streamID: UInt32 = 0
        var extended = false
        var partial = Data()
    }
    private var streams: [UInt32: Stream] = [:]

    mutating func feed(_ data: Data) -> [RTMPMessage] {
        buffer.append(data)
        var out: [RTMPMessage] = []
        while let m = next() { if let m { out.append(m) } }
        if buffer.startIndex > 0 && buffer.isEmpty { buffer = Data() }
        return out
    }

    /// nil = need more bytes; .some(nil) = a chunk was consumed but no message is complete.
    private mutating func next() -> RTMPMessage?? {
        var i = buffer.startIndex
        func need(_ n: Int) -> Bool { buffer.endIndex - i >= n }
        guard need(1) else { return nil }
        let b0 = buffer[i]; i += 1
        let fmt = b0 >> 6
        var csid = UInt32(b0 & 0x3F)
        if csid == 0 { guard need(1) else { return nil }; csid = 64 + UInt32(buffer[i]); i += 1 }
        else if csid == 1 { guard need(2) else { return nil }; csid = 64 + UInt32(buffer[i]) + UInt32(buffer[i + 1]) * 256; i += 2 }
        var s = streams[csid] ?? Stream()
        func u24(_ at: Int) -> UInt32 { UInt32(buffer[at]) << 16 | UInt32(buffer[at + 1]) << 8 | UInt32(buffer[at + 2]) }
        let headerSize = [11, 7, 3, 0][Int(fmt)]
        guard need(headerSize) else { return nil }
        var ts: UInt32 = 0
        if fmt <= 2 { ts = u24(i) }
        if fmt <= 1 {
            s.length = Int(u24(i + 3))
            s.type = buffer[i + 6]
        }
        if fmt == 0 {
            s.streamID = UInt32(buffer[i + 7]) | UInt32(buffer[i + 8]) << 8 | UInt32(buffer[i + 9]) << 16 | UInt32(buffer[i + 10]) << 24
        }
        i += headerSize
        if fmt <= 2 { s.extended = ts == 0xFFFFFF }
        if s.extended {
            guard need(4) else { return nil }
            ts = UInt32(buffer[i]) << 24 | UInt32(buffer[i + 1]) << 16 | UInt32(buffer[i + 2]) << 8 | UInt32(buffer[i + 3])
            i += 4
        }
        let startOfMessage = s.partial.isEmpty
        if startOfMessage {
            switch fmt {
            case 0: s.timestamp = ts; s.delta = 0
            case 1, 2: s.delta = ts; s.timestamp &+= ts
            default: s.timestamp &+= s.delta
            }
        }
        let take = min(chunkSize, s.length - s.partial.count)
        guard take >= 0, need(take) else { return nil }
        s.partial.append(buffer[i..<(i + take)])
        i += take
        buffer = buffer[i...]
        if s.partial.count >= s.length {
            let m = RTMPMessage(type: s.type, streamID: s.streamID, timestamp: s.timestamp, payload: s.partial)
            s.partial = Data()
            streams[csid] = s
            if m.type == RTMPMessage.setChunkSize, m.payload.count >= 4 {
                let p = m.payload
                chunkSize = Int(UInt32(p[p.startIndex]) << 24 | UInt32(p[p.startIndex + 1]) << 16 | UInt32(p[p.startIndex + 2]) << 8 | UInt32(p[p.startIndex + 3])) & 0x7FFFFFFF
            }
            return .some(m)
        }
        streams[csid] = s
        return .some(nil)
    }
}

extension Data {
    static func be32(_ v: UInt32) -> Data { var d = Data(); d.appendBE(v); return d }
}
#endif
