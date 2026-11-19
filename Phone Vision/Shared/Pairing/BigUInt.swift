import Foundation
import Security

/// Unsigned arbitrary-precision integer (little-endian 64-bit limbs), just what J-PAKE over a
/// 3072-bit prime group needs: comparison, add/sub/mul, division by small moduli (q is 256 bits)
/// and Montgomery modular exponentiation for the 3072-bit prime p.
struct BigUInt: Equatable, Comparable, CustomStringConvertible {
    /// Little-endian limbs, normalised (no high zero limbs; zero = []).
    private(set) var limbs: [UInt64]

    init() { limbs = [] }
    init(_ v: UInt64) { limbs = v == 0 ? [] : [v] }
    init(limbs: [UInt64]) {
        self.limbs = limbs
        normalise()
    }

    /// Big-endian unsigned bytes.
    init(bytes: Data) {
        var out: [UInt64] = []
        var current: UInt64 = 0
        var shift: UInt64 = 0
        for b in bytes.reversed() {
            current |= UInt64(b) << shift
            shift += 8
            if shift == 64 {
                out.append(current)
                current = 0
                shift = 0
            }
        }
        if shift > 0 { out.append(current) }
        self.init(limbs: out)
    }

    init?(hex: String) {
        var out: [UInt64] = []
        var s = Substring(hex)
        while !s.isEmpty {
            let chunk = s.suffix(16)
            guard let v = UInt64(chunk, radix: 16) else { return nil }
            out.append(v)
            s = s.dropLast(chunk.count)
        }
        self.init(limbs: out)
    }

    private mutating func normalise() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    var isZero: Bool { limbs.isEmpty }

    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 64 + (64 - top.leadingZeroBitCount)
    }

    func bit(_ i: Int) -> Bool {
        let l = i / 64
        guard l < limbs.count else { return false }
        return (limbs[l] >> UInt64(i % 64)) & 1 == 1
    }

    /// Minimal big-endian unsigned bytes (BouncyCastle `BigIntegers.asUnsignedByteArray`).
    var unsignedBytes: Data {
        if limbs.isEmpty { return Data([0]) }
        var d = Data()
        for limb in limbs.reversed() { d.appendBE(limb) }
        let firstNonZero = d.firstIndex { $0 != 0 } ?? (d.endIndex - 1)
        return d.subdata(in: firstNonZero..<d.endIndex)
    }

    /// Java `BigInteger.toByteArray()` of this (non-negative) value: a leading 0x00 is added
    /// when the top bit is set, so the two's-complement reading stays positive.
    var javaBytes: Data {
        var d = unsignedBytes
        if let f = d.first, f & 0x80 != 0 { d.insert(0, at: 0) }
        return d
    }

    /// Parses Java `BigInteger(byte[])` (two's complement). Returns nil for negative values.
    static func fromJava(_ bytes: Data) -> BigUInt? {
        guard let f = bytes.first else { return nil }
        if f & 0x80 != 0 { return nil }
        return BigUInt(bytes: bytes)
    }

    var description: String { unsignedBytes.hex }

    // MARK: Comparison

    static func < (a: BigUInt, b: BigUInt) -> Bool { compare(a, b) < 0 }

    static func compare(_ a: BigUInt, _ b: BigUInt) -> Int {
        if a.limbs.count != b.limbs.count { return a.limbs.count < b.limbs.count ? -1 : 1 }
        for i in stride(from: a.limbs.count - 1, through: 0, by: -1) where a.limbs[i] != b.limbs[i] {
            return a.limbs[i] < b.limbs[i] ? -1 : 1
        }
        return 0
    }

    // MARK: Arithmetic

    static func + (a: BigUInt, b: BigUInt) -> BigUInt {
        let n = max(a.limbs.count, b.limbs.count)
        var out = [UInt64](repeating: 0, count: n + 1)
        var carry: UInt64 = 0
        for i in 0..<n {
            let x = i < a.limbs.count ? a.limbs[i] : 0
            let y = i < b.limbs.count ? b.limbs[i] : 0
            let (s1, o1) = x.addingReportingOverflow(y)
            let (s2, o2) = s1.addingReportingOverflow(carry)
            out[i] = s2
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        out[n] = carry
        return BigUInt(limbs: out)
    }

    /// a − b, requires a ≥ b.
    static func - (a: BigUInt, b: BigUInt) -> BigUInt {
        precondition(a >= b, "BigUInt underflow")
        var out = a.limbs
        var borrow: UInt64 = 0
        for i in 0..<out.count {
            let y = i < b.limbs.count ? b.limbs[i] : 0
            let (d1, o1) = out[i].subtractingReportingOverflow(y)
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        return BigUInt(limbs: out)
    }

    static func * (a: BigUInt, b: BigUInt) -> BigUInt {
        if a.isZero || b.isZero { return BigUInt() }
        var out = [UInt64](repeating: 0, count: a.limbs.count + b.limbs.count)
        for i in 0..<a.limbs.count {
            var carry: UInt64 = 0
            let x = a.limbs[i]
            for j in 0..<b.limbs.count {
                let (hi, lo) = x.multipliedFullWidth(by: b.limbs[j])
                let (s1, o1) = lo.addingReportingOverflow(out[i + j])
                let (s2, o2) = s1.addingReportingOverflow(carry)
                out[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            out[i + b.limbs.count] = carry
        }
        return BigUInt(limbs: out)
    }

    func shiftedLeft1() -> BigUInt {
        var out = [UInt64](repeating: 0, count: limbs.count + 1)
        var carry: UInt64 = 0
        for i in 0..<limbs.count {
            out[i] = limbs[i] << 1 | carry
            carry = limbs[i] >> 63
        }
        out[limbs.count] = carry
        return BigUInt(limbs: out)
    }

    /// self mod m (bitwise long division; fine for the ≤ 512-bit operands used mod q).
    func mod(_ m: BigUInt) -> BigUInt {
        precondition(!m.isZero, "Division by zero")
        if self < m { return self }
        var r = BigUInt()
        for i in stride(from: bitWidth - 1, through: 0, by: -1) {
            r = r.shiftedLeft1()
            if bit(i) {
                if r.limbs.isEmpty { r.limbs = [1] } else { r.limbs[0] |= 1 }
            }
            if r >= m { r = r - m }
        }
        return r
    }

    /// Uniform random value in [min, max] (rejection sampling, like BouncyCastle's createRandomInRange).
    static func random(in range: ClosedRange<BigUInt>) -> BigUInt {
        let span = range.upperBound - range.lowerBound
        let bits = span.bitWidth
        if bits == 0 { return range.lowerBound }
        let byteCount = (bits + 7) / 8
        while true {
            var bytes = [UInt8](repeating: 0, count: byteCount)
            _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
            let extra = byteCount * 8 - bits
            if extra > 0 { bytes[0] &= UInt8(0xFF >> extra) }
            let candidate = BigUInt(bytes: Data(bytes))
            if candidate <= span { return range.lowerBound + candidate }
        }
    }
}

/// Montgomery arithmetic modulo an odd modulus (here the 3072-bit J-PAKE prime).
struct Montgomery {
    let modulus: BigUInt
    private let n: Int
    private let m: [UInt64]
    private let nPrime: UInt64   // −m⁻¹ mod 2⁶⁴
    private let r2: [UInt64]     // R² mod m, R = 2^(64n)

    init(modulus: BigUInt) {
        precondition(modulus.bit(0), "Montgomery needs an odd modulus")
        self.modulus = modulus
        n = modulus.limbs.count
        m = modulus.limbs
        // Newton iteration for the inverse of m[0] mod 2^64.
        var inv: UInt64 = 1
        for _ in 0..<6 { inv = inv &* (2 &- m[0] &* inv) }
        nPrime = 0 &- inv
        // R² mod m by repeated doubling of 1 (2·64·n doublings).
        var x = BigUInt(1)
        for _ in 0..<(2 * 64 * n) {
            x = x.shiftedLeft1()
            if x >= modulus { x = x - modulus }
        }
        r2 = Montgomery.pad(x.limbs, n)
    }

    private static func pad(_ l: [UInt64], _ n: Int) -> [UInt64] {
        l + [UInt64](repeating: 0, count: max(0, n - l.count))
    }

    /// a·b·R⁻¹ mod m (CIOS). Inputs and output are n-limb arrays < m.
    private func mul(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var t = [UInt64](repeating: 0, count: n + 2)
        for i in 0..<n {
            var carry: UInt64 = 0
            let ai = a[i]
            for j in 0..<n {
                let (hi, lo) = ai.multipliedFullWidth(by: b[j])
                let (s1, o1) = t[j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                t[j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            var (s, o) = t[n].addingReportingOverflow(carry)
            t[n] = s
            t[n + 1] = o ? 1 : 0

            let u = t[0] &* nPrime
            let (hi0, lo0) = u.multipliedFullWidth(by: m[0])
            let (_, oz) = t[0].addingReportingOverflow(lo0)
            carry = hi0 &+ (oz ? 1 : 0)
            for j in 1..<n {
                let (hi, lo) = u.multipliedFullWidth(by: m[j])
                let (s1, o1) = t[j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                t[j - 1] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            (s, o) = t[n].addingReportingOverflow(carry)
            t[n - 1] = s
            t[n] = t[n + 1] &+ (o ? 1 : 0)
            t[n + 1] = 0
        }
        // Conditional final subtraction.
        var result = Array(t[0..<n])
        if t[n] != 0 || BigUInt.compare(BigUInt(limbs: result), modulus) >= 0 {
            var borrow: UInt64 = 0
            for j in 0..<n {
                let (d1, o1) = result[j].subtractingReportingOverflow(m[j])
                let (d2, o2) = d1.subtractingReportingOverflow(borrow)
                result[j] = d2
                borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
            }
        }
        return result
    }

    private func toMont(_ a: BigUInt) -> [UInt64] {
        let reduced = a < modulus ? a : a.mod(modulus)
        return mul(Montgomery.pad(reduced.limbs, n), r2)
    }

    private func fromMont(_ a: [UInt64]) -> BigUInt {
        var one = [UInt64](repeating: 0, count: n)
        one[0] = 1
        return BigUInt(limbs: mul(a, one))
    }

    /// a·b mod m.
    func multiply(_ a: BigUInt, _ b: BigUInt) -> BigUInt {
        fromMont(mul(toMont(a), toMont(b)))
    }

    /// base^exp mod m (left-to-right square and multiply).
    func pow(_ base: BigUInt, _ exp: BigUInt) -> BigUInt {
        var result = toMont(BigUInt(1))
        let b = toMont(base)
        let bits = exp.bitWidth
        if bits == 0 { return BigUInt(1).mod(modulus) }
        for i in stride(from: bits - 1, through: 0, by: -1) {
            result = mul(result, result)
            if exp.bit(i) { result = mul(result, b) }
        }
        return fromMont(result)
    }
}
