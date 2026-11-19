#if os(macOS)
import Foundation
import Network
import Combine

/// A phone announced over mDNS (`_phonevision._tcp`).
struct WifiPhone: Hashable, Identifiable {
    let serviceName: String
    let name: String
    /// First 12 hex digits of the certificate fingerprint (TXT `id`).
    let shortId: String
    let version: String
    let endpoint: NWEndpoint
    var id: String { serviceName }
}

/// Bonjour browser for phones (Android and iPhone advertise the same service and TXT keys).
@MainActor
final class WifiDiscovery: ObservableObject {
    @Published private(set) var phones: [WifiPhone] = []
    @Published private(set) var error: String?
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: WireProtocol.serviceType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let list = results.compactMap { r -> WifiPhone? in
                guard case .service(let name, _, _, _) = r.endpoint else { return nil }
                var txt: [String: String] = [:]
                if case .bonjour(let record) = r.metadata { txt = record.dictionary }
                return WifiPhone(serviceName: name,
                                 name: txt["name"] ?? name.replacingOccurrences(of: "PhoneVision ", with: ""),
                                 shortId: txt["id"] ?? "", version: txt["v"] ?? "", endpoint: r.endpoint)
            }.sorted { $0.name < $1.name }
            Task { @MainActor in self?.phones = list }
        }
        b.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .failed(let e), .waiting(let e): self?.error = "Descubrimiento: \(e.localizedDescription)"
                case .ready: self?.error = nil
                default: break
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}
#endif
