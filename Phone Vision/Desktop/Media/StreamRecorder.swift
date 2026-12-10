#if os(macOS)
import Foundation
import AVFoundation
import CoreMedia

enum RecordContainer: String, CaseIterable, Identifiable {
    case mp4 = "MP4", mov = "MOV"
    var id: String { rawValue }
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
    var ext: String { self == .mp4 ? "mp4" : "mov" }
}

struct AudioTrackSpec {
    let config: Data
    let sampleRate: Int
    let channels: Int
}

/// Records the received stream on this Mac without re-encoding (AVAssetWriter passthrough).
/// Starts at the first keyframe; after a gap in `sequence` (frames dropped under congestion)
/// it waits for the next keyframe so no frame is written without its reference. Both tracks
/// use the phone capture clock with the first written video frame as origin.
final class StreamRecorder: @unchecked Sendable {
    let url: URL
    private let codec: VideoCodec
    private let container: RecordContainer
    private let rotation: Int
    private let audioSpec: AudioTrackSpec?
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var videoReceiver: AVAssetWriterInput.SampleBufferReceiver?
    private var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
    private var audioFormat: CMAudioFormatDescription?
    private var format: CMVideoFormatDescription?
    private var originUs: Int64?
    private var lastSequence: UInt32?
    private var waitingForKeyframe = true
    private var lastVideoUs: Int64 = 0
    private(set) var framesWritten = 0
    private(set) var failure: String?

    var durationUs: Int64 { lock.lock(); defer { lock.unlock() }; return originUs.map { lastVideoUs - $0 } ?? 0 }
    var bytesWritten: Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    /// Re-encode mode (background effect on): records the processed, upright frames instead of
    /// remuxing the phone's stream. H.264 with the Mac's hardware encoder.
    let reencode: Bool
    private let reencodeBitrate: Int
    private var pixelReceiver: AVAssetWriterInput.PixelBufferReceiver?

    init(url: URL, codec: VideoCodec, container: RecordContainer, rotation: Int, audio: AudioTrackSpec?,
         reencode: Bool = false, bitrate: Int = 10_000_000) {
        self.url = url
        self.codec = codec
        self.container = container
        self.rotation = rotation
        audioSpec = audio
        self.reencode = reencode
        reencodeBitrate = bitrate
    }

    /// Re-encode mode: one processed frame (any size, already upright).
    func writeFrame(_ pb: CVPixelBuffer, captureUs: Int64) {
        guard reencode else { return }
        lock.lock(); defer { lock.unlock() }
        guard failure == nil else { return }
        if writer == nil {
            do { try openEncoded(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb)) }
            catch { failure = error.localizedDescription; return }
        }
        guard let writer, let pixelReceiver, writer.status == .writing else {
            failure = writer?.error?.localizedDescription ?? failure
            return
        }
        // A scene that turns the picture (landscape ↔ portrait) cannot go on in the same file.
        if CVPixelBufferGetWidth(pb) != encodedSize.width || CVPixelBufferGetHeight(pb) != encodedSize.height {
            failure = String(localized: "la imagen cambió de tamaño (horizontal/vertical); la grabación se cerró")
            return
        }
        if originUs == nil {
            originUs = captureUs
            writer.startSession(atSourceTime: .zero)
        }
        guard captureUs > lastVideoUs || framesWritten == 0 else { return }
        let t = CMTime(value: captureUs - originUs!, timescale: 1_000_000)
        do {
            if try pixelReceiver.appendImmediately(CVReadOnlyPixelBuffer(unsafeBuffer: pb), with: t) {
                framesWritten += 1
                lastVideoUs = captureUs
            }
        } catch {
            failure = writer.error?.localizedDescription ?? error.localizedDescription
        }
    }

    private var encodedSize = (width: 0, height: 0)

    private func openEncoded(width: Int, height: Int) throws {
        encodedSize = (width, height)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let w = try AVAssetWriter(outputURL: url, fileType: container.fileType)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: reencodeBitrate,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalDurationKey: 1,
            ] as [String: Any],
        ])
        if rotation != 0 { v.transform = CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180) }
        // Frames come in real time; set by key (the property is deprecated, the receiver alone
        // does not switch the writer to real time).
        v.setValue(true, forKey: "expectsMediaDataInRealTime")
        guard w.canAdd(v) else { throw TransportError(String(localized: "El contenedor no admite este video")) }
        let pr = w.inputPixelBufferReceiver(for: v, pixelBufferAttributes: nil)
        if let spec = audioSpec, let afd = Self.aacFormat(spec) {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: afd)
            a.setValue(true, forKey: "expectsMediaDataInRealTime")
            if w.canAdd(a) {
                audioReceiver = w.inputReceiver(for: a)
                audioFormat = afd
            }
        }
        do { try w.start() } catch { throw TransportError(w.error?.localizedDescription ?? String(localized: "No se pudo crear el archivo")) }
        writer = w
        pixelReceiver = pr
    }

    func write(_ packet: VideoPacket) {
        guard !reencode else { return }
        lock.lock(); defer { lock.unlock() }
        guard failure == nil else { return }
        if let last = lastSequence, packet.sequence != last &+ 1 { waitingForKeyframe = true }
        lastSequence = packet.sequence
        let parsed = AnnexB.parse(packet.data, codec: codec)
        let key = packet.isKeyframe || parsed.containsIdr
        if waitingForKeyframe && !key { return }
        if writer == nil {
            guard key, let fd = AnnexB.formatDescription(parsed.parameterSets, codec: codec) else { return }
            do { try open(fd) } catch { failure = error.localizedDescription; return }
        }
        waitingForKeyframe = false
        guard let writer, let videoReceiver, let format, writer.status == .writing else {
            failure = writer?.error?.localizedDescription ?? failure
            return
        }
        if originUs == nil {
            originUs = packet.captureTimeUs
            writer.startSession(atSourceTime: .zero)
        }
        let t = packet.captureTimeUs - originUs!
        guard t >= lastVideoUs - originUs! || framesWritten == 0 else { return }
        guard let sb = AnnexB.sampleBuffer(parsed.slices, format: format, pts: CMTime(value: t, timescale: 1_000_000), keyframe: key)
        else { return }
        do {
            // Real time: never wait; if the writer is busy the frame is skipped.
            if try videoReceiver.appendImmediately(CMReadySampleBuffer(unsafeBuffer: sb)) {
                framesWritten += 1
                lastVideoUs = packet.captureTimeUs
            }
        } catch {
            failure = writer.error?.localizedDescription ?? error.localizedDescription
        }
    }

    func writeAudio(_ packet: VideoPacket) {
        lock.lock(); defer { lock.unlock() }
        guard let origin = originUs, let audioReceiver, let audioFormat, packet.captureTimeUs >= origin,
              !packet.data.isEmpty else { return }
        let t = CMTime(value: packet.captureTimeUs - origin, timescale: 1_000_000)
        if let sb = Self.aacSampleBuffer(packet.data, format: audioFormat, pts: t) {
            _ = try? audioReceiver.appendImmediately(CMReadySampleBuffer(unsafeBuffer: sb))
        }
    }

    private func open(_ fd: CMVideoFormatDescription) throws {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let w = try AVAssetWriter(outputURL: url, fileType: container.fileType)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fd)
        v.transform = CGAffineTransform(rotationAngle: CGFloat(rotation) * .pi / 180)
        guard w.canAdd(v) else { throw TransportError(String(localized: "El contenedor no admite este video")) }
        let vr = w.inputReceiver(for: v)
        if let spec = audioSpec, let afd = Self.aacFormat(spec) {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: afd)
            if w.canAdd(a) {
                audioReceiver = w.inputReceiver(for: a)
                audioFormat = afd
            }
        }
        do { try w.start() } catch { throw TransportError(w.error?.localizedDescription ?? String(localized: "No se pudo crear el archivo")) }
        writer = w
        videoReceiver = vr
        format = fd
    }

    /// Finishes the file. Returns true if at least one frame was written.
    @discardableResult
    func close() -> Bool {
        lock.lock()
        let w = writer
        let frames = framesWritten
        videoReceiver?.finish()
        pixelReceiver?.finish()
        audioReceiver?.finish()
        writer = nil
        lock.unlock()
        guard let w else { return false }
        guard frames > 0 else { w.cancelWriting(); try? FileManager.default.removeItem(at: url); return false }
        let done = DispatchSemaphore(value: 0)
        w.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 10)
        return w.status == .completed
    }

    // MARK: AAC passthrough

    static func aacFormat(_ spec: AudioTrackSpec) -> CMAudioFormatDescription? {
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(spec.sampleRate), mFormatID: kAudioFormatMPEG4AAC,
                                               mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
                                               mChannelsPerFrame: UInt32(spec.channels), mBitsPerChannel: 0, mReserved: 0)
        var fd: CMAudioFormatDescription?
        let cookie = esds(spec.config)
        let status = cookie.withUnsafeBytes { raw in
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                           magicCookieSize: cookie.count, magicCookie: raw.baseAddress,
                                           extensions: nil, formatDescriptionOut: &fd)
        }
        return status == noErr ? fd : nil
    }

    /// MPEG-4 ES_Descriptor wrapping the AudioSpecificConfig (the magic cookie Core Audio uses for AAC).
    static func esds(_ asc: Data) -> Data {
        func descriptor(_ tag: UInt8, _ body: Data) -> Data {
            var d = Data([tag])
            var len = body.count
            var bytes: [UInt8] = [UInt8(len & 0x7F)]
            len >>= 7
            while len > 0 { bytes.insert(UInt8(len & 0x7F) | 0x80, at: 0); len >>= 7 }
            d.append(contentsOf: bytes)
            d.append(body)
            return d
        }
        let decSpecific = descriptor(0x05, asc)
        var decConfigBody = Data([0x40, 0x15, 0x00, 0x00, 0x00])   // AAC, audio stream, buffer size
        decConfigBody.appendBE(UInt32(128_000))                      // max bitrate
        decConfigBody.appendBE(UInt32(128_000))                      // avg bitrate
        decConfigBody.append(decSpecific)
        let decConfig = descriptor(0x04, decConfigBody)
        let sl = descriptor(0x06, Data([0x02]))
        var esBody = Data([0x00, 0x00, 0x00])                        // ES_ID, flags
        esBody.append(decConfig)
        esBody.append(sl)
        return descriptor(0x03, esBody)
    }

    static func aacSampleBuffer(_ data: Data, format: CMAudioFormatDescription, pts: CMTime) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        _ = data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
        var desc = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(data.count))
        var sb: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block,
                                                                   formatDescription: format, sampleCount: 1,
                                                                   presentationTimeStamp: pts, packetDescriptions: &desc,
                                                                   sampleBufferOut: &sb) == noErr else { return nil }
        return sb
    }
}

/// Saves FileChunk transfers: writes `<name>.part` at each chunk offset and renames it when
/// the last chunk arrives. Never overwrites, and sanitises names coming from the phone.
final class FileReceiver: @unchecked Sendable {
    struct Transfer: Identifiable, Equatable {
        let fileId: String
        let name: String
        let kind: String
        var received: Int64
        var total: Int64
        var done: Bool
        var file: URL?
        var id: String { fileId }
        var progress: Double { total > 0 ? Double(received) / Double(total) : 0 }
    }

    private let lock = NSLock()
    private var handles: [String: (FileHandle, URL, String)] = [:]
    var dirFor: (String) -> URL

    init(dirFor: @escaping (String) -> URL) { self.dirFor = dirFor }

    static func sanitize(_ name: String) -> String {
        let base = (name as NSString).lastPathComponent
        let cleaned = base.unicodeScalars.map { CharacterSet(charactersIn: "/\\:*?\"<>|").contains($0) || $0.value < 32 ? "_" : Character($0) }
        let s = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return s.isEmpty ? "archivo" : s
    }

    static func uniqueTarget(_ dir: URL, _ name: String) -> URL {
        var url = dir.appendingPathComponent(name)
        let ext = url.pathExtension, stem = url.deletingPathExtension().lastPathComponent
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        return url
    }

    /// Where a download resumes (size of the partial file).
    func resumeOffset(kind: String, name: String) -> Int64 {
        let part = dirFor(kind).appendingPathComponent(Self.sanitize(name) + ".part")
        return ((try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    func accept(_ c: FileChunk) throws -> Transfer {
        lock.lock(); defer { lock.unlock() }
        let kind = c.kind == "video" ? "video" : "photo"
        let name = Self.sanitize(c.name.isEmpty ? c.fileId : c.name)
        let dir = dirFor(kind)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let part = dir.appendingPathComponent(name + ".part")
        var entry = handles[c.fileId]
        if entry == nil {
            if c.offset == 0 { try? FileManager.default.removeItem(at: part) }
            if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
            entry = (try FileHandle(forWritingTo: part), part, name)
            handles[c.fileId] = entry
        }
        let (handle, partURL, finalName) = entry!
        try handle.seek(toOffset: UInt64(c.offset))
        handle.write(c.data)
        let received = c.offset + Int64(c.data.count)
        var t = Transfer(fileId: c.fileId, name: finalName, kind: kind, received: received, total: c.totalSize, done: false)
        if c.last {
            try handle.close()
            handles[c.fileId] = nil
            let target = Self.uniqueTarget(dir, finalName)
            try FileManager.default.moveItem(at: partURL, to: target)
            t.done = true
            t.file = target
        }
        return t
    }
}
#endif
