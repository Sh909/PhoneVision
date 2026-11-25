#if os(macOS)
import SwiftUI

/// Rectangle the (rotated, aspect-fit) video occupies inside a view of `size`.
func videoRect(in size: CGSize, frameW: Int, frameH: Int, rotation: Int) -> CGRect {
    let quarter = ((rotation % 360) + 360) % 180 != 0
    let w = Double(quarter ? frameH : frameW), h = Double(quarter ? frameW : frameH)
    guard w > 0, h > 0, size.width > 0, size.height > 0 else { return .zero }
    let s = min(size.width / w, size.height / h)
    return CGRect(x: (size.width - w * s) / 2, y: (size.height - h * s) / 2, width: w * s, height: h * s)
}

/// Monitor guides on top of the preview: aspect-ratio frame, rule-of-thirds grid, level and
/// histogram. Purely visual: nothing here is recorded or sent to the virtual webcam.
struct GuidesOverlay: View {
    @ObservedObject var assists: PreviewAssists
    let stream: StreamStarted
    let rotation: Int
    let motion: MotionState?

    var body: some View {
        GeometryReader { geo in
            let r = videoRect(in: geo.size, frameW: stream.width, frameH: stream.height, rotation: rotation)
            ZStack(alignment: .topLeading) {
                if let ratio = assists.aspect.ratio { aspectGuide(r, ratio) }
                if assists.grid { grid(r) }
                if assists.level, let m = motion { level(r, m) }
                if assists.histogram, !assists.histogramBins.isEmpty { histogram(r) }
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: Aspect guide

    private func guideRect(_ r: CGRect, _ ratio: Double) -> CGRect {
        let current = r.width / max(r.height, 1)
        if ratio > current {
            let h = r.width / ratio
            return CGRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h)
        }
        let w = r.height * ratio
        return CGRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height)
    }

    private func aspectGuide(_ r: CGRect, _ ratio: Double) -> some View {
        let g = guideRect(r, ratio)
        return ZStack(alignment: .topLeading) {
            Path { p in
                p.addRect(r)
                p.addRect(g)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            Path { p in p.addRect(g) }
                .stroke(Color.white.opacity(0.8), lineWidth: 1)
            Text(assists.aspect.rawValue)
                .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                .position(x: g.maxX - 22, y: g.minY + 10)
        }
    }

    // MARK: Grid

    private func grid(_ r: CGRect) -> some View {
        Path { p in
            for i in 1...2 {
                let x = r.minX + r.width * Double(i) / 3
                let y = r.minY + r.height * Double(i) / 3
                p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
            }
        }
        .stroke(Color.white.opacity(0.55), lineWidth: 0.8)
        .shadow(color: .black.opacity(0.6), radius: 0.5)
    }

    // MARK: Level

    /// Horizon tilt as seen in the picture (degrees, positive = picture turned clockwise).
    private func tilt(_ m: MotionState) -> Double {
        let roll = Double(m.roll)
        var t = roll - 90 * (roll / 90).rounded()       // deviation from the nearest upright position
        if stream.lensFacing == "front" { t = -t }      // the front camera sees the scene the other way
        if assists.mirror { t = -t }
        return -t
    }

    private func level(_ r: CGRect, _ m: MotionState) -> some View {
        let t = tilt(m)
        let flat = abs(Double(m.pitch)) > 60            // pointing at the floor/ceiling: roll is meaningless
        let ok = abs(t) < 0.5
        let color: Color = flat ? .gray : (ok ? .green : .yellow)
        let len = min(r.width, r.height) * 0.45
        return ZStack {
            // Fixed reference (true horizontal of the frame).
            HStack(spacing: len * 0.5) {
                Rectangle().frame(width: len * 0.25, height: 1.5)
                Rectangle().frame(width: len * 0.25, height: 1.5)
            }
            .foregroundStyle(Color.white.opacity(0.7))
            // The horizon line, turned like the scene.
            Rectangle().fill(color).frame(width: len * 0.5, height: 2)
                .rotationEffect(.degrees(flat ? 0 : t))
            Text(flat ? "Inclinación \(Int(m.pitch))°" : String(format: "%+.1f°", -t))
                .font(.caption.monospacedDigit()).foregroundStyle(color)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.45), in: Capsule())
                .offset(y: 22)
        }
        .position(x: r.midX, y: r.midY)
        .animation(.easeOut(duration: 0.12), value: t)
    }

    // MARK: Histogram

    private static func histogramPath(_ bins: [Double], width w: CGFloat, height h: CGFloat) -> Path {
        var p = Path()
        let step: CGFloat = w / CGFloat(max(bins.count, 1))
        p.move(to: CGPoint(x: 0, y: h))
        for (i, v) in bins.enumerated() {
            let y: CGFloat = h - CGFloat(v) * h
            let x0: CGFloat = CGFloat(i) * step
            p.addLine(to: CGPoint(x: x0, y: y))
            p.addLine(to: CGPoint(x: x0 + step, y: y))
        }
        p.addLine(to: CGPoint(x: w, y: h))
        p.closeSubpath()
        return p
    }

    private func histogram(_ r: CGRect) -> some View {
        let w: CGFloat = 160
        let h: CGFloat = 64
        let x: CGFloat = r.maxX - w / 2 - 14
        let y: CGFloat = r.maxY - h / 2 - 14
        return Self.histogramPath(assists.histogramBins, width: w, height: h)
            .fill(Color.white.opacity(0.75))
            .frame(width: w, height: h)
            .padding(6)
            .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            .position(x: x, y: y)
    }
}

/// "Guías" tab of the inspector.
struct AssistPanel: View {
    @ObservedObject var assists: PreviewAssists

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Card(title: "Encuadre") {
                Picker("Guía de proporción", selection: $assists.aspect) {
                    ForEach(AspectGuide.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Cuadrícula (tercios)", isOn: $assists.grid)
                Toggle("Nivel del horizonte", isOn: $assists.level)
                Toggle("Espejo en la vista previa", isOn: $assists.mirror)
                Text("El espejo solo afecta a esta vista: la grabación y la webcam virtual no se invierten.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card(title: "Enfoque") {
                Toggle("Asistencia de enfoque (focus peaking)", isOn: $assists.peaking)
                if assists.peaking {
                    Picker("Color", selection: $assists.peakingColor) {
                        ForEach(PeakingColor.allCases) { Text($0.rawValue).tag($0) }
                    }
                    LabeledSlider(title: "Sensibilidad", value: Binding(get: { Float(1 - assists.peakingThreshold) },
                                                                        set: { assists.peakingThreshold = Double(1 - $0) }),
                                  range: 0...1, format: { "\(Int($0 * 100)) %" })
                }
            }
            Card(title: "Exposición") {
                Toggle("Cebras (sobreexposición)", isOn: $assists.zebras)
                if assists.zebras {
                    LabeledSlider(title: "Nivel", value: Binding(get: { Float(assists.zebraLevel) }, set: { assists.zebraLevel = Double($0) }),
                                  range: 70...100, step: 1, format: { "\(Int($0)) %" })
                }
                Toggle("Histograma", isOn: $assists.histogram)
            }
            Text("Las guías solo se ven aquí: no se graban ni salen por la webcam virtual.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
#endif
