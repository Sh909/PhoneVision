import Foundation
import Network
import CryptoKit
import os

private let pvLog = Logger(subsystem: "PhoneVision", category: "pv")

/// Logging without importing `os` everywhere (messages are public: they contain no secrets).
enum Log {
    static func info(_ s: String) { pvLog.info("\(s, privacy: .public)") }
    static func error(_ s: String) { pvLog.error("\(s, privacy: .public)") }
    static func debug(_ s: String) { pvLog.debug("\(s, privacy: .public)") }
}

struct TransportError: Error, LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Runs `body` and fails with `TransportError` if it takes longer than `seconds`.
///
/// On timeout `body` is cancelled but NOT awaited: a task group would wait for it, and a
/// continuation that ignores cancellation (an NWConnection stuck in `.preparing` while the phone
/// is gone) would then hang the caller forever — the Mac stayed in "Reconectando…" for good.
func withTimeout<T>(_ seconds: Double, _ what: String, _ body: @escaping () async throws -> T) async throws -> T {
    let gate = TimeoutGate<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            guard gate.arm(cont) else { return }
            let work = Task {
                do { gate.finish(.success(try await body())) } catch { gate.finish(.failure(error)) }
            }
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                gate.finish(.failure(TransportError(what)))
            }
            gate.track(work: work, timer: timer)
        }
    } onCancel: {
        gate.finish(.failure(CancellationError()))
    }
}

/// Resumes the `withTimeout` continuation exactly once and cancels whichever task lost.
private final class TimeoutGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?
    private var done = false
    private var pending: Result<T, Error>?
    private var tasks: [Task<Void, Never>] = []

    /// False when the caller was cancelled before the continuation existed (resumed at once).
    func arm(_ c: CheckedContinuation<T, Error>) -> Bool {
        lock.lock()
        if done, let r = pending {
            pending = nil
            lock.unlock()
            c.resume(with: r)
            return false
        }
        cont = c
        lock.unlock()
        return true
    }

    func track(work: Task<Void, Never>, timer: Task<Void, Never>) {
        lock.lock()
        let finished = done
        if !finished { tasks = [work, timer] }
        lock.unlock()
        if finished { work.cancel(); timer.cancel() }
    }

    func finish(_ r: Result<T, Error>) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let c = cont
        cont = nil
        if c == nil { pending = r }
        let t = tasks
        tasks = []
        lock.unlock()
        t.forEach { $0.cancel() }
        c?.resume(with: r)
    }
}

/// Bounded queue of video packets with GOP-aware dropping.
///
/// On overflow everything queued is discarded and delta frames are refused until the next
/// keyframe; `onCongestion` lets the producer emit that keyframe right away. Packets are handed
/// one at a time to `drain`, which must call its completion when done (network send finished,
/// or frame decoded), so the queue reflects the real backlog.
final class VideoSendQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [VideoPacket] = []
    private var waitingForKeyframe = false
    private var closed = false
    private var busy = false
    private let capacity: Int
    private let onCongestion: () -> Void
    private let drain: (VideoPacket, @escaping () -> Void) -> Void
    private(set) var droppedPackets: Int64 = 0

    init(capacity: Int, onCongestion: @escaping () -> Void = {}, drain: @escaping (VideoPacket, @escaping () -> Void) -> Void) {
        self.capacity = capacity
        self.onCongestion = onCongestion
        self.drain = drain
    }

    var dropped: Int64 { lock.lock(); defer { lock.unlock() }; return droppedPackets }

    @discardableResult
    func offer(_ packet: VideoPacket) -> Bool {
        var congested = false
        var accepted = true
        lock.lock()
        if closed { lock.unlock(); return false }
        if !packet.isConfig {
            if packet.isKeyframe { waitingForKeyframe = false }
            else if waitingForKeyframe { droppedPackets += 1; accepted = false }
        }
        if accepted && queue.count >= capacity && !packet.isConfig {
            let kept = queue.filter(\.isConfig)
            droppedPackets += Int64(queue.count - kept.count)
            queue = kept
            if !packet.isKeyframe {
                droppedPackets += 1
                waitingForKeyframe = true
                congested = true
                accepted = false
            }
        }
        if accepted { queue.append(packet) }
        lock.unlock()
        if congested { onCongestion() }
        pump()
        return accepted
    }

    private func pump() {
        lock.lock()
        guard !busy, !closed, !queue.isEmpty else { lock.unlock(); return }
        busy = true
        let next = queue.removeFirst()
        lock.unlock()
        drain(next) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.busy = false
            self.lock.unlock()
            self.pump()
        }
    }

    func clear() { lock.lock(); queue.removeAll(); lock.unlock() }

    func close() {
        lock.lock()
        closed = true
        queue.removeAll()
        lock.unlock()
    }
}

/// A framed, multiplexed PhoneVision connection over an `NWConnection` (TCP, TLS or a USB tunnel).
///
/// - Before `startReading`, frames are read on demand (`readControl`) for the handshake and pairing.
/// - After it, incoming frames are delivered to the callbacks on the connection's queue.
/// - Control and audio frames are written immediately; video goes through `videoQueue`.
final class FramedConnection: MessageIO, @unchecked Sendable {
    let connection: NWConnection
    let queue: DispatchQueue
    private let lock = NSLock()
    private var closedFlag = false
    private(set) var videoQueue: VideoSendQueue!

    var onControl: ((ControlMessage) -> Void)?
    var onVideo: ((VideoPacket) -> Void)?
    var onAudio: ((VideoPacket) -> Void)?
    /// Called once when the connection ends (nil error = clean close).
    var onClosed: ((Error?) -> Void)?
    /// Called when the video send queue overflows (link slower than the encoder).
    var onVideoCongestion: (() -> Void)?

    /// TLS peer certificate fingerprint (client side), when TLS was used.
    var peerFingerprint: String?

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closedFlag }

    var remoteDescription: String {
        switch connection.endpoint {
        case .hostPort(let host, let port): return "\(host):\(port)"
        default: return "\(connection.endpoint)"
        }
    }

    init(connection: NWConnection, videoCapacity: Int = 8, label: String = "pv-conn") {
        self.connection = connection
        queue = DispatchQueue(label: label, qos: .userInteractive)
        videoQueue = VideoSendQueue(capacity: videoCapacity, onCongestion: { [weak self] in
            self?.onVideoCongestion?()
        }, drain: { [weak self] packet, done in
            guard let self else { return }
            self.write(.video, packet.encode(), completion: done)
        })
    }

    // MARK: Lifecycle

    /// Starts the connection (if needed) and waits until it is ready.
    func open(timeout: Double = 5) async throws {
        try await withTimeout(timeout, String(localized: "Tiempo de conexión agotado")) { [self] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = OnceFlag()
                connection.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        if once.fire() { cont.resume() }
                    case .failed(let e):
                        if once.fire() { cont.resume(throwing: e) }
                        self?.closeInternal(e)
                    case .waiting(let e):
                        // Refused / unreachable: report instead of waiting forever.
                        if once.fire() { cont.resume(throwing: e) }
                    case .cancelled:
                        if once.fire() { cont.resume(throwing: TransportError(String(localized: "Conexión cancelada"))) }
                        self?.closeInternal(nil)
                    default: break
                    }
                }
                if connection.state == .setup {
                    connection.start(queue: queue)
                } else if connection.state == .ready, once.fire() {
                    cont.resume() // tunnel already opened (usbmuxd)
                }
            }
        }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let e): self?.closeInternal(e)
            case .cancelled: self?.closeInternal(nil)
            default: break
            }
        }
    }

    func close() {
        closeInternal(nil)
    }

    private func closeInternal(_ error: Error?) {
        lock.lock()
        if closedFlag { lock.unlock(); return }
        closedFlag = true
        lock.unlock()
        videoQueue.close()
        connection.cancel()
        let cb = onClosed
        onClosed = nil
        cb?(error)
    }

    // MARK: Reading

    private func receiveExactly(_ count: Int) async throws -> Data {
        if count == 0 { return Data() }
        return try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                if let error { cont.resume(throwing: error); return }
                if let data, data.count == count { cont.resume(returning: data); return }
                cont.resume(throwing: TransportError(isComplete ? String(localized: "El otro extremo cerró la conexión") : String(localized: "Lectura incompleta")))
            }
        }
    }

    func readFrame() async throws -> (FrameType, Data) {
        let header = try await receiveExactly(WireProtocol.frameHeaderSize)
        let (type, length) = try FrameCodec.parseHeader(header)
        return (type, try await receiveExactly(length))
    }

    /// Next control message (before `startReading`); media frames at this point are an error.
    func readControl() async throws -> ControlMessage {
        let (type, payload) = try await readFrame()
        guard type == .control else { throw ProtoError("Se esperaba un mensaje de control y llegó \(type)") }
        return try ControlMessage.decode(payload)
    }

    /// Starts delivering frames to the callbacks. Call once, after the handshake.
    func startReading() {
        readNextHeader()
    }

    private func readNextHeader() {
        connection.receive(minimumIncompleteLength: WireProtocol.frameHeaderSize, maximumLength: WireProtocol.frameHeaderSize) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error { self.closeInternal(error); return }
            guard let data, data.count == WireProtocol.frameHeaderSize else {
                self.closeInternal(isComplete ? nil : TransportError(String(localized: "Cabecera incompleta")))
                return
            }
            do {
                let (type, length) = try FrameCodec.parseHeader(data)
                self.readPayload(type, length)
            } catch {
                self.closeInternal(error)
            }
        }
    }

    private func readPayload(_ type: FrameType, _ length: Int) {
        let handle: (Data) -> Void = { [weak self] payload in
            guard let self else { return }
            do {
                switch type {
                case .control:
                    let m = try ControlMessage.decode(payload)
                    if case .unknown = m {} else { self.onControl?(m) }
                case .video: self.onVideo?(try VideoPacket.decode(payload))
                case .audio: self.onAudio?(try VideoPacket.decode(payload))
                }
            } catch {
                pvLog.error("Bad frame: \(error.localizedDescription)")
                self.closeInternal(error)
                return
            }
            if !self.isClosed { self.readNextHeader() }
        }
        if length == 0 { handle(Data()); return }
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error { self.closeInternal(error); return }
            guard let data, data.count == length else {
                self.closeInternal(isComplete ? nil : TransportError(String(localized: "Trama incompleta")))
                return
            }
            handle(data)
        }
    }

    // MARK: Writing

    private func write(_ type: FrameType, _ payload: Data, completion: (() -> Void)? = nil) {
        if isClosed { completion?(); return }
        var frame = FrameCodec.header(type, length: payload.count)
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            if let error { self?.closeInternal(error) }
            completion?()
        })
    }

    /// Fire-and-forget control message (errors close the connection).
    func sendControl(_ message: ControlMessage) {
        write(.control, message.encode())
    }

    /// Audio frames are tiny and must not be dropped with video GOPs: written directly.
    func sendAudio(_ packet: VideoPacket) {
        write(.audio, packet.encode())
    }

    /// Non-blocking: queues the packet, or drops it under congestion.
    @discardableResult
    func sendVideo(_ packet: VideoPacket) -> Bool { videoQueue.offer(packet) }

    // MARK: MessageIO (pairing)

    func send(_ message: ControlMessage) async throws {
        if isClosed { throw TransportError(String(localized: "Conexión cerrada")) }
        let frame = FrameCodec.encode(.control, message.encode())
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    func receive() async throws -> ControlMessage { try await readControl() }
}

/// Thread-safe one-shot flag (for continuations resumed from several callbacks).
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

// MARK: - Parameters

enum Transports {
    static func tcpOptions() -> NWProtocolTCP.Options {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        return tcp
    }

    /// Plain TCP (USB tunnels and loopback).
    static func plain() -> NWParameters {
        NWParameters(tls: nil, tcp: tcpOptions())
    }

    /// TLS client that accepts any certificate and records its SHA-256 fingerprint: trust is
    /// decided afterwards by pinning (known phone) or the PIN pairing (unknown phone).
    static func pinLaterTLS(fingerprintSink: @escaping (String) -> Void) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_verify_block(sec, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            if let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let leaf = chain.first {
                fingerprintSink(certificateFingerprint(leaf))
                complete(true)
            } else {
                complete(false)
            }
        }, DispatchQueue.global(qos: .userInitiated))
        return NWParameters(tls: tls, tcp: tcpOptions())
    }

    #if os(iOS)
    /// TLS server with the phone identity (self-signed certificate).
    static func tlsServer(identity: SecIdentity) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        if let id = sec_identity_create(identity) { sec_protocol_options_set_local_identity(sec, id) }
        return NWParameters(tls: tls, tcp: tcpOptions())
    }
    #endif
}

/// SHA-256 of the DER certificate, uppercase hex.
func certificateFingerprint(_ cert: SecCertificate) -> String {
    let der = SecCertificateCopyData(cert) as Data
    return Data(SHA256.hash(data: der)).map { String(format: "%02X", $0) }.joined()
}

/// Opening exchange (Hello / HelloAck), with a 5 s limit.
enum Handshake {
    static let timeout: Double = 5

    struct Rejected: Error, LocalizedError {
        let code: ErrorCode
        let message: String
        var errorDescription: String? { message }
    }

    /// Desktop side: sends Hello and returns the HelloAck (accepted, or pairing required).
    static func asClient(_ conn: FramedConnection, deviceName: String, deviceId: String, authToken: String) async throws -> HelloAck {
        let ackMessage: ControlMessage = try await withTimeout(timeout, String(localized: "El iPhone no respondió al saludo")) {
            try await conn.send(.hello(Hello(protocolVersion: WireProtocol.version, role: .desktop, deviceName: deviceName,
                                             appVersion: WireProtocol.appVersion, deviceId: deviceId, authToken: authToken)))
            return try await conn.readControl()
        }
        guard case .helloAck(let ack) = ackMessage else { throw ProtoError(String(localized: "Se esperaba HelloAck")) }
        if !ack.accepted && !ack.pairingRequired {
            let msg = ack.errorCode == .versionMismatch
                ? String(localized: "Versión de protocolo incompatible: esta app v\(WireProtocol.version), iPhone v\(ack.protocolVersion)")
                : (ack.errorMessage.isEmpty ? String(localized: "Conexión rechazada por el iPhone") : ack.errorMessage)
            throw Rejected(code: ack.errorCode, message: msg)
        }
        return ack
    }

    enum Decision {
        case accept
        case requirePairing
        case reject(ErrorCode, String)
    }

    /// Phone side: reads Hello and answers according to `decide`.
    static func asServer(_ conn: FramedConnection, deviceName: String, deviceId: String,
                         decide: @escaping (Hello) -> Decision) async throws -> (Hello, Decision) {
        let first: ControlMessage = try await withTimeout(timeout, String(localized: "La Mac no envió el saludo")) {
            try await conn.readControl()
        }
        guard case .hello(let hello) = first else { throw ProtoError(String(localized: "Se esperaba Hello")) }
        if hello.protocolVersion != WireProtocol.version {
            try await conn.send(.helloAck(HelloAck(accepted: false, deviceName: deviceName, errorCode: .versionMismatch,
                                                   errorMessage: "Protocol \(hello.protocolVersion) not supported (expected \(WireProtocol.version))",
                                                   deviceId: deviceId)))
            throw Rejected(code: .versionMismatch, message: "Peer protocol \(hello.protocolVersion)")
        }
        let decision = decide(hello)
        switch decision {
        case .accept:
            try await conn.send(.helloAck(HelloAck(accepted: true, deviceName: deviceName, deviceId: deviceId)))
        case .requirePairing:
            try await conn.send(.helloAck(HelloAck(accepted: false, deviceName: deviceName, errorCode: .pairingRequired,
                                                   errorMessage: String(localized: "Este equipo no está emparejado"), deviceId: deviceId,
                                                   pairingRequired: true)))
        case .reject(let code, let message):
            try await conn.send(.helloAck(HelloAck(accepted: false, deviceName: deviceName, errorCode: code,
                                                   errorMessage: message, deviceId: deviceId)))
            throw Rejected(code: code, message: message)
        }
        return (hello, decision)
    }
}
