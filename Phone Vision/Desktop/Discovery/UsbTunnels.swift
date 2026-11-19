#if os(macOS)
import Foundation
import Network

// MARK: - Raw NWConnection helpers

extension NWConnection {
    func startAndWait(timeout: Double = 3) async throws {
        let queue = DispatchQueue(label: "pv-tunnel")
        try await withTimeout(timeout, "Tiempo de conexión agotado") { [self] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = OnceFlag()
                stateUpdateHandler = { state in
                    switch state {
                    case .ready: if once.fire() { cont.resume() }
                    case .failed(let e), .waiting(let e): if once.fire() { cont.resume(throwing: e) }
                    case .cancelled: if once.fire() { cont.resume(throwing: TransportError("Conexión cancelada")) }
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
                else { cont.resume(throwing: TransportError(done ? "Conexión cerrada" : "Lectura incompleta")) }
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
        guard len >= 16, len < 4 << 20 else { throw TransportError("usbmuxd: respuesta inválida") }
        let body = try await c.receiveExactly(len - 16)
        guard let dict = try PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any] else {
            throw TransportError("usbmuxd: respuesta ilegible")
        }
        return dict
    }

    private static func open() async throws -> NWConnection {
        guard FileManager.default.fileExists(atPath: socketPath) else { throw TransportError("usbmuxd no está disponible") }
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
        let reply = try await withTimeout(3, "usbmuxd no respondió") { try await readReply(c) }
        let code = reply["Number"] as? Int ?? -1
        guard code == 0 else {
            c.cancel()
            switch code {
            case 3: throw TransportError("No se pudo conectar: ¿está abierta PhoneVision en el iPhone?")
            case 2: throw TransportError("El iPhone se desconectó")
            default: throw TransportError("usbmuxd rechazó la conexión (\(code))")
            }
        }
        return c
    }
}

// MARK: - adb (Android over USB)

struct AdbDevice: Hashable, Identifiable {
    let serial: String
    let state: String
    let model: String
    var id: String { serial }
    var ready: Bool { state == "device" }
}

/// Talks to the adb server (127.0.0.1:5037) with its host protocol. Instead of `adb forward`
/// it opens `tcp:47800` on the device through the server, so no port bookkeeping is needed.
enum Adb {
    static let phonePackage = "com.example.phonevision"

    static func adbPath() -> String? {
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let p = env["PHONEVISION_ADB"] { candidates.append(p) }
        for k in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] { if let h = env[k] { candidates.append("\(h)/platform-tools/adb") } }
        candidates += [NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func request(_ c: NWConnection, _ text: String) async throws {
        let payload = Data(text.utf8)
        try await c.sendAsync(Data(String(format: "%04x", payload.count).utf8) + payload)
        let status = String(decoding: try await c.receiveExactly(4), as: UTF8.self)
        if status == "OKAY" { return }
        var message = "adb: \(status)"
        if let lenText = try? await c.receiveExactly(4), let n = Int(String(decoding: lenText, as: UTF8.self), radix: 16),
           let m = try? await c.receiveExactly(n) {
            message = "adb: " + String(decoding: m, as: UTF8.self)
        }
        throw TransportError(message)
    }

    private static func open(startIfNeeded: Bool) async throws -> NWConnection {
        let c = NWConnection(host: "127.0.0.1", port: 5037, using: .tcp)
        do {
            try await c.startAndWait(timeout: 1)
            return c
        } catch {
            c.cancel()
            guard startIfNeeded, let adb = adbPath() else { throw error }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: adb)
            p.arguments = ["start-server"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            return try await open(startIfNeeded: false)
        }
    }

    private static var startAttempted = false

    static func devices() async -> [AdbDevice] {
        do {
            let c = try await open(startIfNeeded: !startAttempted && adbPath() != nil)
            startAttempted = true
            defer { c.cancel() }
            try await request(c, "host:devices-l")
            let n = Int(String(decoding: try await c.receiveExactly(4), as: UTF8.self), radix: 16) ?? 0
            let text = String(decoding: try await c.receiveExactly(n), as: UTF8.self)
            return parseDevices(text)
        } catch {
            startAttempted = true
            return []
        }
    }

    static func parseDevices(_ text: String) -> [AdbDevice] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { return nil }
            let model = parts.first { $0.hasPrefix("model:") }.map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
            return AdbDevice(serial: String(parts[0]), state: String(parts[1]), model: model ?? String(parts[0]))
        }
    }

    /// Stream to `tcp:<port>` on the device, through the adb server.
    static func connect(serial: String, port: UInt16) async throws -> NWConnection {
        let c = try await open(startIfNeeded: true)
        do {
            try await request(c, "host:transport:\(serial)")
            try await request(c, "tcp:\(port)")
            return c
        } catch {
            c.cancel()
            if let e = error as? TransportError, e.message.contains("closed") || e.message.contains("Conexión cerrada") {
                throw TransportError("No se pudo conectar: ¿está abierta PhoneVision en el teléfono y el servicio iniciado?")
            }
            throw error
        }
    }

    /// Opens the phone app and starts its service.
    static func launchApp(serial: String) async throws {
        let c = try await open(startIfNeeded: true)
        defer { c.cancel() }
        try await request(c, "host:transport:\(serial)")
        try await request(c, "shell:am start -n \(phonePackage)/.MainActivity --ez autostart true")
        _ = try? await c.receiveExactly(1)
    }
}
#endif
