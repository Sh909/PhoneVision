#if os(macOS)
import Foundation
import Network

// MARK: - Raw NWConnection helpers

extension NWConnection {
    func startAndWait(timeout: Double = 3) async throws {
        let queue = DispatchQueue(label: "pv-tunnel")
        try await withTimeout(timeout, String(localized: "Tiempo de conexión agotado")) { [self] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = OnceFlag()
                stateUpdateHandler = { state in
                    switch state {
                    case .ready: if once.fire() { cont.resume() }
                    case .failed(let e), .waiting(let e): if once.fire() { cont.resume(throwing: e) }
                    case .cancelled: if once.fire() { cont.resume(throwing: TransportError(String(localized: "Conexión cancelada"))) }
                    default: break
                    }
                }
                start(queue: queue)
            }
        }
        stateUpdateHandler = nil
    }

    func sendAsync(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            send(content: data, completion: .contentProcessed { e in
                if let e { cont.resume(throwing: e) } else { cont.resume() }
            })
        }
    }

    func receiveExactly(_ n: Int) async throws -> Data {
        if n == 0 { return Data() }
        return try await withCheckedThrowingContinuation { cont in
            receive(minimumIncompleteLength: n, maximumLength: n) { data, _, done, e in
                if let e { cont.resume(throwing: e) }
                else if let data, data.count == n { cont.resume(returning: data) }
                else { cont.resume(throwing: TransportError(done ? String(localized: "Conexión cerrada") : String(localized: "Lectura incompleta"))) }
            }
        }
    }
}

// MARK: - usbmuxd (iPhone / iPad over USB)

struct UsbIPhone: Hashable, Identifiable {
    let deviceId: Int
    let udid: String
    var id: String { udid }
}

/// Client of usbmuxd (/var/run/usbmuxd): lists iOS devices on USB and opens a TCP tunnel to a
/// port on the device (the phone app listens on loopback:47800).
enum UsbMux {
    static let socketPath = "/var/run/usbmuxd"

    private static func message(_ dict: [String: Any], tag: UInt32) throws -> Data {
        var body = dict
        body["ClientVersionString"] = "PhoneVision"
        body["ProgName"] = "PhoneVision"
        let plist = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        var d = Data()
        func le(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        le(UInt32(16 + plist.count)); le(1); le(8); le(tag)
        d.append(plist)
        return d
    }

    private static func readReply(_ c: NWConnection) async throws -> [String: Any] {
        let header = try await c.receiveExactly(16)
        let len = Int(UInt32(header[0]) | UInt32(header[1]) << 8 | UInt32(header[2]) << 16 | UInt32(header[3]) << 24)
        guard len >= 16, len < 4 << 20 else { throw TransportError(String(localized: "usbmuxd: respuesta inválida")) }
        let body = try await c.receiveExactly(len - 16)
        guard let dict = try PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any] else {
            throw TransportError(String(localized: "usbmuxd: respuesta ilegible"))
        }
        return dict
    }

    private static func open() async throws -> NWConnection {
        guard FileManager.default.fileExists(atPath: socketPath) else { throw TransportError(String(localized: "usbmuxd no está disponible")) }
        let c = NWConnection(to: .unix(path: socketPath), using: .tcp)
        try await c.startAndWait()
        return c
    }

    /// iOS devices connected by cable (Wi-Fi-synced devices are ignored).
    static func list() async -> [UsbIPhone] {
        do {
            let c = try await open()
            defer { c.cancel() }
            try await c.sendAsync(try message(["MessageType": "ListDevices"], tag: 1))
            let reply = try await withTimeout(2, "usbmuxd") { try await readReply(c) }
            let list = reply["DeviceList"] as? [[String: Any]] ?? []
            return list.compactMap { entry in
                guard let props = entry["Properties"] as? [String: Any],
                      (props["ConnectionType"] as? String) == "USB",
                      let id = (props["DeviceID"] as? Int) ?? (entry["DeviceID"] as? Int) else { return nil }
                return UsbIPhone(deviceId: id, udid: props["SerialNumber"] as? String ?? "\(id)")
            }
        } catch {
            return []
        }
    }

    /// Opens a raw stream to `port` on the device. The returned connection is ready.
    static func connect(deviceId: Int, port: UInt16) async throws -> NWConnection {
        let c = try await open()
        let swapped = Int((port & 0xFF) << 8 | port >> 8)   // network byte order, as usbmuxd expects
        try await c.sendAsync(try message(["MessageType": "Connect", "DeviceID": deviceId, "PortNumber": swapped], tag: 2))
        let reply = try await withTimeout(3, String(localized: "usbmuxd no respondió")) { try await readReply(c) }
        let code = reply["Number"] as? Int ?? -1
        guard code == 0 else {
            c.cancel()
            switch code {
            case 3: throw TransportError(String(localized: "No se pudo conectar: ¿está abierta PhoneVision en el iPhone?"))
            case 2: throw TransportError(String(localized: "El iPhone se desconectó"))
            default: throw TransportError(String(localized: "usbmuxd rechazó la conexión (\(code))"))
            }
        }
        return c
    }
}

#endif
