#if os(macOS)
import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Hardware H.264/H.265 decoder (VideoToolbox). Picks up in-band parameter sets at every
/// keyframe and rebuilds the session when they change (resolution, codec or camera switch).
final class VideoDecoder: @unchecked Sendable {
    let codec: VideoCodec
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    private var waitingForKeyframe = true
    /// (pixel buffer, phone capture time µs)
    var onFrame: ((CVPixelBuffer, Int64) -> Void)?
    private(set) var hardware = true

    init(codec: VideoCodec) { self.codec = codec }

    deinit { invalidate() }

    func invalidate() {
        if let s = session {
            VTDecompressionSessionWaitForAsynchronousFrames(s)
            VTDecompressionSessionInvalidate(s)
        }
        session = nil
    }

    var description: String {
        "VideoToolbox \(codec == .h264 ? "H.264" : "H.265")\(hardware ? " (hardware)" : " (software)")"
    }

    /// Decodes one access unit. Returns false when the frame was skipped (waiting for a keyframe).
    @discardableResult
    func decode(_ packet: VideoPacket) throws -> Bool {
        let parsed = AnnexB.parse(packet.data, codec: codec)
        if !parsed.parameterSets.isEmpty && parsed.parameterSets != parameterSets {
            guard let fd = AnnexB.formatDescription(parsed.parameterSets, codec: codec) else {
                throw TransportError(String(localized: "Parámetros de video inválidos"))
            }
            parameterSets = parsed.parameterSets
            try makeSession(fd)
        }
        guard let session, let format else { return false }
        let key = packet.isKeyframe || parsed.containsIdr
        if waitingForKeyframe && !key { return false }
        waitingForKeyframe = false
        let pts = CMTime(value: packet.captureTimeUs, timescale: 1_000_000)
        guard let sb = AnnexB.sampleBuffer(parsed.slices, format: format, pts: pts, keyframe: key) else { return false }
        let capture = packet.captureTimeUs
        var flagsOut = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sb, flags: [], infoFlagsOut: &flagsOut) { [weak self] status, _, image, _, _ in
            guard status == noErr, let image else { return }
            self?.onFrame?(image, capture)
        }
        if status != noErr {
            waitingForKeyframe = true
            if status == kVTInvalidSessionErr { invalidate(); parameterSets = [] }
            throw TransportError(String(localized: "Error de decodificación (\(status))"))
        }
        return true
    }

    private func makeSession(_ fd: CMVideoFormatDescription) throws {
        if let s = session, VTDecompressionSessionCanAcceptFormatDescription(s, formatDescription: fd) {
            format = fd
            return
        }
        invalidate()
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var spec: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true]
        var s: VTDecompressionSession?
        var status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: fd,
                                                  decoderSpecification: spec as CFDictionary,
                                                  imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                                  decompressionSessionOut: &s)
        hardware = true
        if status != noErr {
            spec = [:]
            hardware = false
            status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: fd, decoderSpecification: nil,
                                                  imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                                  decompressionSessionOut: &s)
        }
        guard status == noErr, let s else { throw TransportError("No se pudo crear el decodificador (\(status))") }
        VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = s
        format = fd
        waitingForKeyframe = true
    }
}

/// Wraps a decoded frame for AVSampleBufferDisplayLayer (shown immediately, no clock).
enum DisplayBuffers {
    static func sampleBuffer(_ pb: CVPixelBuffer) -> CMSampleBuffer? {
        var fd: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                           formatDescriptionOut: &fd) == noErr, let fd else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: fd,
                                                       sampleTiming: &timing, sampleBufferOut: &sb) == noErr, let sb else { return nil }
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}
#endif
