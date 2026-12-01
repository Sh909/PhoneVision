// A minimal RTMP ingest server for testing PhoneVision's live streaming without YouTube:
// handshake, connect / createStream / publish (checks the stream key), then it collects the
// H.264 and AAC it receives and, when the stream ends, writes them to an MP4 (no re-encoding)
// that Tests/Media can analyse.
//
//   Tests/Live/run.sh [port] [key] [out.mp4] [seconds]

import Foundation
import Network
import AVFoundation
import CoreMedia
import VideoToolbox
import CoreImage
import ImageIO

let args = CommandLine.arguments
let port = UInt16(args.count > 1 ? args[1] : "19350") ?? 19350
let expectedKey = args.count > 2 ? args[2] : "prueba"
let outURL = URL(fileURLWithPath: args.count > 3 ? args[3] : "/tmp/pv-live.mp4")
let maxSeconds = Double(args.count > 4 ? args[4] : "120") ?? 120

func say(_ s: String) { print(s); fflush(stdout) }

struct Sample { let ms: UInt32; let key: Bool; let data: Data }

final class Session: @unchecked Sendable {
    let c: NWConnection
    let queue = DispatchQueue(label: "srv")
    var hs = Data()
    var handshaken = false
    var reader = RTMPChunkReader()
    var writer = RTMPChunkWriter()
    var avcC: Data?
    var asc: Data?
    var video: [Sample] = []
    var audio: [Sample] = []
    var metadata: AMF0?
    var published = false
    var bytes = 0
    var acks = 0
    var finished = false

    init(_ c: NWConnection) { self.c = c }

    func start() {
        c.start(queue: queue)
        read()
    }

    func read() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, complete, error in
            if let data { bytes += data.count; handle(data) }
            if complete || error != nil { finish("connection closed\(error.map { ": \($0)" } ?? "")"); return }
            read()
        }
    }

    func send(_ d: Data) { c.send(content: d, completion: .contentProcessed { _ in }) }
    func send(_ m: RTMPMessage, csid: UInt8) { send(writer.chunks(m, csid: csid)) }

    func handle(_ data: Data) {
        if !handshaken {
            hs.append(data)
            if hs.count >= 1537 && hs.count < 1537 + 1536 && hs.first == 3 && !sentS {
                sentS = true
                var s = Data([3])
                s.appendBE(UInt32(0)); s.appendBE(UInt32(0))
                s.append(Data((0..<1528).map { _ in UInt8.random(in: 0...255) }))
                s.append(hs.subdata(in: 1..<1537))   // S2 = C1
                send(s)
            }
            guard hs.count >= 1537 + 1536 else { return }
            handshaken = true
            say("handshake ok")
            let rest = hs.dropFirst(1537 + 1536)
            if !rest.isEmpty { process(Data(rest)) }
            return
        }
        process(data)
    }
    var sentS = false

    func process(_ data: Data) {
        for m in reader.feed(data) { message(m) }
    }

    func command(_ values: [AMF0], stream: UInt32) {
        let body = AMF0.encode(values)
        send(RTMPMessage(type: RTMPMessage.commandAMF0, streamID: stream, timestamp: 0, payload: body), csid: 3)
    }

    func message(_ m: RTMPMessage) {
        switch m.type {
        case RTMPMessage.acknowledgement: acks += 1
        case RTMPMessage.commandAMF0:
            let v = AMF0.decode(m.payload)
            guard let name = v.first?.string, let t = v.dropFirst().first?.number else { return }
            switch name {
            case "connect":
                let o = v.dropFirst(2).first
                say("connect app=\(o?["app"]?.string ?? "?") tcUrl=\(o?["tcUrl"]?.string ?? "?")")
                send(RTMPMessage(type: RTMPMessage.windowAckSize, streamID: 0, timestamp: 0, payload: .be32(1_000_000)), csid: 2)
                var bw = Data.be32(1_000_000); bw.append(2)
                send(RTMPMessage(type: RTMPMessage.setPeerBandwidth, streamID: 0, timestamp: 0, payload: bw), csid: 2)
                send(RTMPMessage(type: RTMPMessage.setChunkSize, streamID: 0, timestamp: 0, payload: .be32(4096)), csid: 2)
                writer.chunkSize = 4096
                command([.string("_result"), .number(t), .object([("fmsVer", .string("FMS/3,0,1,123")), ("capabilities", .number(31))]),
                         .object([("level", .string("status")), ("code", .string("NetConnection.Connect.Success")), ("description", .string("ok"))])], stream: 0)
            case "createStream":
                command([.string("_result"), .number(t), .null, .number(1)], stream: 0)
            case "publish":
                let key = v.dropFirst(3).first?.string ?? ""
                if key == expectedKey {
                    published = true
                    say("publish key ok (\(v.dropFirst(4).first?.string ?? "?"))")
                    command([.string("onStatus"), .number(0), .null, .object([("level", .string("status")), ("code", .string("NetStream.Publish.Start")), ("description", .string("publishing"))])], stream: 1)
                } else {
                    say("publish REJECTED key=\(key)")
                    command([.string("onStatus"), .number(0), .null, .object([("level", .string("error")), ("code", .string("NetStream.Publish.BadName")), ("description", .string("bad key"))])], stream: 1)
                }
            case "deleteStream":
                finish("deleteStream")
            default:
                break
            }
        case RTMPMessage.dataAMF0:
            let v = AMF0.decode(m.payload)
            metadata = v.dropFirst(2).first
            if let md = metadata {
                say("metadata \(Int(md["width"]?.number ?? 0))x\(Int(md["height"]?.number ?? 0)) @\(Int(md["framerate"]?.number ?? 0)) \(Int(md["videodatarate"]?.number ?? 0)) kbps, audio \(md["audiocodecid"] != nil ? "\(Int(md["audiosamplerate"]?.number ?? 0)) Hz x\(Int(md["audiochannels"]?.number ?? 0))" : "none")")
            }
        case RTMPMessage.video:
            let p = m.payload
            guard p.count > 5 else { return }
            let first = p[p.startIndex]
            if p[p.startIndex + 1] == 0 { avcC = p.dropFirst(5); say("video config (avcC \(avcC!.count) bytes)"); return }
            video.append(Sample(ms: m.timestamp, key: first >> 4 == 1, data: Data(p.dropFirst(5))))
        case RTMPMessage.audio:
            let p = m.payload
            guard p.count > 2 else { return }
            if p[p.startIndex + 1] == 0 { asc = Data(p.dropFirst(2)); say("audio config (ASC \(asc!.map { String(format: "%02x", $0) }.joined()))"); return }
            audio.append(Sample(ms: m.timestamp, key: true, data: Data(p.dropFirst(2))))
        default:
            break
        }
    }

    func finish(_ why: String) {
        guard !finished else { return }
        finished = true
        c.cancel()
        let keys = video.filter(\.key).count
        let vDur = Double((video.last?.ms ?? 0) - (video.first?.ms ?? 0)) / 1000
        say("end: \(why)")
        say(String(format: "received %.1f MB, video %d frames (%d keyframes, %.1f s, %.1f fps), audio %d frames, acks sent by client %d",
                   Double(bytes) / 1e6, video.count, keys, vDur, vDur > 0 ? Double(video.count - 1) / vDur : 0, audio.count, acks))
        if video.count > 1 {
            let gaps = zip(video.dropFirst(), video).map { Int($0.ms) - Int($1.ms) }
            say("video gap max \(gaps.max() ?? 0) ms, keyframe interval ~\(keyInterval()) s")
        }
        writeMP4()
        exit(published && video.count > 0 ? 0 : 1)
    }

    func keyInterval() -> String {
        let ks = video.filter(\.key).map(\.ms)
        guard ks.count > 1 else { return "?" }
        let d = zip(ks.dropFirst(), ks).map { Double($0 - $1) / 1000 }
        return String(format: "%.1f", d.reduce(0, +) / Double(d.count))
    }

    /// Decodes everything received: the last video frame → PNG (next to `outURL`), and the
    /// audio level per second. Proves the stream is playable without any muxer in between.
    func writeMP4() {
        guard let avcC, avcC.count > 8 else { say("no video config"); return }
        let spsLen = Int(avcC[avcC.startIndex + 6]) << 8 | Int(avcC[avcC.startIndex + 7])
        let sps = avcC.subdata(in: (avcC.startIndex + 8)..<(avcC.startIndex + 8 + spsLen))
        let ppsAt = avcC.startIndex + 8 + spsLen + 1
        let ppsLen = Int(avcC[ppsAt]) << 8 | Int(avcC[ppsAt + 1])
        let pps = avcC.subdata(in: (ppsAt + 2)..<(ppsAt + 2 + ppsLen))
        var vfd: CMFormatDescription?
        sps.withUnsafeBytes { s in pps.withUnsafeBytes { p in
            let ptrs = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
            _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: ptrs,
                                                                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &vfd)
        } }
        guard let vfd else { say("bad avcC"); return }
        let dims = CMVideoFormatDescriptionGetDimensions(vfd)
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: vfd, decoderSpecification: nil,
                                     imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary,
                                     outputCallback: nil, decompressionSessionOut: &session)
        guard let session else { say("no decoder"); return }
        var decoded = 0, failed = 0
        var last: CVPixelBuffer?
        for (i, s) in video.enumerated() {
            guard let sb = sample(s.data, fd: vfd, ms: s.ms, durMs: 33, key: s.key) else { failed += 1; continue }
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
                if status == noErr, let image { decoded += 1; if i == self.video.count - 1 { last = image } } else { failed += 1 }
            }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        say("video decoded \(decoded)/\(video.count) frames \(dims.width)x\(dims.height), \(failed) errors")
        if let last {
            let png = outURL.deletingPathExtension().appendingPathExtension("png")
            let ctx = CIContext()
            if let cg = ctx.createCGImage(CIImage(cvPixelBuffer: last), from: CGRect(x: 0, y: 0, width: Int(dims.width), height: Int(dims.height))),
               let dest = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cg, nil)
                CGImageDestinationFinalize(dest)
                say("last frame: \(png.path)")
            }
        }
        // Audio: decode and measure the level per second.
        guard let asc, let (rate, ch) = parseASC(asc) else { say("no audio"); return }
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
                                               mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 0, mReserved: 0)
        guard let aac = AVAudioFormat(streamDescription: &asbd), let pcm = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(ch)),
              let conv = AVAudioConverter(from: aac, to: pcm) else { say("no audio decoder"); return }
        var perSecond: [Double] = [], acc = 0.0, n = 0, decodedAudio = 0
        for a in audio {
            let cb = AVAudioCompressedBuffer(format: aac, packetCapacity: 1, maximumPacketSize: a.data.count)
            a.data.withUnsafeBytes { cb.data.copyMemory(from: $0.baseAddress!, byteCount: a.data.count) }
            cb.byteLength = UInt32(a.data.count); cb.packetCount = 1
            cb.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(a.data.count))
            guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 2048) else { continue }
            var fed = false
            conv.convert(to: out, error: nil) { _, st in if fed { st.pointee = .noDataNow; return nil }; fed = true; st.pointee = .haveData; return cb }
            guard out.frameLength > 0, let p = out.floatChannelData?[0] else { continue }
            decodedAudio += 1
            for k in 0..<Int(out.frameLength) {
                acc += Double(p[k] * p[k]); n += 1
                if n == rate { perSecond.append(acc / Double(n)); acc = 0; n = 0 }
            }
        }
        say("audio decoded \(decodedAudio)/\(audio.count) frames; dB per second: " + perSecond.map { $0 > 0 ? String(Int(10 * log10($0))) : "-120" }.joined(separator: " "))
    }

    func sample(_ data: Data, fd: CMFormatDescription, ms: UInt32, durMs: Int, key: Bool) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: data.count, flags: 0, blockBufferOut: &block)
        guard let block else { return nil }
        data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
        var timing = CMSampleTimingInfo(duration: CMTime(value: CMTimeValue(durMs), timescale: 1000),
                                        presentationTimeStamp: CMTime(value: CMTimeValue(ms), timescale: 1000), decodeTimeStamp: .invalid)
        var size = data.count
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: fd, sampleCount: 1, sampleTimingEntryCount: 1,
                                  sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb)
        if let sb, !key, let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary] {
            att.first?[kCMSampleAttachmentKey_NotSync] = true
        }
        return sb
    }

    func audioSample(_ data: Data, fd: CMAudioFormatDescription, ms: UInt32) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: data.count, flags: 0, blockBufferOut: &block)
        guard let block else { return nil }
        data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
        var desc = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(data.count))
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: fd, sampleCount: 1,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(ms), timescale: 1000),
                                                             packetDescriptions: &desc, sampleBufferOut: &sb)
        return sb
    }

    func parseASC(_ d: Data) -> (Int, Int)? {
        guard d.count >= 2 else { return nil }
        let v = UInt16(d[d.startIndex]) << 8 | UInt16(d[d.startIndex + 1])
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let idx = Int((v >> 7) & 0xF)
        return idx < rates.count ? (rates[idx], Int((v >> 3) & 0xF)) : nil
    }
}

var session: Session?
let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
listener.newConnectionHandler = { c in
    guard session == nil else { c.cancel(); return }
    say("client connected")
    let s = Session(c)
    session = s
    s.start()
}
listener.stateUpdateHandler = { if case .ready = $0 { say("listening on rtmp://127.0.0.1:\(port)/live (key \(expectedKey))") } }
listener.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now() + maxSeconds) {
    if let s = session { s.queue.async { s.finish("time limit") } } else { say("no client"); exit(1) }
}
dispatchMain()
