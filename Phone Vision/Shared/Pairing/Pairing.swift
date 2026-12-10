import Foundation
import CryptoKit
import Security

enum PairingSecrets {
    /// Uniform 6-digit PIN, zero padded.
    static func newPin() -> String {
        var v: UInt32 = 0
        repeat {
            _ = withUnsafeMutableBytes(of: &v) { SecRandomCopyBytes(kSecRandomDefault, 4, $0.baseAddress!) }
        } while v >= 4_294_000_000 // reject the biased tail
        return String(format: "%06d", v % 1_000_000)
    }

    /// 256-bit bearer token (base64url, no padding), issued by the phone after pairing.
    static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 32, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The phone stores only this hash (lowercase hex SHA-256 of the UTF-8 token).
    static func hashToken(_ token: String) -> String {
        Data(SHA256.hash(data: Data(token.utf8))).hex
    }
}

/// One side of the PIN pairing: J-PAKE, key confirmation, then channel binding over the
/// phone's TLS certificate fingerprint *as each side sees it* (detects a TLS-terminating
/// man in the middle). Same construction as `shared/src/pairing/Pairing.kt`.
final class PairingProtocol {
    static func idOf(_ role: Role) -> String { role == .phone ? "phonevision-phone" : "phonevision-desktop" }

    private let role: Role
    private let phoneFingerprint: String
    private let participant: JPakeParticipant
    private var keyingMaterial: BigUInt?
    private var sessionKey: SymmetricKey?

    init(role: Role, pin: String, phoneFingerprint: String) throws {
        guard role == .phone || role == .desktop else { throw PairingError("Role must be PHONE or DESKTOP") }
        guard pin.count == 6, pin.allSatisfy(\.isASCII), pin.allSatisfy(\.isNumber) else {
            throw PairingError(String(localized: "El PIN debe tener 6 dígitos"))
        }
        self.role = role
        self.phoneFingerprint = phoneFingerprint
        participant = try JPakeParticipant(participantId: Self.idOf(role), password: pin)
    }

    func round1() -> PairStep {
        let r = participant.round1()
        return PairStep(round: 1, participantId: participant.participantId,
                        values: [r.gx1, r.gx2, r.zkp1.0, r.zkp1.1, r.zkp2.0, r.zkp2.1].map(\.javaBytes))
    }

    /// Validates the peer's round 1 and returns our round 2.
    func round2(peer: PairStep) throws -> PairStep {
        let v = try expect(peer, round: 1, count: 6)
        try participant.validateRound1(peerId: peer.participantId, gx3: v[0], gx4: v[1], zkp3: (v[2], v[3]), zkp4: (v[4], v[5]))
        let r = try participant.round2()
        return PairStep(round: 2, participantId: participant.participantId, values: [r.a, r.zkp.0, r.zkp.1].map(\.javaBytes))
    }

    /// Validates the peer's round 2, derives the key and returns our key confirmation.
    func round3(peer: PairStep) throws -> PairStep {
        let v = try expect(peer, round: 2, count: 3)
        try participant.validateRound2(peerId: peer.participantId, b: v[0], zkp: (v[1], v[2]))
        let km = try participant.keyingMaterial()
        keyingMaterial = km
        let tag = try participant.macTag(keyingMaterial: km)
        return PairStep(round: 3, participantId: participant.participantId, values: [JPakeParticipant.javaSigned(tag)])
    }

    /// Validates the peer's key confirmation; fails when the PINs differ.
    func finish(peer: PairStep) throws {
        guard let km = keyingMaterial else { throw PairingError("round3 not done") }
        guard peer.round == 3, peer.values.count == 1 else { throw PairingError(String(localized: "Mensaje de emparejamiento inesperado")) }
        do {
            try participant.validateMacTag(peer.values[0], keyingMaterial: km)
        } catch {
            throw PairingError(String(localized: "PIN incorrecto"))
        }
        var sha = SHA256()
        sha.update(data: Data("PhoneVision pairing v1".utf8))
        sha.update(data: km.javaBytes)
        sessionKey = SymmetricKey(data: Data(sha.finalize()))
    }

    func bind() throws -> PairBind { PairBind(mac: try mac(for: role)) }

    func verifyPeerBind(_ peer: PairBind) throws {
        let peerRole: Role = role == .phone ? .desktop : .phone
        guard constantTimeEqual(peer.mac, try mac(for: peerRole)) else {
            throw PairingError(String(localized: "El canal no es seguro: el certificado del iPhone no coincide (posible intermediario)"))
        }
    }

    private func mac(for r: Role) throws -> Data {
        guard let key = sessionKey else { throw PairingError("Pairing not finished") }
        let msg = Data("PV-bind|\(Self.idOf(r))|\(phoneFingerprint)".utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: msg, using: key))
    }

    private func expect(_ step: PairStep, round: Int, count: Int) throws -> [BigUInt] {
        guard step.round == round, step.values.count == count else {
            throw PairingError(String(localized: "Mensaje de emparejamiento inesperado (ronda \(step.round), \(step.values.count) valores)"))
        }
        guard step.participantId != participant.participantId else {
            throw PairingError(String(localized: "El otro extremo usa nuestra misma identidad"))
        }
        return try step.values.map {
            guard let v = BigUInt.fromJava($0) else { throw PairingError(String(localized: "Datos de emparejamiento inválidos")) }
            return v
        }
    }
}

/// Blocking-style request/response channel used during pairing (before the session starts).
protocol MessageIO: AnyObject {
    func send(_ message: ControlMessage) async throws
    func receive() async throws -> ControlMessage
}

/// Message choreography of the PIN pairing (iPhone ↔ Mac).
enum PairingFlow {
    /// Desktop side. `pinProvider` is asked once the phone shows its PIN; nil cancels.
    static func desktop(io: MessageIO, desktopName: String, phoneFingerprintSeen: String,
                        pinProvider: () async -> String?) async throws -> String {
        try await io.send(.pairStart(PairStart(desktopName: desktopName)))
        let phoneR1 = try await receiveStep(io, round: 1)
        guard let pin = await pinProvider() else { throw PairingError(String(localized: "Emparejamiento cancelado")) }
        let p = try PairingProtocol(role: .desktop, pin: pin, phoneFingerprint: phoneFingerprintSeen)
        try await io.send(.pairStep(p.round1()))
        try await io.send(.pairStep(try p.round2(peer: phoneR1)))
        let myR3 = try p.round3(peer: try await receiveStep(io, round: 2))
        let phoneR3 = try await receiveStep(io, round: 3)
        try await io.send(.pairStep(myR3))
        try p.finish(peer: phoneR3)
        try await io.send(.pairBind(try p.bind()))
        let bindMessage = try await io.receive()
        guard case .pairBind(let phoneBind) = bindMessage else { throw failure(bindMessage) }
        try p.verifyPeerBind(phoneBind)
        guard case .pairResult(let result) = try await io.receive() else {
            throw PairingError(String(localized: "Respuesta de emparejamiento inesperada"))
        }
        guard result.success, !result.authToken.isEmpty else {
            throw PairingError(result.message.isEmpty ? String(localized: "Emparejamiento rechazado") : result.message)
        }
        return result.authToken
    }

    /// Phone side, after PairStart. Sends PairResult (success or failure) to the desktop.
    static func phone(io: MessageIO, pin: String, ownFingerprint: String, issueToken: () -> String) async throws -> String {
        do {
            let p = try PairingProtocol(role: .phone, pin: pin, phoneFingerprint: ownFingerprint)
            try await io.send(.pairStep(p.round1()))
            let deskR1 = try await receiveStep(io, round: 1)
            let deskR2 = try await receiveStep(io, round: 2)
            try await io.send(.pairStep(try p.round2(peer: deskR1)))
            try await io.send(.pairStep(try p.round3(peer: deskR2)))
            try p.finish(peer: try await receiveStep(io, round: 3))
            guard case .pairBind(let bind) = try await io.receive() else {
                throw PairingError(String(localized: "Falta la confirmación del canal"))
            }
            try p.verifyPeerBind(bind)
            try await io.send(.pairBind(try p.bind()))
            let token = issueToken()
            try await io.send(.pairResult(PairResult(success: true, authToken: token)))
            return token
        } catch let e as PairingError {
            try? await io.send(.pairResult(PairResult(success: false, message: e.message)))
            throw e
        }
    }

    private static func receiveStep(_ io: MessageIO, round: Int) async throws -> PairStep {
        let m = try await io.receive()
        if case .pairStep(let s) = m, s.round == round { return s }
        throw failure(m)
    }

    private static func failure(_ m: ControlMessage) -> PairingError {
        if case .pairResult(let r) = m { return PairingError(r.message.isEmpty ? String(localized: "Emparejamiento rechazado") : r.message) }
        return PairingError(String(localized: "Mensaje inesperado durante el emparejamiento: \(m.name)"))
    }
}

/// Failed-pairing limiter on the phone: 5 failures within 10 minutes block new attempts.
final class PairingThrottle {
    private var failures: [Date] = []
    private let lock = NSLock()

    func allowed() -> Bool {
        lock.lock(); defer { lock.unlock() }
        failures.removeAll { Date().timeIntervalSince($0) > 600 }
        return failures.count < 5
    }

    func recordFailure() { lock.lock(); failures.append(Date()); lock.unlock() }
    func reset() { lock.lock(); failures.removeAll(); lock.unlock() }
}
