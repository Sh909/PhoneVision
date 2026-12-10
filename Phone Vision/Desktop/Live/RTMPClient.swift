#if os(macOS)
import Foundation
import Network

/// Publishes one stream to an RTMP or RTMPS server (YouTube, Twitch, Facebook, a custom one):
/// handshake, connect → releaseStream / FCPublish → createStream → publish, then audio and video
/// messages. Answers the server's controls (acknowledgements, pings, chunk size).
final class RTMPClient: @unchecked Sendable {
    struct Endpoint {
        let host: String
        let port: UInt16
        let tls: Bool
        let app: String
        let tcUrl: String

        /// rtmp://host[:port]/app[/more]  or  rtmps://… (port 443 by default).
        init?(_ url: String) {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let u = URLComponents(string: trimmed), let scheme = u.scheme?.lowercased(),
                  scheme == "rtmp" || scheme == "rtmps", let host = u.host, !host.isEmpty else { return nil }
            tls = scheme == "rtmps"
            self.host = host
            port = UInt16(u.port ?? (tls ? 443 : 1935))
            var path = u.path
            while path.hasPrefix("/") { path.removeFirst() }
            while path.hasSuffix("/") { path.removeLast() }
            guard !path.isEmpty else { return nil }
            app = path
            tcUrl = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
    }

    enum Failure: Error, LocalizedError {
        case badURL, timeout(String), rejected(String), closed(String)
        var errorDescription: String? {
            switch self {
            case .badURL: return String(localized: "La dirección del servidor no es válida (debe empezar por rtmp:// o rtmps://)")
            case .timeout(let s): return String(localized: "El servidor no respondió (\(s))")
            case .rejected(let s): return s
            case .closed(let s): return s
            }
        }
    }

    private let queue = DispatchQueue(label: "pv-rtmp")
    private let lock = NSLock()
    private var connection: NWConnection?
    private var reader = RTMPChunkReader()
    private var writer = RTMPChunkWriter()
    private var handshakeBuffer = Data()
    private var handshakeDone = false
    private var handshakeWaiter: CheckedContinuation<Void, Error>?
    private var waiters: [Double: CheckedContinuation<[AMF0], Error>] = [:]
    private var statusWaiter: CheckedContinuation<AMF0, Error>?
    private var nextTransaction: Double = 1
    private var streamID: UInt32 = 0
    private var windowAckSize: UInt32 = 2_500_000
    private var received: UInt64 = 0
    private var lastAck: UInt64 = 0
    private var pending = 0
    private var closedReason: String?

    /// The connection ended while publishing (network, server closed it…).
    var onClosed: ((String) -> Void)?

    /// Bytes handed to the network but not sent yet (to detect a slow connection).
    var pendingBytes: Int { lock.lock(); defer { lock.unlock() }; return pending }

    // MARK: Connecting

    func connect(url: String, key: String) async throws {
        guard let ep = Endpoint(url) else { throw Failure.badURL }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 10
        let params = ep.tls ? NWParameters(tls: NWProtocolTLS.Options(), tcp: tcp) : NWParameters(tls: nil, tcp: tcp)
        let c = NWConnection(host: .init(ep.host), port: .init(rawValue: ep.port)!, using: params)
        lock.withLock { connection = c }
        try await withTimeout(15, "conexión") { [self] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = OnceFlag()
                c.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: if once.fire() { cont.resume() }
                    case .failed(let e), .waiting(let e): if once.fire() { cont.resume(throwing: e) } else { self?.closed(String(localized: "Conexión perdida: \(e.localizedDescription)")) }
                    case .cancelled: if once.fire() { cont.resume(throwing: Failure.closed(String(localized: "Conexión cancelada"))) }
                    default: break
                    }
                }
                c.start(queue: queue)
            }
        }
        receive()
        // Handshake: C0 + C1, then S0 S1 S2, then C2 (= S1).
        var c1 = Data([3])
        c1.appendBE(UInt32(0))
        c1.appendBE(UInt32(0))
        c1.append(Data((0..<1528).map { _ in UInt8.random(in: 0...255) }))
        try await withTimeout(10, "saludo") { [self] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock(); handshakeWaiter = cont; lock.unlock()
                send(c1)
            }
        }
        writer.chunkSize = 4096
        sendMessage(RTMPMessage(type: RTMPMessage.setChunkSize, streamID: 0, timestamp: 0, payload: .be32(4096)), csid: 2)

        let connect = try await command("connect", [.object([
            ("app", .string(ep.app)), ("type", .string("nonprivate")),
            ("flashVer", .string("FMLE/3.0 (compatible; PhoneVision)")), ("tcUrl", .string(ep.tcUrl)),
        ])])
        if connect.first?.string == "_error" { throw Failure.rejected("El servidor rechazó la conexión: \(Self.describe(connect))") }
        sendCommand("releaseStream", transaction: next(), [.null, .string(key)])
        sendCommand("FCPublish", transaction: next(), [.null, .string(key)])
        let created = try await command("createStream", [.null])
        guard created.first?.string == "_result", let id = created.dropFirst(3).first?.number else {
            throw Failure.rejected(String(localized: "El servidor no creó la emisión: \(Self.describe(created))"))
        }
        lock.withLock { streamID = UInt32(id) }
        let status = try await withTimeout(10, "publicar") { [self] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<AMF0, Error>) in
                lock.lock(); statusWaiter = cont; lock.unlock()
                sendCommand("publish", transaction: next(), [.null, .string(key), .string("live")], stream: UInt32(id))
            }
        }
        let code = status["code"]?.string ?? ""
        guard code == "NetStream.Publish.Start" else {
            throw Failure.rejected(code == "NetStream.Publish.BadName" || code.contains("Denied")
                ? String(localized: "El servidor no aceptó la clave de transmisión (\(code))")
                : String(localized: "El servidor rechazó la emisión: \(status["description"]?.string ?? code)"))
        }
    }

    func close() {
        lock.lock()
        let c = connection
        connection = nil
        closedReason = "cerrada"
        let id = streamID
        lock.unlock()
        guard let c else { return }
        // Tell the server we are done, then close.
        if id != 0 {
            let body = AMF0.encode([.string("deleteStream"), .number(0), .null, .number(Double(id))])
            let data = writer.chunks(RTMPMessage(type: RTMPMessage.commandAMF0, streamID: 0, timestamp: 0, payload: body), csid: 3)
            c.send(content: data, completion: .contentProcessed { _ in c.cancel() })
        } else {
            c.cancel()
        }
    }

    // MARK: Publishing

    func sendMetadata(width: Int, height: Int, fps: Int, videoKbps: Int, audio: (rate: Int, channels: Int)?) {
        var props: [(String, AMF0)] = [
            ("width", .number(Double(width))), ("height", .number(Double(height))),
            ("framerate", .number(Double(fps))), ("videocodecid", .number(7)),
            ("videodatarate", .number(Double(videoKbps))), ("encoder", .string("PhoneVision")),
        ]
        if let a = audio {
            props += [("audiocodecid", .number(10)), ("audiosamplerate", .number(Double(a.rate))),
                      ("audiochannels", .number(Double(a.channels))), ("stereo", .bool(a.channels > 1))]
        }
        let body = AMF0.encode([.string("@setDataFrame"), .string("onMetaData"), .ecmaArray(props)])
        sendMessage(RTMPMessage(type: RTMPMessage.dataAMF0, streamID: currentStream, timestamp: 0, payload: body), csid: 4)
    }

    func sendVideo(_ payload: Data, timestampMs: UInt32) {
        sendMessage(RTMPMessage(type: RTMPMessage.video, streamID: currentStream, timestamp: timestampMs, payload: payload), csid: 6)
    }

    func sendAudio(_ payload: Data, timestampMs: UInt32) {
        sendMessage(RTMPMessage(type: RTMPMessage.audio, streamID: currentStream, timestamp: timestampMs, payload: payload), csid: 5)
    }

    private var currentStream: UInt32 { lock.lock(); defer { lock.unlock() }; return streamID }

    // MARK: Commands

    private func next() -> Double {
        lock.lock(); defer { lock.unlock() }
        let t = nextTransaction
        nextTransaction += 1
        return t
    }

    private func command(_ name: String, _ args: [AMF0]) async throws -> [AMF0] {
        let t = next()
        return try await withTimeout(10, name) { [self] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[AMF0], Error>) in
                lock.lock(); waiters[t] = cont; lock.unlock()
                sendCommand(name, transaction: t, args)
            }
        }
    }

    private func sendCommand(_ name: String, transaction: Double, _ args: [AMF0], stream: UInt32 = 0) {
        let body = AMF0.encode([.string(name), .number(transaction)] + args)
        sendMessage(RTMPMessage(type: RTMPMessage.commandAMF0, streamID: stream, timestamp: 0, payload: body), csid: stream == 0 ? 3 : 4)
    }

    private static func describe(_ values: [AMF0]) -> String {
        for v in values {
            if let d = v["description"]?.string { return d }
            if let c = v["code"]?.string { return c }
        }
        return String(localized: "sin detalles")
    }

    // MARK: Network

    private func sendMessage(_ m: RTMPMessage, csid: UInt8) {
        send(writer.chunks(m, csid: csid))
    }

    private func send(_ data: Data) {
        lock.lock()
        guard let c = connection else { lock.unlock(); return }
        pending += data.count
        lock.unlock()
        c.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.lock.lock(); self.pending -= data.count; self.lock.unlock()
            if let error { self.closed(String(localized: "No se pudo enviar: \(error.localizedDescription)")) }
        })
    }

    private func receive() {
        lock.lock(); let c = connection; lock.unlock()
        c?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.handle(data) }
            if let error { self.closed(String(localized: "Conexión perdida: \(error.localizedDescription)")); return }
            if complete { self.closed(String(localized: "El servidor cerró la conexión")); return }
            self.receive()
        }
    }

    private func handle(_ data: Data) {
        lock.lock()
        received += UInt64(data.count)
        let ackDue = received - lastAck >= UInt64(windowAckSize)
        if ackDue { lastAck = received }
        let total = received
        let doneHandshake = handshakeDone
        lock.unlock()
        if ackDue {
            sendMessage(RTMPMessage(type: RTMPMessage.acknowledgement, streamID: 0, timestamp: 0, payload: .be32(UInt32(truncatingIfNeeded: total))), csid: 2)
        }
        guard doneHandshake else {
            handshakeBuffer.append(data)
            guard handshakeBuffer.count >= 1 + 1536 * 2 else { return }
            let s1 = handshakeBuffer.subdata(in: (handshakeBuffer.startIndex + 1)..<(handshakeBuffer.startIndex + 1 + 1536))
            let rest = handshakeBuffer.dropFirst(1 + 1536 * 2)
            send(s1)   // C2
            lock.lock()
            handshakeDone = true
            let w = handshakeWaiter
            handshakeWaiter = nil
            lock.unlock()
            w?.resume()
            if !rest.isEmpty { handle(Data(rest)) }
            return
        }
        for m in reader.feed(data) { message(m) }
    }

    private func message(_ m: RTMPMessage) {
        let p = m.payload
        func u32(_ at: Int) -> UInt32 {
            UInt32(p[p.startIndex + at]) << 24 | UInt32(p[p.startIndex + at + 1]) << 16 | UInt32(p[p.startIndex + at + 2]) << 8 | UInt32(p[p.startIndex + at + 3])
        }
        switch m.type {
        case RTMPMessage.windowAckSize where p.count >= 4:
            lock.lock(); windowAckSize = max(u32(0), 1); lock.unlock()
        case RTMPMessage.userControl where p.count >= 6:
            // Ping request (6) → pong (7) with the same timestamp.
            if p[p.startIndex] == 0 && p[p.startIndex + 1] == 6 {
                var body = Data([0, 7])
                body.append(p[(p.startIndex + 2)..<(p.startIndex + 6)])
                sendMessage(RTMPMessage(type: RTMPMessage.userControl, streamID: 0, timestamp: 0, payload: body), csid: 2)
            }
        case RTMPMessage.commandAMF0:
            let values = AMF0.decode(p)
            guard let name = values.first?.string else { return }
            if name == "_result" || name == "_error", let t = values.dropFirst().first?.number {
                lock.lock(); let w = waiters.removeValue(forKey: t); lock.unlock()
                w?.resume(returning: values)
            } else if name == "onStatus" {
                let info = values.dropFirst(3).first ?? .null
                lock.lock(); let w = statusWaiter; statusWaiter = nil; lock.unlock()
                if let w {
                    w.resume(returning: info)
                } else if info["level"]?.string == "error" {
                    closed(String(localized: "El servidor detuvo la emisión: \(info["description"]?.string ?? info["code"]?.string ?? "error")"))
                }
            }
        default:
            break
        }
    }

    private func closed(_ reason: String) {
        lock.lock()
        guard closedReason == nil else { lock.unlock(); return }
        closedReason = reason
        let c = connection
        connection = nil
        let hw = handshakeWaiter; handshakeWaiter = nil
        let sw = statusWaiter; statusWaiter = nil
        let ws = waiters.values; waiters.removeAll()
        lock.unlock()
        c?.cancel()
        hw?.resume(throwing: Failure.closed(reason))
        sw?.resume(throwing: Failure.closed(reason))
        ws.forEach { $0.resume(throwing: Failure.closed(reason)) }
        onClosed?(reason)
    }
}
#endif
