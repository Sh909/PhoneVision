import Foundation
import CoreMediaIO
import CoreMedia
import CoreVideo
import VideoToolbox
import CoreGraphics
import CoreText
import IOKit.audio
import os

/// PhoneVision virtual camera (CoreMediaIO Camera Extension, macOS 13+).
///
/// One device, "PhoneVision Camera", with two streams:
/// - **source**: what Zoom, FaceTime, OBS, Meet… see. Fixed formats (1080p, 720p) at 30 fps,
///   NV12. Shows a "Sin señal" (no signal) card when no frame arrived in the last second.
/// - **sink**: the PhoneVision app pushes upright 1920×1080 NV12 frames into it through the
///   CoreMediaIO client API. The source scales the latest one to the format the app chose.

let log = Logger(subsystem: "com.angelfernandez.phonevision.CameraExtension", category: "vcam")

enum VCam {
    static let deviceUID = "4E9E3C56-2D1B-4F2A-9C3E-5056564341ED"     // stable, the app looks for it
    static let sourceUID = "4E9E3C56-2D1B-4F2A-9C3E-50565643534F"
    static let sinkUID = "4E9E3C56-2D1B-4F2A-9C3E-505656435349"
    static let name = "PhoneVision Camera"
    static let fps: Int32 = 30
    static let sizes: [(Int32, Int32)] = [(1920, 1080), (1280, 720)]
}

// MARK: - Provider

final class ProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: DeviceSource!

    init(clientQueue: DispatchQueue?) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        deviceSource = DeviceSource(localizedName: VCam.name)
        do { try provider.addDevice(deviceSource.device) } catch { fatalError("addDevice: \(error)") }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let p = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { p.manufacturer = "PhoneVision" }
        return p
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}

// MARK: - Device

final class DeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var source: SourceStream!
    private var sink: SinkStream!
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var latestAt: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "pv-vcam-timer", qos: .userInteractive)
    private var transfer: VTPixelTransferSession?
    private var pools: [Int32: CVPixelBufferPool] = [:]
    private var noSignal: [Int32: CVPixelBuffer] = [:]
    private var sequence: UInt64 = 0

    init(localizedName: String) {
        super.init()
        device = CMIOExtensionDevice(localizedName: localizedName, deviceID: UUID(uuidString: VCam.deviceUID)!,
                                     legacyDeviceID: VCam.deviceUID, source: self)
        let formats = VCam.sizes.map { w, h -> CMIOExtensionStreamFormat in
            var fd: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                           width: w, height: h, extensions: nil, formatDescriptionOut: &fd)
            let d = CMTime(value: 1, timescale: VCam.fps)
            return CMIOExtensionStreamFormat(formatDescription: fd!, maxFrameDuration: d, minFrameDuration: d, validFrameDurations: nil)
        }
        source = SourceStream(name: "PhoneVision Camera", uid: VCam.sourceUID, formats: formats, device: self)
        sink = SinkStream(name: "PhoneVision Camera Sink", uid: VCam.sinkUID, format: formats[0], device: self)
        do {
            try device.addStream(source.stream)
            try device.addStream(sink.stream)
        } catch { fatalError("addStream: \(error)") }
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transfer)
        if let t = transfer {
            VTSessionSetProperty(t, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox)
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let p = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { p.transportType = kIOAudioDeviceTransportTypeVirtual }
        if properties.contains(.deviceModel) { p.model = "PhoneVision" }
        return p
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    // MARK: Frames from the app (sink)

    func received(_ pb: CVPixelBuffer) {
        lock.lock()
        latest = pb
        latestAt = DispatchTime.now().uptimeNanoseconds
        lock.unlock()
    }

    // MARK: Output to apps (source)

    func startSource() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: timerQueue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(VCam.fps), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
        log.info("Source started")
    }

    func stopSource() {
        timer?.cancel()
        timer = nil
        log.info("Source stopped")
    }

    private func tick() {
        let (w, h) = source.activeSize
        lock.lock()
        let fresh = latest != nil && DispatchTime.now().uptimeNanoseconds - latestAt < 1_000_000_000
        let frame = fresh ? latest : nil
        lock.unlock()
        guard let out = frame.flatMap({ scale($0, w, h) }) ?? noSignalFrame(w, h) else { return }
        var fd: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: out, formatDescriptionOut: &fd)
        guard let fd else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: VCam.fps), presentationTimeStamp: now, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: out, formatDescription: fd,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { return }
        sequence += 1
        source.stream.send(sb, discontinuity: [], hostTimeInNanoseconds: UInt64(CMTimeGetSeconds(now) * 1_000_000_000))
    }

    private func pool(_ w: Int32, _ h: Int32) -> CVPixelBufferPool? {
        let key = w * 10_000 + h
        if let p = pools[key] { return p }
        var p: CVPixelBufferPool?
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &p)
        pools[key] = p
        return p
    }

    private func scale(_ pb: CVPixelBuffer, _ w: Int32, _ h: Int32) -> CVPixelBuffer? {
        if CVPixelBufferGetWidth(pb) == Int(w) && CVPixelBufferGetHeight(pb) == Int(h) { return pb }
        guard let transfer, let pool = pool(w, h) else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let out, VTPixelTransferSessionTransferImage(transfer, from: pb, to: out) == noErr else { return nil }
        return out
    }

    /// Dark card with "Sin señal" (rendered once per size).
    private func noSignalFrame(_ w: Int32, _ h: Int32) -> CVPixelBuffer? {
        let key = w * 10_000 + h
        if let f = noSignal[key] { return f }
        var bgra: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, Int(w), Int(h), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &bgra)
        guard let bgra else { return nil }
        CVPixelBufferLockBaseAddress(bgra, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(bgra), width: Int(w), height: Int(h), bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(bgra), space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: Int(w), height: Int(h)))
            draw("Sin señal", size: CGFloat(h) / 12, y: CGFloat(h) * 0.52, ctx: ctx, width: CGFloat(w), alpha: 0.9)
            draw("Abre PhoneVision en la Mac y conecta el teléfono", size: CGFloat(h) / 30, y: CGFloat(h) * 0.42, ctx: ctx,
                 width: CGFloat(w), alpha: 0.55)
        }
        CVPixelBufferUnlockBaseAddress(bgra, [])
        guard let nv12 = pool(w, h).flatMap({ p -> CVPixelBuffer? in
            var o: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, p, &o)
            return o
        }), let transfer, VTPixelTransferSessionTransferImage(transfer, from: bgra, to: nv12) == noErr else { return nil }
        noSignal[key] = nv12
        return nv12
    }

    private func draw(_ text: String, size: CGFloat, y: CGFloat, ctx: CGContext, width: CGFloat, alpha: CGFloat) {
        let font = CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textPosition = CGPoint(x: (width - bounds.width) / 2, y: y)
        CTLineDraw(line, ctx)
    }
}

// MARK: - Source stream (to apps)

final class SourceStream: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let formats: [CMIOExtensionStreamFormat]
    private weak var device: DeviceSource?
    private var activeIndex = 0

    var activeSize: (Int32, Int32) { VCam.sizes[min(activeIndex, VCam.sizes.count - 1)] }

    init(name: String, uid: String, formats: [CMIOExtensionStreamFormat], device: DeviceSource) {
        self.formats = formats
        self.device = device
        super.init()
        stream = CMIOExtensionStream(localizedName: name, streamID: UUID(uuidString: uid)!, direction: .source,
                                     clockType: .hostTime, source: self)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.streamActiveFormatIndex, .streamFrameDuration] }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let p = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { p.activeFormatIndex = activeIndex }
        if properties.contains(.streamFrameDuration) {
            p.frameDuration = CMTime(value: 1, timescale: VCam.fps)
        }
        return p
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let i = streamProperties.activeFormatIndex, i >= 0, i < formats.count { activeIndex = i }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }
    func startStream() throws { device?.startSource() }
    func stopStream() throws { device?.stopSource() }
}

// MARK: - Sink stream (from the PhoneVision app)

final class SinkStream: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let formats: [CMIOExtensionStreamFormat]
    private weak var device: DeviceSource?
    private var client: CMIOExtensionClient?
    private var running = false

    init(name: String, uid: String, format: CMIOExtensionStreamFormat, device: DeviceSource) {
        formats = [format]
        self.device = device
        super.init()
        stream = CMIOExtensionStream(localizedName: name, streamID: UUID(uuidString: uid)!, direction: .sink,
                                     clockType: .hostTime, source: self)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration, .streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup,
         .streamSinkBufferUnderrunCount, .streamSinkEndOfData]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let p = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { p.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { p.frameDuration = CMTime(value: 1, timescale: VCam.fps) }
        if properties.contains(.streamSinkBufferQueueSize) { p.sinkBufferQueueSize = 4 }
        if properties.contains(.streamSinkBuffersRequiredForStartup) { p.sinkBuffersRequiredForStartup = 1 }
        return p
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {}

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        self.client = client
        return true
    }

    func startStream() throws {
        running = true
        log.info("Sink started")
        consume()
    }

    func stopStream() throws {
        running = false
        log.info("Sink stopped")
    }

    private func consume() {
        guard running, let client else { return }
        stream.consumeSampleBuffer(from: client) { [weak self] sb, seq, _, _, _ in
            guard let self else { return }
            if let sb, let pb = CMSampleBufferGetImageBuffer(sb) {
                self.device?.received(pb)
                let output = CMIOExtensionScheduledOutput(sequenceNumber: seq,
                                                          hostTimeInNanoseconds: UInt64(CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) * 1e9))
                self.stream.notifyScheduledOutputChanged(output)
            }
            // Next buffer (when none is queued the callback returns nil; try again shortly).
            if sb == nil {
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(5)) { self.consume() }
            } else {
                self.consume()
            }
        }
    }
}
