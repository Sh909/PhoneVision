import Foundation
import CoreMedia
import VideoToolbox

/// Conversions between the wire format (Annex-B access units, parameter sets in front of
/// every keyframe) and Core Media's length-prefixed (AVCC/HVCC) sample buffers.
enum AnnexB {
    static let startCode = Data([0, 0, 0, 1])

    // MARK: Encoder side (sample buffer → wire)

    /// Parameter sets of a format description: SPS, PPS (H.264) or VPS, SPS, PPS (H.265).
    static func parameterSets(_ fd: CMFormatDescription, codec: VideoCodec) -> [Data] {
        var count = 0
        var status: OSStatus
        switch codec {
        case .h264:
            status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                        parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                        nalUnitHeaderLengthOut: nil)
        case .h265:
            status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                        parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                        nalUnitHeaderLengthOut: nil)
        }
        guard status == noErr else { return [] }
        var sets: [Data] = []
        for i in 0..<count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            switch codec {
            case .h264:
                status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                            parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                            nalUnitHeaderLengthOut: nil)
            case .h265:
                status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                            parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                            nalUnitHeaderLengthOut: nil)
            }
            if status == noErr, let ptr { sets.append(Data(bytes: ptr, count: size)) }
        }
        return sets
    }

    static func nalLengthSize(_ fd: CMFormatDescription, codec: VideoCodec) -> Int {
        var len: Int32 = 4
        switch codec {
        case .h264:
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &len)
        case .h265:
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &len)
        }
        return Int(len)
    }

    static func isKeyframe(_ sb: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return !(first[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
    }

    /// Annex-B access unit of an encoded sample buffer; keyframes get their parameter sets in front.
    static func accessUnit(_ sb: CMSampleBuffer, codec: VideoCodec, keyframe: Bool) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sb), let fd = CMSampleBufferGetFormatDescription(sb) else { return nil }
        var total = 0, contiguous = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &contiguous, totalLengthOut: &total,
                                          dataPointerOut: &ptr) == noErr, let ptr else { return nil }
        var out = Data(capacity: total + 256)
        if keyframe {
            for ps in parameterSets(fd, codec: codec) {
                out.append(startCode)
                out.append(ps)
            }
        }
        let lengthSize = nalLengthSize(fd, codec: codec)
        if contiguous >= total {
            appendNALs(UnsafeRawBufferPointer(start: ptr, count: total), lengthSize: lengthSize, to: &out)
        } else {
            // A block buffer made of several pieces: the pointer covers only the first one.
            var whole = [UInt8](repeating: 0, count: total)
            let status = whole.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: $0.baseAddress!)
            }
            guard status == noErr else { return nil }
            whole.withUnsafeBytes { appendNALs($0, lengthSize: lengthSize, to: &out) }
        }
        return out
    }

    /// Length-prefixed NAL units → start-code-prefixed.
    private static func appendNALs(_ bytes: UnsafeRawBufferPointer, lengthSize: Int, to out: inout Data) {
        let total = bytes.count
        var offset = 0
        while offset + lengthSize <= total {
            var nalLen = 0
            for i in 0..<lengthSize { nalLen = nalLen << 8 | Int(bytes[offset + i]) }
            offset += lengthSize
            guard nalLen > 0, offset + nalLen <= total else { break }
            out.append(startCode)
            out.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + nalLen)]))
            offset += nalLen
        }
    }

    // MARK: Decoder side (wire → sample buffer)

    struct Parsed {
        var parameterSets: [Data] = []   // VPS/SPS/PPS in stream order
        var slices = Data()              // 4-byte length-prefixed NALs (no parameter sets, no AUD)
        var containsIdr = false
    }

    static func parse(_ data: Data, codec: VideoCodec) -> Parsed {
        var p = Parsed()
        for r in NalUnits.split(data) {
            let first = data[data.startIndex + r.lowerBound]
            let nal = data.subdata(in: (data.startIndex + r.lowerBound)..<(data.startIndex + r.upperBound))
            let isParam: Bool
            let isAud: Bool
            switch codec {
            case .h264:
                let t = NalUnits.h264Type(first)
                isParam = t == NalUnits.h264Sps || t == NalUnits.h264Pps
                isAud = t == NalUnits.h264Aud
                if t == NalUnits.h264Idr { p.containsIdr = true }
            case .h265:
                let t = NalUnits.h265Type(first)
                isParam = t == NalUnits.h265Vps || t == NalUnits.h265Sps || t == NalUnits.h265Pps
                isAud = t == NalUnits.h265Aud
                if (16...21).contains(t) { p.containsIdr = true }   // BLA/IDR/CRA
            }
            if isParam {
                p.parameterSets.append(nal)
            } else if !isAud {
                p.slices.appendBE(UInt32(nal.count))
                p.slices.append(nal)
            }
        }
        return p
    }

    /// Format description from in-band parameter sets.
    static func formatDescription(_ sets: [Data], codec: VideoCodec) -> CMVideoFormatDescription? {
        let ordered: [Data]
        switch codec {
        case .h264:
            let sps = sets.filter { NalUnits.h264Type($0[$0.startIndex]) == NalUnits.h264Sps }
            let pps = sets.filter { NalUnits.h264Type($0[$0.startIndex]) == NalUnits.h264Pps }
            guard let s = sps.last, let q = pps.last else { return nil }
            ordered = [s, q]
        case .h265:
            let t = { (d: Data) in NalUnits.h265Type(d[d.startIndex]) }
            guard let v = sets.last(where: { t($0) == NalUnits.h265Vps }),
                  let s = sets.last(where: { t($0) == NalUnits.h265Sps }),
                  let q = sets.last(where: { t($0) == NalUnits.h265Pps }) else { return nil }
            ordered = [v, s, q]
        }
        var fd: CMFormatDescription?
        let buffers = ordered.map { [UInt8]($0) }
        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        var allocations: [UnsafeMutablePointer<UInt8>] = []
        for b in buffers {
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: b.count)
            p.initialize(from: b, count: b.count)
            allocations.append(p)
            pointers.append(UnsafePointer(p))
            sizes.append(b.count)
        }
        defer { allocations.forEach { $0.deallocate() } }
        let status: OSStatus
        switch codec {
        case .h264:
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: pointers.count,
                                                                         parameterSetPointers: pointers, parameterSetSizes: sizes,
                                                                         nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
        case .h265:
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: pointers.count,
                                                                         parameterSetPointers: pointers, parameterSetSizes: sizes,
                                                                         nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fd)
        }
        return status == noErr ? fd : nil
    }

    /// Compressed sample buffer (length-prefixed slices) for decoding or passthrough muxing.
    static func sampleBuffer(_ slices: Data, format: CMFormatDescription, pts: CMTime, keyframe: Bool) -> CMSampleBuffer? {
        guard !slices.isEmpty else { return nil }
        var block: CMBlockBuffer?
        let count = slices.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: count, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = slices.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
        }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var size = count
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb) == noErr,
              let sb else { return nil }
        if !keyframe, let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}

/// AAC-LC AudioSpecificConfig (ISO 14496-3) for a sample rate and channel count.
enum AudioSpecificConfig {
    static let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    static func make(sampleRate: Int, channels: Int) -> Data {
        let idx = rates.firstIndex(of: sampleRate) ?? 3
        let v = UInt16(2) << 11 | UInt16(idx) << 7 | UInt16(channels & 0xF) << 3
        return Data([UInt8(v >> 8), UInt8(v & 0xFF)])
    }

    /// (sampleRate, channels) from a config, when parsable.
    static func parse(_ d: Data) -> (Int, Int)? {
        guard d.count >= 2 else { return nil }
        let v = UInt16(d[d.startIndex]) << 8 | UInt16(d[d.startIndex + 1])
        let idx = Int((v >> 7) & 0xF)
        let ch = Int((v >> 3) & 0xF)
        guard idx < rates.count else { return nil }
        return (rates[idx], ch)
    }
}
