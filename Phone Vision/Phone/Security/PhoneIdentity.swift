#if os(iOS)
import Foundation
import Security

/// The phone's long-term identity for Wi-Fi: an EC P-256 key in the Keychain (this device only)
/// with a self-signed certificate. Its SHA-256 fingerprint is the phone id (`HelloAck.device_id`)
/// that the Mac pins.
final class PhoneIdentity {
    static let shared = PhoneIdentity()

    private static let keyTag = Data("com.phonevision.identity.key".utf8)
    private static let certLabel = "PhoneVision identity"

    private(set) var identity: SecIdentity?
    private(set) var fingerprint: String = ""
    private(set) var error: String?

    private init() {}

    /// Loads the identity, creating it the first time. Safe to call repeatedly.
    @discardableResult
    func load(commonName: String) -> Bool {
        if identity != nil { return true }
        do {
            if let existing = Self.findIdentity() {
                try use(existing)
                return true
            }
            let key = try Self.loadOrCreateKey()
            let der = try SelfSignedCertificate.make(privateKey: key, commonName: commonName)
            guard let cert = SecCertificateCreateWithData(nil, der as CFData) else {
                throw TransportError(String(localized: "No se pudo crear el certificado"))
            }
            let add: [String: Any] = [
                kSecClass as String: kSecClassCertificate,
                kSecValueRef as String: cert,
                kSecAttrLabel as String: Self.certLabel,
            ]
            let status = SecItemAdd(add as CFDictionary, nil)
            guard status == errSecSuccess || status == errSecDuplicateItem else {
                throw TransportError("Keychain: no se pudo guardar el certificado (\(status))")
            }
            guard let created = Self.findIdentity() else { throw TransportError(String(localized: "Keychain: no se encontró la identidad")) }
            try use(created)
            return true
        } catch {
            self.error = error.localizedDescription
            Log.error("Identity: \(error.localizedDescription)")
            return false
        }
    }

    private func use(_ id: SecIdentity) throws {
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(id, &cert) == errSecSuccess, let cert else {
            throw TransportError(String(localized: "La identidad no tiene certificado"))
        }
        identity = id
        fingerprint = certificateFingerprint(cert)
    }

    /// Deletes key and certificate (a new identity means every desktop must pair again).
    func reset() {
        SecItemDelete([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: Self.certLabel] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: Self.keyTag] as CFDictionary)
        identity = nil
        fingerprint = ""
    }

    private static func findIdentity() -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: certLabel,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let item else { return nil }
        return (item as! SecIdentity)
    }

    private static func loadOrCreateKey() throws -> SecKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: keyTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let item {
            return (item as! SecKey)
        }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecAttrLabel as String: certLabel,
            ] as [String: Any],
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw error!.takeRetainedValue() as Error
        }
        return key
    }
}

/// Minimal DER/X.509 v3 builder for a self-signed ECDSA P-256 certificate.
enum SelfSignedCertificate {
    static func make(privateKey: SecKey, commonName: String) throws -> Data {
        guard let pub = SecKeyCopyPublicKey(privateKey),
              let point = SecKeyCopyExternalRepresentation(pub, nil) as Data? else {
            throw TransportError(String(localized: "No se pudo leer la clave pública"))
        }
        var serial = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &serial)
        serial[0] &= 0x7F
        let ecdsaSha256 = seq(oid("1.2.840.10045.4.3.2"))
        let name = seq(set(seq(oid("2.5.4.3") + tlv(0x0C, Data(commonName.utf8)))))
        let now = Date().addingTimeInterval(-86_400)
        let notAfter = Calendar(identifier: .gregorian).date(byAdding: .year, value: 30, to: now)!
        let validity = seq(utcTime(now) + generalizedTime(notAfter))
        let spki = seq(seq(oid("1.2.840.10045.2.1") + oid("1.2.840.10045.3.1.7")) + bitString(point))
        // Extensions: basicConstraints CA:false (critical) and keyUsage digitalSignature.
        let basicConstraints = seq(oid("2.5.29.19") + tlv(0x01, Data([0xFF])) + tlv(0x04, seq(Data())))
        let keyUsage = seq(oid("2.5.29.15") + tlv(0x01, Data([0xFF])) + tlv(0x04, tlv(0x03, Data([0x07, 0x80]))))
        let extensions = tlv(0xA3, seq(basicConstraints + keyUsage))
        let tbs = seq(
            tlv(0xA0, integer(Data([2]))) + integer(Data(serial)) + ecdsaSha256 + name + validity + name + spki + extensions
        )
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &error) as Data? else {
            throw error!.takeRetainedValue() as Error
        }
        return seq(tbs + ecdsaSha256 + bitString(signature))
    }

    // MARK: DER

    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var d = Data([tag])
        let n = content.count
        if n < 0x80 {
            d.append(UInt8(n))
        } else {
            var bytes: [UInt8] = []
            var v = n
            while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
            d.append(0x80 | UInt8(bytes.count))
            d.append(contentsOf: bytes)
        }
        d.append(content)
        return d
    }

    static func seq(_ c: Data) -> Data { tlv(0x30, c) }
    static func set(_ c: Data) -> Data { tlv(0x31, c) }

    static func integer(_ bytes: Data) -> Data {
        var b = [UInt8](bytes)
        while b.count > 1 && b[0] == 0 && b[1] & 0x80 == 0 { b.removeFirst() }
        if let f = b.first, f & 0x80 != 0 { b.insert(0, at: 0) }
        return tlv(0x02, Data(b))
    }

    static func bitString(_ bytes: Data) -> Data { tlv(0x03, Data([0]) + bytes) }

    static func oid(_ dotted: String) -> Data {
        let parts = dotted.split(separator: ".").compactMap { UInt64($0) }
        var out = Data([UInt8(parts[0] * 40 + parts[1])])
        for var v in parts.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(v & 0x7F)]
            v >>= 7
            while v > 0 { chunk.insert(UInt8(v & 0x7F) | 0x80, at: 0); v >>= 7 }
            out.append(contentsOf: chunk)
        }
        return tlv(0x06, out)
    }

    private static func timeString(_ date: Date, _ format: String) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return Data(f.string(from: date).utf8)
    }

    static func utcTime(_ d: Date) -> Data { tlv(0x17, timeString(d, "yyMMddHHmmss'Z'")) }
    static func generalizedTime(_ d: Date) -> Data { tlv(0x18, timeString(d, "yyyyMMddHHmmss'Z'")) }
}
#endif
