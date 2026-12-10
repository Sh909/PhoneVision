#if os(macOS)
import SwiftUI

/// Chooses the region of the screen capture on a still image of everything: draw a new
/// rectangle, drag it to move it, drag a corner to resize it.
struct ScreenCropEditor: View {
    @ObservedObject var source: ScreenSource
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var loading = true
    @State private var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var mode: Mode?
    @State private var startCrop = CGRect.zero

    private enum Mode { case draw(CGPoint), move, corner(Int) }
    private static let minSide: CGFloat = 0.05
    private static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Elige la zona que se muestra").font(.headline)
            Text("Dibuja un rectángulo, arrástralo para moverlo o tira de una esquina. Solo se captura esa zona, con toda su nitidez.")
                .font(.callout).foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Color.black
                    if let image {
                        let fit = Self.fit(CGSize(width: image.width, height: image.height), in: geo.size)
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .frame(width: fit.width, height: fit.height)
                            .position(x: fit.midX, y: fit.midY)
                        overlay(fit)
                            .contentShape(Rectangle())
                            .gesture(drag(fit))
                    } else {
                        Text(loading ? "Capturando una imagen…" : "No se pudo capturar una imagen (¿está elegido qué capturar?)")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(minHeight: 380)
            HStack {
                Text(label).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Todo") { crop = Self.full }
                Button("Cancelar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Aplicar") {
                    source.settings.crop = crop.width > 0.99 && crop.height > 0.99 ? nil : crop
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 540)
        .task {
            crop = source.settings.crop ?? Self.full
            image = await source.snapshot()
            loading = false
        }
    }

    private var label: String {
        guard let image else { return "" }
        let w = Int(crop.width * CGFloat(image.width)), h = Int(crop.height * CGFloat(image.height))
        let zoom = 1 / max(crop.width, crop.height)
        return crop == Self.full ? String(localized: "Todo (\(image.width)×\(image.height))") : String(localized: "Zona \(w)×\(h) · zoom \(String(format: "%.1f", zoom))×")
    }

    /// Dims what is outside the region and outlines it with handles.
    private func overlay(_ fit: CGRect) -> some View {
        let r = viewRect(fit)
        return ZStack(alignment: .topLeading) {
            Path { p in
                p.addRect(fit)
                p.addRect(r)
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            Rectangle().stroke(Color.accentColor, lineWidth: 2)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
            ForEach(0..<4, id: \.self) { i in
                Circle().fill(Color.white).overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                    .frame(width: 12, height: 12)
                    .position(corner(i, of: r))
            }
        }
    }

    private func drag(_ fit: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let p = norm(v.location, fit), s = norm(v.startLocation, fit)
                if mode == nil {
                    startCrop = crop
                    let r = viewRect(fit)
                    if let i = (0..<4).first(where: { hypot(corner($0, of: r).x - v.startLocation.x, corner($0, of: r).y - v.startLocation.y) < 14 }) {
                        mode = .corner(i)
                    } else if r.contains(v.startLocation) {
                        mode = .move
                    } else {
                        mode = .draw(s)
                    }
                }
                switch mode {
                case .draw(let a):
                    crop = Self.rect(a, p)
                case .move:
                    var c = startCrop
                    c.origin.x = min(max(startCrop.minX + p.x - s.x, 0), 1 - c.width)
                    c.origin.y = min(max(startCrop.minY + p.y - s.y, 0), 1 - c.height)
                    crop = c
                case .corner(let i):
                    // The opposite corner stays put.
                    let opposite = CGPoint(x: i % 2 == 0 ? startCrop.maxX : startCrop.minX, y: i < 2 ? startCrop.maxY : startCrop.minY)
                    crop = Self.rect(opposite, p)
                case nil:
                    break
                }
            }
            .onEnded { _ in
                mode = nil
                if crop.width < Self.minSide || crop.height < Self.minSide { crop = startCrop.width > 0 ? startCrop : Self.full }
            }
    }

    // MARK: Geometry (region in fractions of the image, top-left origin)

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        let x0 = min(max(min(a.x, b.x), 0), 1), x1 = min(max(max(a.x, b.x), 0), 1)
        let y0 = min(max(min(a.y, b.y), 0), 1), y1 = min(max(max(a.y, b.y), 0), 1)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func norm(_ p: CGPoint, _ fit: CGRect) -> CGPoint {
        CGPoint(x: (p.x - fit.minX) / max(fit.width, 1), y: (p.y - fit.minY) / max(fit.height, 1))
    }

    private func viewRect(_ fit: CGRect) -> CGRect {
        CGRect(x: fit.minX + crop.minX * fit.width, y: fit.minY + crop.minY * fit.height,
               width: crop.width * fit.width, height: crop.height * fit.height)
    }

    private func corner(_ i: Int, of r: CGRect) -> CGPoint {
        CGPoint(x: i % 2 == 0 ? r.minX : r.maxX, y: i < 2 ? r.minY : r.maxY)
    }

    private static func fit(_ size: CGSize, in view: CGSize) -> CGRect {
        let s = min(view.width / max(size.width, 1), view.height / max(size.height, 1))
        let w = size.width * s, h = size.height * s
        return CGRect(x: (view.width - w) / 2, y: (view.height - h) / 2, width: w, height: h)
    }
}
#endif
