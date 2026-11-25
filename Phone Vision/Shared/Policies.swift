import Foundation

/// AIMD on the encoder bitrate: ×0.75 on send-queue
/// congestion (at most once per second, never below 1 Mbps), then ×1.10 every tick after 6 s
/// without congestion until the requested bitrate is back.
final class AdaptiveBitrate {
    private let minBps = 1_000_000
    private var lastCongestionMs: Int64 = .min / 2
    private(set) var targetBps = 8_000_000
    private(set) var currentBps = 8_000_000

    func reset(_ target: Int) {
        targetBps = target
        currentBps = target
        lastCongestionMs = .min / 2
    }

    func onCongestion(nowMs: Int64) -> Int? {
        if nowMs - lastCongestionMs < 1_000 { return nil }
        lastCongestionMs = nowMs
        return change(max(min(minBps, targetBps), Int(Double(currentBps) * 0.75)))
    }

    func onTick(nowMs: Int64) -> Int? {
        if currentBps >= targetBps || nowMs - lastCongestionMs < 6_000 { return nil }
        return change(min(targetBps, Int(Double(currentBps) * 1.10)))
    }

    private func change(_ next: Int) -> Int? {
        if next == currentBps { return nil }
        currentBps = next
        return next
    }
}

/// Steps the stream down when the phone gets hot and restores it after a minute of normal
/// temperature. Status scale: 0 none … 4 critical.
final class ThermalPolicy {
    static let light = 1, moderate = 2, severe = 3, critical = 4
    private var lastChangeMs: Int64 = .min / 2
    private var coolSinceMs: Int64?
    private(set) var throttled = false

    func evaluate(status: Int, current: StreamConfig, requested: StreamConfig, nowMs: Int64) -> StreamConfig? {
        if status < 0 { return nil }
        if status <= Self.light {
            guard throttled else { return nil }
            let since = coolSinceMs ?? nowMs
            coolSinceMs = since
            if nowMs - since < 60_000 { return nil }
            throttled = false
            coolSinceMs = nil
            lastChangeMs = nowMs
            return requested
        }
        coolSinceMs = nil
        if status < Self.severe || nowMs - lastChangeMs < 30_000 { return nil }
        guard let next = status >= Self.critical ? Self.floor(current) : Self.stepDown(current), next != current else { return nil }
        throttled = true
        lastChangeMs = nowMs
        return next
    }

    private static func pixels(_ c: StreamConfig) -> Int { c.width * c.height }

    static func stepDown(_ c: StreamConfig) -> StreamConfig? {
        var n = c
        if c.fps > 30 { n.fps = 30 }
        else if pixels(c) > 1920 * 1080 { n.width = 1920; n.height = 1080; n.bitrateBps = min(c.bitrateBps, 10_000_000) }
        else if c.fps > 24 { n.fps = 24 }
        else if pixels(c) > 1280 * 720 { n.width = 1280; n.height = 720; n.bitrateBps = min(c.bitrateBps, 5_000_000) }
        else { return nil }
        return n
    }

    static func floor(_ c: StreamConfig) -> StreamConfig {
        var n = c
        if pixels(c) > 1280 * 720 { n.width = 1280; n.height = 720 }
        n.fps = min(c.fps, 24)
        n.bitrateBps = min(c.bitrateBps, 4_000_000)
        return n
    }

    static func describe(_ c: StreamConfig) -> String { "\(c.height)p\(c.fps)" }
}

enum OverloadPolicy {
    static let minFps = 5

    /// Restart at 80 % of what the encoder actually delivers.
    static func reducedFps(current: Int, measured: Double) -> Int? {
        if current <= minFps { return nil }
        return min(max(Int(measured * 0.8), minFps), current - 1)
    }
}

/// Coordinate conversions for tap to focus.
enum FrameGeometry {
    /// Click in a view showing the frame rotated clockwise by `rotation`, aspect-fit and
    /// centred → normalised point of the encoded frame, or nil on the letterbox bars.
    static func viewToFrame(px: Double, py: Double, viewW: Double, viewH: Double,
                            frameW: Int, frameH: Int, rotation: Int) -> (Double, Double)? {
        let rot = ((rotation % 360) + 360) % 360
        let quarter = rot % 180 != 0
        let shownW = Double(quarter ? frameH : frameW)
        let shownH = Double(quarter ? frameW : frameH)
        guard shownW > 0, shownH > 0, viewW > 0, viewH > 0 else { return nil }
        let scale = min(viewW / shownW, viewH / shownH)
        let boxW = shownW * scale, boxH = shownH * scale
        let rawU = (px - (viewW - boxW) / 2) / boxW
        let rawV = (py - (viewH - boxH) / 2) / boxH
        let eps = 1e-3
        if rawU < -eps || rawU > 1 + eps || rawV < -eps || rawV > 1 + eps { return nil }
        let u = min(max(rawU, 0), 1), v = min(max(rawV, 0), 1)
        switch rot {
        case 0: return (u, v)
        case 90: return (v, 1 - u)
        case 180: return (1 - u, 1 - v)
        default: return (1 - v, u)
        }
    }

    /// Click on a fixed output canvas (aspect-fit in the view) whose main picture is the camera
    /// frame turned upright and placed centred, fitted (`fill` false) or filled (`fill` true) →
    /// normalised point of the encoded frame, or nil outside the camera picture.
    static func viewToCanvasFrame(px: Double, py: Double, viewW: Double, viewH: Double,
                                  canvasW: Double, canvasH: Double, fill: Bool,
                                  frameW: Int, frameH: Int, rotation: Int) -> (Double, Double)? {
        guard canvasW > 0, canvasH > 0, viewW > 0, viewH > 0, frameW > 0, frameH > 0 else { return nil }
        // Canvas on screen.
        let k = min(viewW / canvasW, viewH / canvasH)
        let cx = (viewW - canvasW * k) / 2, cy = (viewH - canvasH * k) / 2
        guard px >= cx, px <= cx + canvasW * k, py >= cy, py <= cy + canvasH * k else { return nil }
        // Camera picture (upright) on the canvas.
        let quarter = ((rotation % 360) + 360) % 180 != 0
        let uw = Double(quarter ? frameH : frameW), uh = Double(quarter ? frameW : frameH)
        let s = fill ? max(canvasW / uw, canvasH / uh) : min(canvasW / uw, canvasH / uh)
        let rw = uw * s * k, rh = uh * s * k
        let rx = cx + (canvasW * k - rw) / 2, ry = cy + (canvasH * k - rh) / 2
        // Inside that rect the turned frame fills it exactly: reuse the plain mapping.
        return viewToFrame(px: px - rx, py: py - ry, viewW: rw, viewH: rh, frameW: frameW, frameH: frameH, rotation: rotation)
    }

    /// Inverse of `viewToFrame`: frame point → view point (for drawing the focus marker).
    static func frameToView(x: Double, y: Double, viewW: Double, viewH: Double,
                            frameW: Int, frameH: Int, rotation: Int) -> (Double, Double) {
        let rot = ((rotation % 360) + 360) % 360
        let quarter = rot % 180 != 0
        let shownW = Double(quarter ? frameH : frameW)
        let shownH = Double(quarter ? frameW : frameH)
        let scale = min(viewW / max(shownW, 1), viewH / max(shownH, 1))
        let boxW = shownW * scale, boxH = shownH * scale
        let (u, v): (Double, Double)
        switch rot {
        case 0: (u, v) = (x, y)
        case 90: (u, v) = (1 - y, x)
        case 180: (u, v) = (1 - x, 1 - y)
        default: (u, v) = (y, 1 - x)
        }
        return ((viewW - boxW) / 2 + u * boxW, (viewH - boxH) / 2 + v * boxH)
    }
}
