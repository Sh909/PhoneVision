#if os(macOS)
import Foundation
import AVFoundation
import CoreImage

/// Draws studio mode's preview: another scene composed from the latest frame of each source
/// (main picture, camera box, images and texts, the same canvas as the program), about 20
/// times a second, into its own display layer. It has its own compositor, so it never touches
/// what is on air. The background effect is not drawn here (it only runs on the program).
final class StudioPreviewRenderer: @unchecked Sendable {
    struct Layout {
        var main: SourceKind
        var overlay: SourceKind?
        var pip: PipSettings
        var images: [ImageLayer]
    }

    private let pipeline: MediaPipeline
    private let compositor = PipCompositor()
    private let queue = DispatchQueue(label: "pv-studio-preview", qos: .userInitiated)
    private let lock = NSLock()
    private var layout: Layout?
    private var layerRef: AVSampleBufferDisplayLayer?
    /// The layer's renderer, fed through a synchronizer on the host clock (frames show at once).
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private var receiver: AVSampleBufferVideoRenderer.Receiver?
    private var timer: DispatchSourceTimer?
    private var waitingFor: SourceKind?

    /// The preview's main source has no picture (nil = it has one). Called on change only.
    var onWaiting: ((SourceKind?) -> Void)?

    init(pipeline: MediaPipeline) {
        self.pipeline = pipeline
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

    func set(_ l: Layout?) {
        lock.lock(); layout = l; lock.unlock()
    }

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 20, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.render() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        clearPicture()
    }

    private func clearPicture() {
        lock.lock(); let rx = receiver; lock.unlock()
        if let rx { Task { await rx.flush(removingDisplayedImage: true) } }
    }

    private func render() {
        lock.lock()
        let l = layout
        let rx = receiver
        lock.unlock()
        guard let l, let rx else { return }
        guard let main = pipeline.latestFrame(of: l.main) else {
            report(l.main)
            return
        }
        report(nil)
        let second = l.overlay.flatMap { pipeline.latestFrame(of: $0) }
        guard let composed = compositor.compose(main: main.buffer, mainRotation: main.rotation,
                                                pip: l.pip.enabled ? second?.buffer : nil, pipRotation: second?.rotation ?? 0,
                                                settings: l.pip, canvas: pipeline.canvas, pipMask: nil, images: l.images),
              let sb = DisplayBuffers.sampleBuffer(composed) else { return }
        switch rx.enqueueImmediately(CMReadySampleBuffer(unsafeBuffer: sb)) {
        case .cancelledDueToFlushRequiredToResume, .cancelledDueToError:
            rx.flush()   // the renderer needs a flush before it accepts frames again
        default:
            break
        }
    }

    private func report(_ k: SourceKind?) {
        lock.lock()
        let changed = waitingFor != k
        waitingFor = k
        let cb = onWaiting
        lock.unlock()
        if changed {
            if k != nil { clearPicture() }
            cb?(k)
        }
    }
}
#endif
