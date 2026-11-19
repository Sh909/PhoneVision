#if os(iOS)
import Foundation

/// Desktops paired over Wi-Fi: desktop id → name, SHA-256 of the issued token, date.
/// Only the hash is stored, never the token itself.
struct TrustedDesktop: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var tokenHash: String
    var pairedAt: Date
}

final class TrustedDesktops {
    private let key = "pv.trustedDesktops"
    private let lock = NSLock()

    func list() -> [TrustedDesktop] {
        lock.lock(); defer { lock.unlock() }
        return load().sorted { $0.pairedAt > $1.pairedAt }
    }

    func isTrusted(desktopId: String, token: String) -> Bool {
        guard !desktopId.isEmpty, !token.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        guard let entry = load().first(where: { $0.id == desktopId }) else { return false }
        return constantTimeEqual(Data(entry.tokenHash.utf8), Data(PairingSecrets.hashToken(token).utf8))
    }

    func add(desktopId: String, name: String, token: String) {
        lock.lock(); defer { lock.unlock() }
        var all = load().filter { $0.id != desktopId }
        all.append(TrustedDesktop(id: desktopId, name: name, tokenHash: PairingSecrets.hashToken(token), pairedAt: Date()))
        save(all)
    }

    func forget(_ desktopId: String) {
        lock.lock(); defer { lock.unlock() }
        save(load().filter { $0.id != desktopId })
    }

    func forgetAll() {
        lock.lock(); defer { lock.unlock() }
        save([])
    }

    private func load() -> [TrustedDesktop] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([TrustedDesktop].self, from: data)) ?? []
    }

    private func save(_ list: [TrustedDesktop]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
}
#endif
