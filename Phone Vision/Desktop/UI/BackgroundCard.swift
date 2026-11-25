#if os(macOS)
import SwiftUI

/// "Fondo": blur, solid colour or image behind the person, computed on the Mac (Vision).
/// Applies to the preview, the virtual webcam and the Mac recording.
struct BackgroundCard: View {
    @ObservedObject var fx: BackgroundEffects

    var body: some View {
        Card(title: "Fondo") {
            // Own equal-width segments: the AppKit segmented control re-measures its segments
            // when the content changes and pushed the whole inspector wider.
            EqualSegments(options: BackgroundMode.allCases, selection: $fx.mode) { $0.rawValue }

            switch fx.mode {
            case .off:
                Text("Desenfoca o cambia el fondo detrás de ti con la cámara principal. Se calcula en la Mac y se aplica a la vista previa, la webcam virtual y la grabación en la Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .blur:
                LabeledSlider(title: "Intensidad", value: float($fx.blurAmount), range: 0...1) { "\(Int(($0 * 100).rounded())) %" }
            case .color:
                HStack {
                    ColorPicker("Color", selection: $fx.color, supportsOpacity: false)
                    Spacer()
                }
                HStack(spacing: 8) {
                    ForEach(BackgroundEffects.colorPresets, id: \.0) { name, c in
                        Button {
                            fx.color = c
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(c).frame(width: 10, height: 10)
                                    .overlay(Circle().stroke(Color.primary.opacity(0.3)))
                                Text(name)
                            }
                        }
                        .controlSize(.small)
                    }
                }
                Text("El verde croma sirve para recortarte en OBS con el filtro «Clave cromática».")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .image:
                HStack {
                    Text(fx.imageURL?.lastPathComponent ?? "Sin imagen")
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(fx.imageURL == nil ? .secondary : .primary)
                    Spacer(minLength: 8)
                    Button("Elegir…") { fx.chooseImage() }.controlSize(.small)
                }
                if let e = fx.imageError { Text(e).font(.caption).foregroundStyle(.orange) }
            }

            if fx.mode != .off {
                LabeledSlider(title: "Bordes suaves", value: float($fx.edgeSoftness), range: 0...1) { "\(Int(($0 * 100).rounded())) %" }
                HStack(spacing: 10) {
                    Text("Calidad")
                    EqualSegments(options: SegmentationQuality.allCases, selection: $fx.quality) { $0.rawValue }
                }
                ProcessingTime(fx: fx)
            }
        }
    }

    private func float(_ b: Binding<Double>) -> Binding<Float> {
        Binding(get: { Float(b.wrappedValue) }, set: { b.wrappedValue = Double($0) })
    }
}

/// Fixed, equal-width segmented choice (never changes its size or the panel's).
struct EqualSegments<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let title: (T) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { o in
                let selected = o == selection
                Button { selection = o } label: {
                    Text(title(o))
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(o))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Measured cost per frame, refreshed once a second (fixed height: it must not move the panel).
private struct ProcessingTime: View {
    let fx: BackgroundEffects

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let text: String = {
                guard fx.active else { return "Elige una imagen para activar el efecto." }
                guard let ms = fx.processor.averageMs else { return "Esperando video…" }
                return String(format: "%.1f ms por fotograma", ms)
            }()
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 16)
    }
}
#endif
