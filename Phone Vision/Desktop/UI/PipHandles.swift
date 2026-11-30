#if os(macOS)
import SwiftUI

/// Move and resize the picture-in-picture box with the mouse, right on the preview: drag
/// inside to move it, drag a corner to resize it. It snaps to the centre, the edges and the
/// corners (with guide lines). Only the box itself takes clicks; the rest of the preview
/// keeps tap-to-focus.
struct PipHandles: View {
    @ObservedObject var client: PhoneClient
    /// The preview is mirrored (the drag must move the other way horizontally).
    let mirror: Bool

    private struct Start {
        var center: CGPoint      // fraction of the picture, top-left origin
        var size: CGSize         // fraction of the picture
        var pipSize: Double
    }

    @State private var start: Start?
    @State private var guides: (x: CGFloat?, y: CGFloat?) = (nil, nil)
    @State private var hovering = false

    private static let snap: CGFloat = 0.018
    private static let margin: CGFloat = 0.025   // same as the compositor's

    var body: some View {
        // Only while there is a box: no 30 Hz redraws otherwise.
        if client.pip.enabled {
            GeometryReader { geo in
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { _ in
                    if let layout = client.pipeline.pipLayout {
                        content(layout, video: Self.fit(layout.output, in: geo.size))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ layout: PipLayout, video: CGRect) -> some View {
        let r = viewRect(layout.rect, video: video)
        let active = hovering || start != nil
        ZStack(alignment: .topLeading) {
            if let gx = guides.x {
                let x = video.minX + (mirror ? 1 - gx : gx) * video.width
                Path { p in p.move(to: CGPoint(x: x, y: video.minY)); p.addLine(to: CGPoint(x: x, y: video.maxY)) }
                    .stroke(Color.yellow.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
            if let gy = guides.y {
                let y = video.minY + gy * video.height
                Path { p in p.move(to: CGPoint(x: video.minX, y: y)); p.addLine(to: CGPoint(x: video.maxX, y: y)) }
                    .stroke(Color.yellow.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
            // The box: transparent but clickable; outlined while the mouse is over it.
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .overlay(Rectangle().stroke(Color.accentColor, lineWidth: active ? 2 : 0))
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
                .onHover { hovering = $0 }
                .pointerStyle(start == nil ? .grabIdle : .grabActive)
                .gesture(move(layout, video: video))
                .help("Arrastra para mover el recuadro; arrastra una esquina para cambiar su tamaño")
            if active {
                ForEach(0..<4, id: \.self) { i in
                    let corner = CGPoint(x: i % 2 == 0 ? r.minX : r.maxX, y: i < 2 ? r.minY : r.maxY)
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle().inset(by: -6))
                        .position(corner)
                        .onHover { if $0 { hovering = true } }
                        .pointerStyle(.frameResize(position: Self.position(i)))
                        .gesture(resize(layout, video: video, cornerIndex: i))
                }
            }
        }
    }

    // MARK: Gestures

    private func move(_ layout: PipLayout, video: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                let s = start ?? Start(center: CGPoint(x: layout.rect.midX, y: layout.rect.midY), size: layout.rect.size, pipSize: client.pip.size)
                if start == nil { start = s }
                let dx = v.translation.width / video.width * (mirror ? -1 : 1)
                let dy = v.translation.height / video.height
                var cx = s.center.x + dx, cy = s.center.y + dy
                let hw = s.size.width / 2, hh = s.size.height / 2
                // Keep it inside the picture.
                cx = min(max(cx, hw), 1 - hw)
                cy = min(max(cy, hh), 1 - hh)
                // Snap: edges (with the corner margin), centre.
                let my = Self.margin * layout.output.width / max(layout.output.height, 1)
                var gx: CGFloat?, gy: CGFloat?
                for (target, line) in [(Self.margin + hw, Self.margin), (0.5, 0.5), (1 - Self.margin - hw, 1 - Self.margin)] where abs(cx - target) < Self.snap {
                    cx = target; gx = line
                }
                for (target, line) in [(my + hh, my), (0.5, 0.5), (1 - my - hh, 1 - my)] where abs(cy - target) < Self.snap {
                    cy = target; gy = line
                }
                guides = (gx, gy)
                var p = client.pip
                p.x = Double(cx)
                p.y = Double(cy)
                client.pip = p
            }
            .onEnded { _ in
                start = nil
                guides = (nil, nil)
            }
    }

    /// Resizes from one corner; the opposite corner stays where it is.
    private func resize(_ layout: PipLayout, video: CGRect, cornerIndex i: Int) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let s = start ?? Start(center: CGPoint(x: layout.rect.midX, y: layout.rect.midY), size: layout.rect.size, pipSize: client.pip.size)
                if start == nil { start = s }
                // Corner order on screen: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right;
                // in picture terms the left/right swap when the preview is mirrored.
                let screenRight = i % 2 == 1
                let right = mirror ? !screenRight : screenRight
                let bottom = i >= 2
                let dx = v.translation.width / video.width * (mirror ? -1 : 1)
                let anchorX = right ? s.center.x - s.size.width / 2 : s.center.x + s.size.width / 2
                let anchorY = bottom ? s.center.y - s.size.height / 2 : s.center.y + s.size.height / 2
                let edgeX = (right ? s.center.x + s.size.width / 2 : s.center.x - s.size.width / 2) + dx
                let aspect = s.size.height / max(s.size.width, 0.0001)   // in picture fractions
                var w = abs(edgeX - anchorX)
                // The setting is a fraction of the width.
                let ratio = s.pipSize / Double(max(s.size.width, 0.0001))
                var pipSize = Double(w) * ratio
                pipSize = min(max(pipSize, PipSettings.sizeRange.lowerBound), PipSettings.sizeRange.upperBound)
                w = CGFloat(pipSize / ratio)
                let h = w * aspect
                let cx = right ? anchorX + w / 2 : anchorX - w / 2
                let cy = bottom ? anchorY + h / 2 : anchorY - h / 2
                var p = client.pip
                p.size = pipSize
                p.x = Double(cx)
                p.y = Double(cy)
                client.pip = p
            }
            .onEnded { _ in
                start = nil
            }
    }

    // MARK: Geometry

    /// The picture inside the preview (aspect fit, like the display layer).
    static func fit(_ output: CGSize, in view: CGSize) -> CGRect {
        guard output.width > 0, output.height > 0 else { return CGRect(origin: .zero, size: view) }
        let s = min(view.width / output.width, view.height / output.height)
        let w = output.width * s, h = output.height * s
        return CGRect(x: (view.width - w) / 2, y: (view.height - h) / 2, width: w, height: h)
    }

    private func viewRect(_ r: CGRect, video: CGRect) -> CGRect {
        let x = mirror ? 1 - r.maxX : r.minX
        return CGRect(x: video.minX + x * video.width, y: video.minY + r.minY * video.height,
                      width: r.width * video.width, height: r.height * video.height)
    }

    private static func position(_ i: Int) -> FrameResizePosition {
        switch i {
        case 0: return .topLeading
        case 1: return .topTrailing
        case 2: return .bottomLeading
        default: return .bottomTrailing
        }
    }
}
#endif
