import Foundation
import CryptoKit

struct PairingError: Error, LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// J-PAKE (RFC 8236) participant, wire-compatible with BouncyCastle's `JPAKEParticipant`
/// using `JPAKEPrimeOrderGroups.NIST_3072` and SHA-256, as the Kotlin implementation does.
///
/// Encodings that must match BouncyCastle exactly:
/// - ZKP hash: SHA-256 over (len‖g)(len‖gV)(len‖gX)(len‖id), lengths as 4-byte big-endian,
///   numbers as minimal unsigned bytes; the digest is read as a *signed* BigInteger.
/// - s = BigInteger(1, utf8(pin)) mod q.
/// - Keying material K = (B · gx4^(−x2·s mod q))^x2 mod p.
/// - MAC key = SHA-256(unsigned(K) ‖ "JPAKE_KC"); tag = HMAC(key, "KC_1_U" ‖ id ‖ peerId ‖ gx1..gx4).
final class JPakeParticipant {
    static let p = BigUInt(hex: "90066455b5cfc38f9caa4a48b4281f292c260feef01fd61037e56258a7795a1c7ad46076982ce6bb956936c6ab4dcfe05e6784586940ca544b9b2140e1eb523f009d20a7e7880e4e5bfa690f1b9004a27811cd9904af70420eefd6ea11ef7da129f58835ff56b89faa637bc9ac2efaab903402229f491d8d3485261cd068699b6ba58a1ddbbef6db51e8fe34e8a78e542d7ba351c21ea8d8f1d29f5d5d15939487e27f4416b0ca632c59efd1b1eb66511a5a0fbf615b766c5862d0bd8a3fe7a0e0da0fb2fe1fcb19e8f9996a8ea0fccde538175238fc8b0ee6f29af7f642773ebe8cd5402415a01451a840476b2fceb0e388d30d4b376c37fe401c2a2c2f941dad179c540c1c8ce030d460c4d983be9ab0b20f69144c1ae13f9383ea1c08504fb0bf321503efe43488310dd8dc77ec5b8349b8bfe97c2c560ea878de87c11e3d597f1fea742d73eec7f37be43949ef1a0d15c3f3e3fc0a8335617055ac91328ec22b50fc15b941d3d1624cd88bc25f3e941fddc6200689581bfec416b4b2cb73")!
    static let q = BigUInt(hex: "cfa0478a54717b08ce64805b76e5b14249a77a4838469df7f7dc987efccfb11d")!
    static let g = BigUInt(hex: "5e5cba992e0a680d885eb903aea78e4a45a469103d448ede3b7accc54d521e37f84a4bdd5b06b0970cc2d2bbb715f7b82846f9a0c393914c792e6a923e2117ab805276a975aadb5261d91673ea9aaffeecbfa6183dfcb5d3b7332aa19275afa1f8ec0b60fb6f66cc23ae4870791d5982aad1aa9485fd8f4a60126feb2cf05db8a7f0f09b3397f3937f2e90b9e5b9c9b6efef642bc48351c46fb171b9bfa9ef17a961ce96c7e7a7cc3d3d03dfad1078ba21da425198f07d2481622bce45969d9c4d6063d72ab7a0f08b2f49a7cc6af335e08c4720e31476b67299e231f8bd90b39ac3ae3be0c6b6cacef8289a2e2873d58e51e029cafbd55e6841489ab66b5b4b9ba6e2f784660896aff387d92844ccb8b69475496de19da2e58259b090489ac8e62363cdf82cfd8ef2a427abcd65750b506f56dde3b988567a88126b914d7828e2b63a6d7ed0747ec59e0e0a23ce7d8a74c1d2c2a7afb6a29799620f00e11c33787f7ded3b30e1a22d09f1fbda1abbbfbf25cae05a13f812e34563f99410e73b")!
    private static let mont = Montgomery(modulus: p)
    /// 2^256 mod q, to read the signed digest as a residue.
    private static let twoTo256ModQ = (BigUInt(limbs: [0, 0, 0, 0, 1])).mod(q)

    struct Round1 { let gx1, gx2: BigUInt; let zkp1, zkp2: (BigUInt, BigUInt) }
    struct Round2 { let a: BigUInt; let zkp: (BigUInt, BigUInt) }

    let participantId: String
    private let s: BigUInt
    private let x1: BigUInt
    private let x2: BigUInt
    let gx1: BigUInt
    let gx2: BigUInt
    private var gx3: BigUInt?
    private var gx4: BigUInt?
    private var b: BigUInt?
    private(set) var partnerId: String?

    init(participantId: String, password: String) throws {
        self.participantId = participantId
        let sValue = BigUInt(bytes: Data(password.utf8)).mod(Self.q)
        guard !sValue.isZero else { throw PairingError("MUST ensure s is not equal to 0 modulo q") }
        s = sValue
        x1 = BigUInt.random(in: BigUInt()...(Self.q - BigUInt(1)))
        x2 = BigUInt.random(in: BigUInt(1)...(Self.q - BigUInt(1)))
        gx1 = Self.mont.pow(Self.g, x1)
        gx2 = Self.mont.pow(Self.g, x2)
    }

    // MARK: Rounds

    func round1() -> Round1 {
        Round1(gx1: gx1, gx2: gx2,
               zkp1: Self.proof(generator: Self.g, gx: gx1, x: x1, id: participantId),
               zkp2: Self.proof(generator: Self.g, gx: gx2, x: x2, id: participantId))
    }

    func validateRound1(peerId: String, gx3: BigUInt, gx4: BigUInt, zkp3: (BigUInt, BigUInt), zkp4: (BigUInt, BigUInt)) throws {
        guard peerId != participantId else { throw PairingError("Both participants are using the same participantId") }
        guard gx4 != BigUInt(1) else { throw PairingError("g^x validation failed. g^x should not be 1.") }
        try Self.verify(generator: Self.g, gx: gx3, zkp: zkp3, id: peerId)
        try Self.verify(generator: Self.g, gx: gx4, zkp: zkp4, id: peerId)
        self.gx3 = gx3
        self.gx4 = gx4
        partnerId = peerId
    }

    func round2() throws -> Round2 {
        guard let gx3, let gx4 else { throw PairingError("Round 1 not validated") }
        let gA = Self.mont.multiply(Self.mont.multiply(gx1, gx3), gx4)
        let x2s = (x2 * s).mod(Self.q)
        let a = Self.mont.pow(gA, x2s)
        return Round2(a: a, zkp: Self.proof(generator: gA, gx: a, x: x2s, id: participantId))
    }

    func validateRound2(peerId: String, b: BigUInt, zkp: (BigUInt, BigUInt)) throws {
        guard let gx3, let gx4, let partnerId else { throw PairingError("Round 1 not validated") }
        guard peerId != participantId else { throw PairingError("Both participants are using the same participantId") }
        guard peerId == partnerId else { throw PairingError("Received payload from incorrect partner") }
        _ = gx4
        let gB = Self.mont.multiply(Self.mont.multiply(gx3, gx1), gx2)
        guard gB != BigUInt(1) else { throw PairingError("ga is equal to 1. It should not be.") }
        try Self.verify(generator: gB, gx: b, zkp: zkp, id: peerId)
        self.b = b
    }

    func keyingMaterial() throws -> BigUInt {
        guard let b, let gx4 else { throw PairingError("Round 2 not validated") }
        let x2s = (x2 * s).mod(Self.q)
        let negX2s = x2s.isZero ? x2s : Self.q - x2s
        let k = Self.mont.multiply(Self.mont.pow(gx4, negX2s), b)
        return Self.mont.pow(k, x2)
    }

    /// Our round-3 tag, as the raw 32-byte HMAC.
    func macTag(keyingMaterial km: BigUInt) throws -> Data {
        guard let gx3, let gx4, let partnerId else { throw PairingError("Round 1 not validated") }
        return Self.macTag(id: participantId, partner: partnerId, gx1, gx2, gx3, gx4, km: km)
    }

    func validateMacTag(_ peerTag: Data, keyingMaterial km: BigUInt) throws {
        guard let gx3, let gx4, let partnerId else { throw PairingError("Round 1 not validated") }
        let expected = Self.macTag(id: partnerId, partner: participantId, gx3, gx4, gx1, gx2, km: km)
        guard let received = Self.signExtend32(peerTag), constantTimeEqual(received, expected) else {
            throw PairingError("Partner MacTag validation failed")
        }
    }

    // MARK: Primitives

    private static func proof(generator: BigUInt, gx: BigUInt, x: BigUInt, id: String) -> (BigUInt, BigUInt) {
        let v = BigUInt.random(in: BigUInt()...(q - BigUInt(1)))
        let gv = mont.pow(generator, v)
        let h = hashModQ(generator, gv, gx, id)
        let xh = (x * h).mod(q)
        let r = (v + q - xh).mod(q)
        return (gv, r)
    }

    private static func verify(generator: BigUInt, gx: BigUInt, zkp: (BigUInt, BigUInt), id: String) throws {
        let (gv, r) = zkp
        let h = hashModQ(generator, gv, gx, id)
        guard !gx.isZero, gx < p,
              mont.pow(gx, q) == BigUInt(1),
              mont.multiply(mont.pow(generator, r), mont.pow(gx, h)) == gv
        else { throw PairingError("Zero-knowledge proof validation failed") }
    }

    /// The signed SHA-256 BouncyCastle computes, reduced mod q (gx has order q, so the
    /// exponent only matters mod q).
    private static func hashModQ(_ g: BigUInt, _ gv: BigUInt, _ gx: BigUInt, _ id: String) -> BigUInt {
        var sha = SHA256()
        for value in [g, gv, gx] {
            let bytes = value.unsignedBytes
            var len = Data()
            len.appendBE(UInt32(bytes.count))
            sha.update(data: len)
            sha.update(data: bytes)
        }
        let idBytes = Data(id.utf8)
        var len = Data()
        len.appendBE(UInt32(idBytes.count))
        sha.update(data: len)
        sha.update(data: idBytes)
        let digest = Data(sha.finalize())
        let unsigned = BigUInt(bytes: digest).mod(q)
        if digest[0] & 0x80 == 0 { return unsigned }
        // Negative: value = unsigned − 2^256.
        return (unsigned + q - twoTo256ModQ).mod(q)
    }

    private static func macTag(id: String, partner: String, _ a: BigUInt, _ b: BigUInt, _ c: BigUInt, _ d: BigUInt, km: BigUInt) -> Data {
        var keyHash = SHA256()
        keyHash.update(data: km.unsignedBytes)
        keyHash.update(data: Data("JPAKE_KC".utf8))
        let key = SymmetricKey(data: Data(keyHash.finalize()))
        var mac = HMAC<SHA256>(key: key)
        mac.update(data: Data("KC_1_U".utf8))
        mac.update(data: Data(id.utf8))
        mac.update(data: Data(partner.utf8))
        for v in [a, b, c, d] { mac.update(data: v.unsignedBytes) }
        return Data(mac.finalize())
    }

    /// Java `new BigInteger(raw).toByteArray()`: minimal two's complement of a signed 32-byte value.
    static func javaSigned(_ raw: Data) -> Data {
        var bytes = [UInt8](raw)
        while bytes.count > 1 &&
              ((bytes[0] == 0x00 && bytes[1] & 0x80 == 0) || (bytes[0] == 0xFF && bytes[1] & 0x80 != 0)) {
            bytes.removeFirst()
        }
        return Data(bytes)
    }

    /// Inverse of `javaSigned` for a 32-byte MAC.
    static func signExtend32(_ bytes: Data) -> Data? {
        guard !bytes.isEmpty else { return nil }
        var b = [UInt8](bytes)
        if b.count > 32 {
            let pad = b.count - 32
            let fill: UInt8 = b[pad] & 0x80 != 0 ? 0xFF : 0x00
            guard b[0..<pad].allSatisfy({ $0 == fill }) else { return nil }
            b.removeFirst(pad)
        }
        let fill: UInt8 = b[0] & 0x80 != 0 ? 0xFF : 0x00
        return Data([UInt8](repeating: fill, count: 32 - b.count) + b)
    }
}

func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for (x, y) in zip(a, b) { diff |= x ^ y }
    return diff == 0
}
