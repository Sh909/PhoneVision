import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Hardware H.264/H.265 encoder (VideoToolbox) configured for low latency: real time, no
/// frame reordering (no B-frames), short GOP, live bitrate changes. Produces wire packets
/// with parameter sets in front of every keyframe.
final class VideoEncoder: @unchecked Sendable {
    let codec: VideoCodec
    let width: Int
    let height: Int
    let fps: Int
    private var session: VTCompressionSession?
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private let lock = NSLock()
    private var forceKeyframe = true
    private var sequence: UInt32 = 0
    private let output: (VideoPacket) -> Void
    private let rate = RateMeter()
    private var overloadSinceUs: Int64?
    /// Called (once per overload episode) when capture→encoded latency stays above 400 ms for 1.5 s.
    var onOverload: ((Double) -> Void)?

    init(codec: VideoCodec, width: Int, height: Int, fps: Int, bitrate: Int, keyframeIntervalSec: Int,
         output: @escaping (VideoPacket) -> Void) throws {
        self.codec = codec
        self.width = width
        self.height = height
        self.fps = fps
        self.output = output
        var spec: [CFString: Any] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        // Low-latency rate control stays OFF: on the iPhone 15 (iOS 27) encoding with it while the
        // camera runs leaves the whole camera system delivering black frames (every app) until the
        // phone reboots. Without it latency is the same (~45 ms on the phone). Opt in for tests only.
        if ProcessInfo.processInfo.environment["PV_LOWLATENCY"] == "1" {
            spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true
        }
        var s: VTCompressionSession?
        var status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
            codecType: codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        if status != noErr {
            // Low-latency rate control is not available for every codec/device: retry without it.
            spec.removeValue(forKey: kVTVideoEncoderSpecification_EnableLowLatencyRateControl)
            status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
                codecType: codec == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC,
                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        }
        guard status == noErr, let s else {
            throw TransportError("El codificador \(codec == .h264 ? "H.264" : "H.265") no está disponible (\(status))")
        }
        session = s
        func set(_ key: CFString, _ value: Any) { VTSessionSetProperty(s, key: key, value: value as CFTypeRef) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue!)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse!)
        set(kVTCompressionPropertyKey_ProfileLevel, codec == .h264 ? kVTProfileLevel_H264_High_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, max(1, fps * max(1, keyframeIntervalSec)))
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, max(1, keyframeIntervalSec))
        set(kVTCompressionPropertyKey_MaxFrameDelayCount, 0)
        setBitrate(bitrate)
        VTCompressionSessionPrepareToEncodeFrames(s)
    }

    deinit {
        invalidate()
        // Here, not in `invalidate`: the frame being encoded right now may still be scaling.
        if let t = transfer { VTPixelTransferSessionInvalidate(t) }
    }

    func invalidate() {
        lock.lock()
        let s = session
        session = nil
        lock.unlock()
        if let s {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
    }

    func setBitrate(_ bps: Int) {
        guard let s = lock.withLock({ session }) else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber)
        // Hard cap at 1.5× over one second keeps bursts (and latency) bounded.
        let bytesPerSecond = Double(bps) * 1.5 / 8
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: [bytesPerSecond, 1.0] as CFArray)
    }

    func requestKeyframe() {
        lock.lock(); forceKeyframe = true; lock.unlock()
    }

    var stats: (fps: Double, bitrate: Int64) {
        let now = monotonicTimeUs()
        lock.lock(); defer { lock.unlock() }
        return (rate.eventsPerSecond(now), rate.bitsPerSecond(now))
    }

    /// Encodes one captured frame. `captureTime` is on the host clock.
    func encode(_ pixelBuffer: CVPixelBuffer, captureTime: CMTime) {
        lock.lock()
        guard let s = session else { lock.unlock(); return }
        let key = forceKeyframe
        forceKeyframe = false
        lock.unlock()
        guard let source = scaled(pixelBuffer) else { return }
        let props: CFDictionary? = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary : nil
        let captureUs = captureTime.safeMicroseconds
        let status = VTCompressionSessionEncodeFrame(s, imageBuffer: source, presentationTimeStamp: captureTime, duration: .invalid,
                                                     frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sb in
            guard let self, status == noErr, let sb else { return }
            self.emit(sb, captureUs: captureUs)
        }
        if status != noErr { Log.error("Encode failed: \(status)") }
    }

    /// Scales the camera frame to the encoder size when they differ (e.g. 4K capture while
    /// recording on the phone, 1080p preview).
    private func scaled(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        if CVPixelBufferGetWidth(pb) == width && CVPixelBufferGetHeight(pb) == height { return pb }
        if transfer == nil {
            var t: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &t)
            transfer = t
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: CVPixelBufferGetPixelFormatType(pb),
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        }
        guard let transfer, let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let out, VTPixelTransferSessionTransferImage(transfer, from: pb, to: out) == noErr else { return nil }
        return out
    }

    private func emit(_ sb: CMSampleBuffer, captureUs: Int64) {
        let keyframe = AnnexB.isKeyframe(sb)
        guard let data = AnnexB.accessUnit(sb, codec: codec, keyframe: keyframe) else { return }
        let now = monotonicTimeUs()
        lock.lock()
        sequence &+= 1
        let seq = sequence
        rate.record(now, bytes: data.count)
        let measured = rate.eventsPerSecond(now)
        lock.unlock()
        checkOverload(latencyUs: now - captureUs, now: now, measuredFps: measured)
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        output(VideoPacket(flags: keyframe ? VideoPacket.flagKeyframe : 0, sequence: seq,
                           ptsUs: pts.safeMicroseconds, captureTimeUs: captureUs,
                           sendTimeUs: now, data: data))
    }

    private func checkOverload(latencyUs: Int64, now: Int64, measuredFps: Double) {
        if latencyUs > 400_000 {
            let since = overloadSinceUs ?? now
            overloadSinceUs = since
            if now - since > 1_500_000 {
                overloadSinceUs = .max / 2 // report once
                onOverload?(measuredFps)
            }
        } else if overloadSinceUs != .max / 2 {
            overloadSinceUs = nil
        }
    }
}
