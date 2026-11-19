import Foundation

/// Minimal Protocol Buffers (proto3) writer/reader, enough for `protocol/phonevision.proto`.
///
/// The Kotlin peers use kotlinx.serialization-protobuf with `encodeDefaults = false`:
/// - fields with no Kotlin default are always written (the Kotlin decoder *requires* them),
/// - fields marked `@EncodeDefault` are always written,
/// - every other field is written only when it differs from its Kotlin default.
/// Repeated scalars are written unpacked (one tag per element), like kotlinx does; the reader
/// accepts both packed and unpacked encodings.
struct ProtoWriter {
    private(set) var data = Data()

    init() { data.reserveCapacity(64) }

    // MARK: Raw

    mutating func varint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8(truncatingIfNeeded: v) | 0x80)
            v >>= 7
        }
        data.append(UInt8(v))
    }

    private mutating func tag(_ number: Int, _ wireType: Int) {
        varint(UInt64(number << 3 | wireType))
    }

    // MARK: Fields (always written)

    mutating func int32(_ n: Int, _ value: Int32) {
        tag(n, 0)
        varint(UInt64(bitPattern: Int64(value))) // negative int32 = 10-byte sign-extended varint
    }

    mutating func int(_ n: Int, _ value: Int) { int32(n, Int32(truncatingIfNeeded: value)) }

    mutating func int64(_ n: Int, _ value: Int64) {
        tag(n, 0)
        varint(UInt64(bitPattern: value))
    }

    mutating func bool(_ n: Int, _ value: Bool) {
        tag(n, 0)
        varint(value ? 1 : 0)
    }

    mutating func float(_ n: Int, _ value: Float) {
        tag(n, 5)
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    mutating func bytes(_ n: Int, _ value: Data) {
        tag(n, 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func string(_ n: Int, _ value: String) { bytes(n, Data(value.utf8)) }

    mutating func message(_ n: Int, _ value: ProtoEncodable) { bytes(n, value.protoData()) }

    // MARK: Optional fields (omitted when equal to the Kotlin default)

    mutating func int32(_ n: Int, _ value: Int32, default def: Int32) { if value != def { int32(n, value) } }
    mutating func int(_ n: Int, _ value: Int, default def: Int) { if value != def { int(n, value) } }
    mutating func int64(_ n: Int, _ value: Int64, default def: Int64) { if value != def { int64(n, value) } }
    mutating func bool(_ n: Int, _ value: Bool, default def: Bool) { if value != def { bool(n, value) } }
    mutating func float(_ n: Int, _ value: Float, default def: Float) { if value != def { float(n, value) } }
    mutating func string(_ n: Int, _ value: String, default def: String) { if value != def { string(n, value) } }
}

protocol ProtoEncodable {
    func encode(to w: inout ProtoWriter)
}

protocol ProtoDecodable {
    init(proto data: Data) throws
}

typealias ProtoMessage = ProtoEncodable & ProtoDecodable

extension ProtoEncodable {
    func protoData() -> Data {
        var w = ProtoWriter()
        encode(to: &w)
        return w.data
    }
}

struct ProtoError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

/// One decoded field.
struct ProtoField {
    enum Value {
        case varint(UInt64)
        case fixed64(UInt64)
        case bytes(Data)
        case fixed32(UInt32)
    }

    let number: Int
    let value: Value

    var uint64: UInt64 {
        switch value {
        case .varint(let v), .fixed64(let v): return v
        case .fixed32(let v): return UInt64(v)
        case .bytes: return 0
        }
    }

    var int32: Int32 { Int32(truncatingIfNeeded: uint64) }
    var int: Int { Int(int32) }
    var int64: Int64 { Int64(bitPattern: uint64) }
    var bool: Bool { uint64 != 0 }

    var float: Float {
        switch value {
        case .fixed32(let v): return Float(bitPattern: v)
        case .fixed64(let v): return Float(Double(bitPattern: v))
        default: return 0
        }
    }

    var data: Data {
        if case .bytes(let d) = value { return d }
        return Data()
    }

    var string: String { String(decoding: data, as: UTF8.self) }

    func message<T: ProtoDecodable>(_ type: T.Type) throws -> T { try T(proto: data) }

    /// Repeated floats: one element (unpacked) or a packed run.
    var floats: [Float] {
        switch value {
        case .fixed32(let v): return [Float(bitPattern: v)]
        case .bytes(let d):
            var out: [Float] = []
            var i = d.startIndex
            while i + 4 <= d.endIndex {
                let b = d[i..<i + 4]
                let bits = b.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
                out.append(Float(bitPattern: bits))
                i += 4
            }
            return out
        default: return []
        }
    }

    /// Repeated varints (enums): one element (unpacked) or a packed run.
    var varints: [UInt64] {
        switch value {
        case .varint(let v): return [v]
        case .bytes(let d):
            var r = ProtoReader(d)
            var out: [UInt64] = []
            while let v = try? r.readVarint() { out.append(v) }
            return out
        default: return []
        }
    }
}

struct ProtoReader {
    private let data: Data
    private var pos: Data.Index

    init(_ data: Data) {
        self.data = data
        pos = data.startIndex
    }

    var isAtEnd: Bool { pos >= data.endIndex }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard pos < data.endIndex else { throw ProtoError("Truncated varint") }
            let b = data[pos]
            pos += 1
            if shift < 64 { result |= UInt64(b & 0x7F) << shift }
            if b & 0x80 == 0 { return result }
            shift += 7
            if shift > 70 { throw ProtoError("Varint too long") }
        }
    }

    private mutating func readFixed(_ count: Int) throws -> UInt64 {
        guard data.endIndex - pos >= count else { throw ProtoError("Truncated fixed field") }
        var v: UInt64 = 0
        for i in 0..<count { v |= UInt64(data[pos + i]) << (8 * UInt64(i)) }
        pos += count
        return v
    }

    /// Next field, or nil at the end of the buffer.
    mutating func next() throws -> ProtoField? {
        if isAtEnd { return nil }
        let key = try readVarint()
        let number = Int(key >> 3)
        guard number > 0 else { throw ProtoError("Invalid field number") }
        switch key & 7 {
        case 0: return ProtoField(number: number, value: .varint(try readVarint()))
        case 1: return ProtoField(number: number, value: .fixed64(try readFixed(8)))
        case 2:
            let len = try readVarint()
            guard len <= UInt64(data.endIndex - pos) else { throw ProtoError("Truncated length-delimited field") }
            let end = pos + Int(len)
            let sub = data.subdata(in: pos..<end)
            pos = end
            return ProtoField(number: number, value: .bytes(sub))
        case 5: return ProtoField(number: number, value: .fixed32(UInt32(try readFixed(4))))
        default: throw ProtoError("Unsupported wire type \(key & 7)")
        }
    }

    /// Iterates every field of `data`.
    static func forEach(_ data: Data, _ body: (ProtoField) throws -> Void) throws {
        var r = ProtoReader(data)
        while let f = try r.next() { try body(f) }
    }
}
