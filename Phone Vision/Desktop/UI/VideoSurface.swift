#if os(macOS)
import SwiftUI
import AVFoundation

/// Hosts the AVSampleBufferDisplayLayer the pipeline enqueues decoded frames into, rotated
/// clockwise by `rotation`; reports clicks in top-left view coordinates.
final class VideoSurfaceView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    /// Peaking / zebras, drawn in frame coordinates on top of the video (same rotation and fit).
    let overlayLayer = CALayer()
    var rotation = 0 { didSet { if oldValue != rotation { needsLayout = true } } }
    var mirror = false { didSet { if oldValue != mirror { needsLayout = true } } }
    var onClick: ((CGPoint, CGSize) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(displayLayer)
        overlayLayer.contentsGravity = .resizeAspect
        overlayLayer.magnificationFilter = .nearest
        displayLayer.addSublayer(overlayLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        let quarter = rotation % 180 != 0
        displayLayer.setAffineTransform(.identity)
        displayLayer.bounds = quarter ? CGRect(x: 0, y: 0, width: b.height, height: b.width) : CGRect(origin: .zero, size: b.size)
        displayLayer.position = CGPoint(x: b.midX, y: b.midY)
        // Core Animation on macOS: positive angles turn counter-clockwise. Mirror flips horizontally
        // in screen space, after the rotation.
        let rotate = CGAffineTransform(rotationAngle: -CGFloat(rotation) * .pi / 180)
        displayLayer.setAffineTransform(rotate.concatenating(CGAffineTransform(scaleX: mirror ? -1 : 1, y: 1)))
        overlayLayer.frame = displayLayer.bounds
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onClick?(CGPoint(x: p.x, y: bounds.height - p.y), bounds.size)
    }

    override var acceptsFirstResponder: Bool { true }
}

struct VideoSurface: NSViewRepresentable {
    let pipeline: MediaPipeline
    let rotation: Int
    var mirror = false
    let onClick: (CGPoint, CGSize) -> Void

    func makeNSView(context: Context) -> VideoSurfaceView {
        let v = VideoSurfaceView()
        pipeline.layer = v.displayLayer
        pipeline.analyzer?.attach(v.overlayLayer)
        return v
    }

    func updateNSView(_ v: VideoSurfaceView, context: Context) {
        v.rotation = rotation
        v.mirror = mirror
        v.onClick = onClick
        if pipeline.layer !== v.displayLayer { pipeline.layer = v.displayLayer }
    }
}
#endif
