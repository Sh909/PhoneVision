#if os(macOS)
import Foundation
import AVFoundation
import CoreVideo
import CoreImage

struct ClientStats: Equatable {
    var receivedFps: Double = 0
    var displayedFps: Double = 0
    var bitrateBps: Int64 = 0
    /// Capture on the phone → shown on the Mac (excludes the monitor).
    var latencyMs: Double?
    /// Capture → queued on the phone (camera + encoder).
    var phoneLatencyMs: Double?
    /// Queued on the phone → received here (transport).
    var networkLatencyMs: Double?
    var rttMs: Double?
    var droppedPackets: Int64 = 0
    var decoder: String?
    var audioFps: Double = 0
    var audioLatencyMs: Double?
    var phone: DeviceStatus?
}

/// Everything on the media hot path, off the main thread: receive stats, clock sync, the
/// GOP-aware decode queue, VideoToolbox decoding, display, Mac recording and audio playback.
final class MediaPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private let clock = ClockSync()
    private let receiveRate = RateMeter()
    private let displayRate = RateMeter()
    private let audioRate = RateMeter()
    private let latency = LatencyStats()
    private let phoneLatency = LatencyStats()
    private let networkLatency = LatencyStats()
    private let audioLatency = LatencyStats()
    private var lastPongUs: Int64 = 0

    private let decodeDispatch = DispatchQueue(label: "pv-decoder", qos: .userInteractive)
    private var decodeQueue: VideoSendQueue?
    private var decoder: VideoDecoder?
    /// Effects, composition and outputs of the iPhone's picture, off the decoder: every packet
    /// must be decoded (later ones need it), but only the newest picture has to be drawn.
    private lazy var phoneRender = LatestFrame<(CVPixelBuffer, Int64)>(label: "pv-render") { [weak self] f in
        guard let self else { return }
        self.lock.lock(); let live = self.stream != nil; self.lock.unlock()
        if live { self.display(f.0, captureUs: f.1, source: .phone) }   // not after the stream ended
    }
    private var stream: StreamStarted?
    private var recorderRef: StreamRecorder?
    private var audioPlayerRef: AudioPlayer?
    private var layerRef: AVSampleBufferDisplayLayer?
    /// The layer's renderer, driven by a synchronizer on the host clock: frames carry "now" as
    /// their time and the display-immediately flag, so they are shown as soon as they arrive.
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private var receiver: AVSampleBufferVideoRenderer.Receiver?
    private var latestFrame: CVPixelBuffer?
    private var decoderDescription: String?
    private var userRotationValue = 0
    private var mainKind: SourceKind = .phone
    private var overlayKind: SourceKind?
    private var audioSourceValue: AudioSourceKind = .phone
    private var macAudioOnValue = false
    private var phoneMixerRef: AudioMixer?
    private var phoneDecoder: AACDecoder?
    private var phoneAudioFormatValue: (rate: Int, channels: Int)?
    private var pipSettings = PipSettings()
    private var canvasSettings = CanvasSettings()
    /// Latest frame of the second source (picture in picture), with its rotation and arrival time.
    private var pipFrame: (buffer: CVPixelBuffer, rotation: Int, us: Int64)?
    private let compositor = PipCompositor()
    private let cutout = PersonCutout()
    /// One main frame at a time through the effect / composition / output stages: at a source
    /// switch the old source's last frame and the new one's first can arrive on two threads,
    /// and Vision, the compositor and their buffer pools are not made for concurrent use.
    private let renderLock = NSLock()
    /// Scene transition: the last frame before the switch, faded into the new source.
    private var transitionFrom: CVPixelBuffer?
    private var transitionBeganUs: Int64 = 0
    private var transitionStartUs: Int64?
    private var transitionUs: Int64 = 400_000
    /// Virtual camera sink; frames are pushed upright (sensor + user rotation).
    var vcam: VirtualCameraFeeder?
    /// Focus peaking / zebras / histogram (preview only).
    var analyzer: FrameAnalyzer?
    /// Background blur / colour / image (preview, virtual webcam and Mac recording).
    var background: BackgroundProcessor?

    /// The source that is the picture. The others keep running (iPhone frames keep being
    /// decoded, so switching back is instant and the phone camera is not reopened) but are not
    /// shown, sent or recorded, except the one in the picture-in-picture window.
    var mainSource: SourceKind {
        get { lock.lock(); defer { lock.unlock() }; return mainKind }
        set {
            lock.lock()
            guard newValue != mainKind else { lock.unlock(); return }
            mainKind = newValue
            pipFrame = nil
            let fading = transitionFrom != nil
            lock.unlock()
            if !fading { flushDisplay() }   // a fade keeps the old picture until the new one arrives
        }
    }

    /// The source drawn in the picture-in-picture window (nil = none).
    var overlaySource: SourceKind? {
        get { lock.lock(); defer { lock.unlock() }; return overlayKind }
        set {
            lock.lock()
            if newValue != overlayKind { pipFrame = nil }
            overlayKind = newValue
            lock.unlock()
        }
    }

    /// Starts a fade from what is on screen now; it runs over the first frames of the new
    /// layout (a Mac camera that is still opening does not eat the fade).
    func beginTransition(ms: Int) {
        lock.lock()
        let now = monotonicTimeUs()
        // A pending fade (camera still opening) keeps its original picture.
        if transitionFrom == nil || now - transitionBeganUs > 3_000_000 {
            transitionFrom = latestFrame
            transitionBeganUs = now
        }
        transitionStartUs = nil
        transitionUs = Int64(max(ms, 1)) * 1000
        lock.unlock()
    }

    /// Picture in picture: the source that is not the main one goes in a corner window.
    var pip: PipSettings {
        get { lock.lock(); defer { lock.unlock() }; return pipSettings }
        set {
            lock.lock()
            pipSettings = newValue
            if !newValue.enabled { pipFrame = nil }
            lock.unlock()
        }
    }

    private var imageLayersValue: [ImageLayer] = []
    /// The latest frame of every source (studio mode's preview composes any scene from them).
    private var latestBySource: [SourceKind: (buffer: CVPixelBuffer, rotation: Int, us: Int64)] = [:]

    /// The latest frame of a source and its rotation to upright, if it arrived in the last second.
    func latestFrame(of k: SourceKind) -> (buffer: CVPixelBuffer, rotation: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let f = latestBySource[k], monotonicTimeUs() - f.us < 1_000_000 else { return nil }
        return (f.buffer, f.rotation)
    }

    /// Images over the output (visible ones only, back to front).
    var imageLayers: [ImageLayer] {
        get { lock.lock(); defer { lock.unlock() }; return imageLayersValue }
        set { lock.lock(); imageLayersValue = newValue; lock.unlock() }
    }

    /// Where each image is on the output (for the preview's handles).
    var imageLayouts: (output: CGSize, rects: [UUID: CGRect])? { compositor.lastImageLayouts }

    /// Where the picture-in-picture window is on the output (for the preview's handles).
    var pipLayout: PipLayout? { compositor.lastLayout }

    /// Fixed output size (or the main picture's own size).
    var canvas: CanvasSettings {
        get { lock.lock(); defer { lock.unlock() }; return canvasSettings }
        set { lock.lock(); canvasSettings = newValue; lock.unlock() }
    }

    /// Which audio is recorded (and played): the iPhone's, a Mac microphone's, or none.
    var audioSource: AudioSourceKind {
        get { lock.lock(); defer { lock.unlock() }; return audioSourceValue }
        set { lock.lock(); audioSourceValue = newValue; lock.unlock() }
    }

    /// The Mac's own audio (microphone and/or screen audio, mixed) goes into the recordings.
    var macAudioOn: Bool {
        get { lock.lock(); defer { lock.unlock() }; return macAudioOnValue }
        set { lock.lock(); macAudioOnValue = newValue; lock.unlock() }
    }

    /// The iPhone microphone's format (from its AudioStarted).
    var phoneAudioFormat: (rate: Int, channels: Int)? {
        get { lock.lock(); defer { lock.unlock() }; return phoneAudioFormatValue }
        set { lock.lock(); phoneAudioFormatValue = newValue; phoneDecoder = nil; lock.unlock() }
    }

    /// When set, the iPhone's microphone is decoded and mixed (with the screen audio) instead
    /// of going into the recording as it is.
    var phoneMixer: AudioMixer? {
        get { lock.lock(); defer { lock.unlock() }; return phoneMixerRef }
        set { lock.lock(); phoneMixerRef = newValue; lock.unlock() }
    }

    /// One AAC frame of the Mac's mixed audio (this Mac's clock).
    func macAudio(_ p: VideoPacket) {
        lock.lock()
        guard macAudioOnValue else { lock.unlock(); return }
        let liveSink = liveRef
        let replaySink = replayRef
        lock.unlock()
        liveSink?.pushAudio(p.data, config: Self.mixConfig, captureUs: p.captureTimeUs)
        replaySink?.pushAudio(p.data, config: Self.mixConfig, captureUs: p.captureTimeUs)
        lock.lock()
        guard let rec = recorderRef else { lock.unlock(); return }
        // A copied iPhone stream keeps the iPhone's clock: move the Mac audio onto it.
        let remote = rec.reencode ? nil : clock.localToRemote(p.captureTimeUs)
        lock.unlock()
        if rec.reencode {
            rec.writeAudio(p)
        } else if let remote {
            var q = p
            q.captureTimeUs = remote
            rec.writeAudio(q)
        }
    }

    private static let mixConfig = AudioSpecificConfig.make(sampleRate: AudioEncoder.sampleRate, channels: AudioEncoder.channels)
    private var liveRef: LiveStreamer?

    private var replayRef: ReplayBuffer?

    /// The instant replay keeps the output frames and the recording's audio.
    var replay: ReplayBuffer? {
        get { lock.lock(); defer { lock.unlock() }; return replayRef }
        set { lock.lock(); replayRef = newValue; lock.unlock() }
    }

    /// The live stream (RTMP) gets the output frames and the recording's audio.
    var live: LiveStreamer? {
        get { lock.lock(); defer { lock.unlock() }; return liveRef }
        set { lock.lock(); liveRef = newValue; lock.unlock() }
    }

    /// One frame from the Mac camera (capture time on this Mac's clock).
    func macFrame(_ pb: CVPixelBuffer, captureUs: Int64) {
        display(pb, captureUs: captureUs, source: .mac)
    }

    /// One frame of the screen capture (this Mac's clock).
    func screenFrame(_ pb: CVPixelBuffer, captureUs: Int64) {
        display(pb, captureUs: captureUs, source: .screen)
    }

    /// Mask / disparity computed on the phone (reader thread).
    func aux(_ a: AuxFrame) { background?.receive(a) }

    var userRotation: Int {
        get { lock.lock(); defer { lock.unlock() }; return userRotationValue }
        set { lock.lock(); userRotationValue = newValue; lock.unlock() }
    }

    /// Asks the phone for a keyframe (decoder resync or decode queue overflow).
    var requestKeyframe: (() -> Void)?
    var onRecorderFailure: ((String) -> Void)?

    // MARK: Session

    func reset() {
        lock.lock()
        clock.reset(); receiveRate.reset(); displayRate.reset(); audioRate.reset()
        latency.reset(); phoneLatency.reset(); networkLatency.reset(); audioLatency.reset()
        lastPongUs = monotonicTimeUs()
        decodeQueue?.close()
        let q = VideoSendQueue(capacity: 15, onCongestion: { [weak self] in self?.requestKeyframe?() }) { [weak self] packet, done in
            self?.decodeDispatch.async {
                self?.decode(packet)
                done()
            }
        }
        decodeQueue = q
        lock.unlock()
    }

    func shutdown() {
        lock.lock()
        decodeQueue?.close()
        decodeQueue = nil
        stream = nil
        lock.unlock()
        decodeDispatch.async { [weak self] in
            self?.decoder?.invalidate()
            self?.decoder = nil
            self?.phoneRender.clear()
        }
        setAudioPlayer(nil)
        flushPhonePicture()
    }

    func setStream(_ s: StreamStarted?) {
        lock.lock(); stream = s; lock.unlock()
        if s == nil { decodeQueue?.clear() }
    }

    var layer: AVSampleBufferDisplayLayer? {
        get { lock.lock(); defer { lock.unlock() }; return layerRef }
        set {
            lock.lock()
            defer { lock.unlock() }
            guard newValue !== layerRef else { return }
            layerRef = newValue
            receiver = newValue.map { synchronizer.sampleBufferReceiver(adding: $0.sampleBufferRenderer) }
            synchronizer.setRate(1, time: CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    var lastFrame: CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return latestFrame }

    /// The iPhone's picture went away: clear the screen only if it was the main picture (another
    /// source on screen keeps going), and drop its picture-in-picture frame.
    func flushPhonePicture() {
        lock.lock()
        let phoneMain = mainKind == .phone
        if !phoneMain && overlayKind == .phone { pipFrame = nil }
        lock.unlock()
        if phoneMain { flushDisplay() }
    }

    func flushDisplay() {
        analyzer?.clear()
        lock.lock()
        latestFrame = nil
        let rx = receiver
        lock.unlock()
        if let rx { Task { await rx.flush(removingDisplayedImage: true) } }
    }

    // MARK: Clock

    func pong(_ p: Pong) {
        let now = monotonicTimeUs()
        lock.lock()
        lastPongUs = now
        clock.addSample(localSendUs: p.echoSenderTimeUs, remoteUs: p.responderTimeUs, localReceiveUs: now)
        lock.unlock()
    }

    var sinceLastPongUs: Int64 { lock.lock(); defer { lock.unlock() }; return monotonicTimeUs() - lastPongUs }

    // MARK: Incoming media (connection queue)

    func video(_ p: VideoPacket) {
        recorder?.write(p) // before any decode-side dropping: the file gets every frame
        let now = monotonicTimeUs()
        lock.lock()
        receiveRate.record(now, bytes: p.data.count)
        phoneLatency.record(Double(p.sendTimeUs - p.captureTimeUs) / 1000)
        if let sent = clock.remoteToLocal(p.sendTimeUs) { networkLatency.record(Double(now - sent) / 1000) }
        let q = decodeQueue
        lock.unlock()
        q?.offer(p)
    }

    func audio(_ p: VideoPacket) {
        let now = monotonicTimeUs()
        lock.lock()
        audioRate.record(now)
        if let local = clock.remoteToLocal(p.captureTimeUs) { audioLatency.record(Double(now - local) / 1000) }
        let player = audioPlayerRef
        let fromPhone = audioSourceValue == .phone
        let mixer = phoneMixerRef
        if mixer != nil && phoneDecoder == nil, let f = phoneAudioFormatValue {
            phoneDecoder = try? AACDecoder(sampleRate: f.rate, channels: f.channels)
        }
        let decoder = phoneDecoder
        let localTime = clock.remoteToLocal(p.captureTimeUs)
        lock.unlock()
        // Mixed with the screen audio: decoded, on this Mac's clock; the mix is what is recorded.
        if fromPhone, let mixer {
            if let decoder, let localTime, let pcm = decoder.decode(p.data) {
                mixer.push(.mic, pcm, hostUs: localTime)
            }
            player?.play(p.data)
            return
        }
        // Another audio source is chosen: the iPhone's is neither recorded nor played.
        guard fromPhone else { return }
        lock.lock()
        let liveSink = liveRef
        let replaySink = replayRef
        let phoneConfig = phoneAudioFormatValue.map { AudioSpecificConfig.make(sampleRate: $0.rate, channels: $0.channels) }
        lock.unlock()
        if let phoneConfig, let localTime {
            liveSink?.pushAudio(p.data, config: phoneConfig, captureUs: localTime)
            replaySink?.pushAudio(p.data, config: phoneConfig, captureUs: localTime)
        }
        if let rec = recorder {
            if rec.reencode {
                // Same clock as the re-encoded video (this Mac's); dropped until the clock is synced.
                lock.lock(); let localTime = clock.remoteToLocal(p.captureTimeUs); lock.unlock()
                if let localTime {
                    var q = p
                    q.captureTimeUs = localTime
                    rec.writeAudio(q)
                }
            } else {
                rec.writeAudio(p)   // copied iPhone stream: the iPhone's clock, like its video
            }
        }
        player?.play(p.data)
    }

    private func decode(_ p: VideoPacket) {
        lock.lock()
        let s = stream
        lock.unlock()
        guard let s else { return }
        if decoder?.codec != s.codec {
            decoder?.invalidate()
            let d = VideoDecoder(codec: s.codec)
            let render = phoneRender
            d.onFrame = { pb, capture in render.offer((pb, capture)) }
            decoder = d
            lock.lock(); decoderDescription = d.description; lock.unlock()
        }
        do {
            try decoder?.decode(p)
        } catch {
            Log.error("Decode: \(error.localizedDescription)")
            requestKeyframe?()
        }
    }

    private func display(_ decoded: CVPixelBuffer, captureUs: Int64, source: SourceKind) {
        let local = source != .phone   // this Mac's clock
        lock.lock()
        latestBySource[source] = (decoded, (local ? 0 : (stream?.sensorOrientation ?? 0)) + (source == .screen ? 0 : userRotationValue), monotonicTimeUs())
        // Only the main source reaches the screen, the virtual webcam and the recording; the
        // window's source is kept for the picture-in-picture window, the rest is ignored.
        let pipConfig = pipSettings
        let canvasConfig = canvasSettings
        guard source == mainKind else {
            if pipConfig.enabled && source == overlayKind {
                pipFrame = (decoded, local ? 0 : (stream?.sensorOrientation ?? 0), monotonicTimeUs())
            }
            lock.unlock()
            return
        }
        // "Girar 90°" turns cameras, not a screen capture.
        let rotation0 = (local ? 0 : (stream?.sensorOrientation ?? 0)) + (source == .screen ? 0 : userRotationValue)
        let bg = background
        let overlay = overlayKind
        let images = imageLayersValue
        // A window frame older than a second is not drawn (that source stopped).
        let second = pipFrame.flatMap { monotonicTimeUs() - $0.us < 1_000_000 ? $0 : nil }
        lock.unlock()
        renderLock.lock()
        defer { renderLock.unlock() }
        // The source may have switched while this frame waited: then it is not the main one.
        lock.lock(); let stillMain = source == mainKind; lock.unlock()
        guard stillMain else { return }
        // Background effect: the processor returns an upright frame, so no rotation after it.
        var pb = decoded
        var rotation = rotation0
        if source.isCamera, let bg, bg.isActive, let processed = bg.process(decoded, rotation: rotation0, captureUs: captureUs, phoneData: !local) {
            pb = processed
            rotation = 0
        }
        // Picture in picture: always an upright composition while it is on (even before the
        // second source has a frame), so the preview never has to change its rotation.
        // A fixed canvas is composed too (every source lands at the same size).
        // Presenter cut-out: the person mask of the window's camera.
        var pipMask: CIImage?
        if pipConfig.enabled, pipConfig.cutout, overlay?.isCamera == true, let sec = second {
            pipMask = cutout.mask(sec.buffer, rotation: sec.rotation, chroma: bg?.chromaKey)
        }
        if pipConfig.enabled || canvasConfig.size != .auto || !images.isEmpty,
           let composed = compositor.compose(main: pb, mainRotation: rotation, pip: pipConfig.enabled ? second?.buffer : nil,
                                             pipRotation: second?.rotation ?? 0, settings: pipConfig, canvas: canvasConfig,
                                             pipMask: pipMask, images: images) {
            pb = composed
            rotation = 0
        }
        // Upright here (GPU) instead of rotating on screen: the fade, the webcam and the
        // recording then always get the same orientation as the preview.
        if rotation % 360 != 0, let up = compositor.upright(pb, rotation: rotation) {
            pb = up
            rotation = 0
        }
        lock.lock()
        let from = transitionFrom
        if from != nil && transitionStartUs == nil { transitionStartUs = monotonicTimeUs() }
        let start = transitionStartUs ?? 0, length = transitionUs, began = transitionBeganUs
        lock.unlock()
        if let from {
            let elapsed = monotonicTimeUs() - start
            if elapsed < length && monotonicTimeUs() - began < 3_000_000,
               let mixed = compositor.dissolve(from: from, to: pb, t: Double(elapsed) / Double(length)) {
                pb = mixed
            } else {
                lock.lock(); transitionFrom = nil; transitionStartUs = nil; lock.unlock()
            }
        }
        let now = monotonicTimeUs()   // after processing: the latency includes the effect
        lock.lock()
        displayRate.record(now)
        // The re-encoded recording mixes sources (scenes): one clock for all, this Mac's.
        var recordUs = now
        if local {
            latency.record(Double(now - captureUs) / 1000)   // same clock: capture → shown
            recordUs = captureUs
        } else if let localTime = clock.remoteToLocal(captureUs) {
            latency.record(Double(now - localTime) / 1000)
            recordUs = localTime
        }
        latestFrame = pb
        let rx = receiver
        let rec = recorderRef
        let liveSink = liveRef
        let replaySink = replayRef
        lock.unlock()
        rec?.writeFrame(pb, captureUs: recordUs)   // only records here in re-encode mode
        liveSink?.pushVideo(pb, captureUs: recordUs)
        replaySink?.pushVideo(pb, captureUs: recordUs)
        vcam?.push(pb, rotation: rotation)
        analyzer?.submit(pb)
        guard let rx, let sb = DisplayBuffers.sampleBuffer(pb) else { return }
        switch rx.enqueueImmediately(CMReadySampleBuffer(unsafeBuffer: sb)) {
        case .cancelledDueToFlushRequiredToResume, .cancelledDueToError:
            rx.flush()   // the renderer needs a flush before it accepts frames again
        default:
            break
        }
    }

    // MARK: Recording and audio

    var recorder: StreamRecorder? {
        get { lock.lock(); defer { lock.unlock() }; return recorderRef }
        set { lock.lock(); recorderRef = newValue; lock.unlock() }
    }

    func setAudioPlayer(_ p: AudioPlayer?) {
        lock.lock()
        let old = audioPlayerRef
        audioPlayerRef = p
        lock.unlock()
        old?.stop()
    }

    var audioPlayer: AudioPlayer? { lock.lock(); defer { lock.unlock() }; return audioPlayerRef }

    // MARK: Stats

    func snapshot(phone: DeviceStatus?) -> ClientStats {
        let now = monotonicTimeUs()
        lock.lock(); defer { lock.unlock() }
        return ClientStats(
            receivedFps: receiveRate.eventsPerSecond(now), displayedFps: displayRate.eventsPerSecond(now),
            bitrateBps: receiveRate.bitsPerSecond(now), latencyMs: latency.averageMs, phoneLatencyMs: phoneLatency.averageMs,
            networkLatencyMs: networkLatency.averageMs, rttMs: clock.lastRttUs.map { Double($0) / 1000 },
            droppedPackets: decodeQueue?.dropped ?? 0, decoder: decoderDescription,
            audioFps: audioRate.eventsPerSecond(now), audioLatencyMs: audioLatency.averageMs, phone: phone)
    }
}
#endif
