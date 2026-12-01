#if os(macOS)
import SwiftUI

/// Move and resize the images on the preview: click one to select it, drag it to move it,
/// drag a corner to resize it (keeping its proportions). It snaps to the centre and the edges.
/// Locked images take no clicks, so whatever is under them (the camera box, tap to focus)
/// keeps working.
struct ImageHandles: View {
    @ObservedObject var images: ImageSources
    let pipeline: MediaPipeline
    let mirror: Bool

    private struct Start {
        var center: CGPoint
        var size: CGSize
        var width: Double
    }

    @State private var start: Start?
    @State private var guides: (x: CGFloat?, y: CGFloat?) = (nil, nil)
    @State private var hovered: UUID?

    private static let snap: CGFloat = 0.018
    private static let margin = CGFloat(ImageSources.margin)

    var body: some View {
        // Only while there is something to drag: no redraws otherwise.
        if images.items.contains(where: { $0.visible && !$0.locked }) {
            GeometryReader { geo in
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { _ in
                    if let l = pipeline.imageLayouts {
                        content(l.output, l.rects, video: PipHandles.fit(l.output, in: geo.size))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ output: CGSize, _ rects: [UUID: CGRect], video: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            guideLines(video)
            // Back to front, so the top image gets the click.
            ForEach(images.items.filter { $0.visible && !$0.locked && rects[$0.id] != nil }) { o in
                box(o, rects[o.id]!, output: output, video: video)
            }
        }
    }

    @ViewBuilder
    private func guideLines(_ video: CGRect) -> some View {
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
    }

    @ViewBuilder
    private func box(_ o: ImageOverlay, _ rect: CGRect, output: CGSize, video: CGRect) -> some View {
        let r = viewRect(rect, video: video)
        let selected = images.selectedID == o.id
        let active = selected || hovered == o.id
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay(Rectangle().stroke(selected ? Color.accentColor : Color.white.opacity(0.7),
                                        style: StrokeStyle(lineWidth: active ? 2 : 0, dash: selected ? [] : [4, 3])))
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
            .onHover { hovered = $0 ? o.id : (hovered == o.id ? nil : hovered) }
            .pointerStyle(start == nil ? .grabIdle : .grabActive)
            .simultaneousGesture(TapGesture().onEnded { images.selectedID = o.id })
            .gesture(move(o, rect, output: output, video: video))
            .help(o.name)
        if selected {
            ForEach(0..<4, id: \.self) { i in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle().inset(by: -6))
                    .position(CGPoint(x: i % 2 == 0 ? r.minX : r.maxX, y: i < 2 ? r.minY : r.maxY))
                    .pointerStyle(.frameResize(position: i == 0 ? .topLeading : i == 1 ? .topTrailing : i == 2 ? .bottomLeading : .bottomTrailing))
                    .gesture(resize(o, rect, video: video, cornerIndex: i))
            }
        }
    }

    // MARK: Gestures

    private func move(_ o: ImageOverlay, _ rect: CGRect, output: CGSize, video: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                images.selectedID = o.id
                let s = start ?? Start(center: CGPoint(x: rect.midX, y: rect.midY), size: rect.size, width: o.width)
                if start == nil { start = s }
                var cx = s.center.x + v.translation.width / video.width * (mirror ? -1 : 1)
                var cy = s.center.y + v.translation.height / video.height
                let hw = s.size.width / 2, hh = s.size.height / 2
                let my = Self.margin * output.width / max(output.height, 1)
                var gx: CGFloat?, gy: CGFloat?
                for (target, line) in [(Self.margin + hw, Self.margin), (0.5, 0.5), (1 - Self.margin - hw, 1 - Self.margin), (hw, 0), (1 - hw, 1)]
                where gx == nil && abs(cx - target) < Self.snap {
                    cx = target; gx = line
                }
                for (target, line) in [(my + hh, my), (0.5, 0.5), (1 - my - hh, 1 - my), (hh, 0), (1 - hh, 1)]
                where gy == nil && abs(cy - target) < Self.snap {
                    cy = target; gy = line
                }
                guides = (gx, gy)
                images.update(o.id) { $0.x = Double(cx); $0.y = Double(cy) }
            }
            .onEnded { _ in
                start = nil
                guides = (nil, nil)
            }
    }

    private func resize(_ o: ImageOverlay, _ rect: CGRect, video: CGRect, cornerIndex i: Int) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let s = start ?? Start(center: CGPoint(x: rect.midX, y: rect.midY), size: rect.size, width: o.width)
                if start == nil { start = s }
                let screenRight = i % 2 == 1
                let right = mirror ? !screenRight : screenRight
                let bottom = i >= 2
                let dx = v.translation.width / video.width * (mirror ? -1 : 1)
                let anchorX = right ? s.center.x - s.size.width / 2 : s.center.x + s.size.width / 2
                let anchorY = bottom ? s.center.y - s.size.height / 2 : s.center.y + s.size.height / 2
                let edgeX = (right ? s.center.x + s.size.width / 2 : s.center.x - s.size.width / 2) + dx
                let aspect = s.size.height / max(s.size.width, 0.0001)
                let w = min(max(abs(edgeX - anchorX), 0.03), 1.5)
                let h = w * aspect
                let cx = right ? anchorX + w / 2 : anchorX - w / 2
                let cy = bottom ? anchorY + h / 2 : anchorY - h / 2
                images.update(o.id) {
                    $0.width = Double(w)
                    $0.x = Double(cx)
                    $0.y = Double(cy)
                }
            }
            .onEnded { _ in start = nil }
    }

    private func viewRect(_ r: CGRect, video: CGRect) -> CGRect {
        let x = mirror ? 1 - r.maxX : r.minX
        return CGRect(x: video.minX + x * video.width, y: video.minY + r.minY * video.height,
                      width: r.width * video.width, height: r.height * video.height)
    }
}
#endif
