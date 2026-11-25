#if os(macOS)
import SwiftUI

/// "Fondo": blur, solid colour or image behind the person, computed on the Mac (Vision).
/// Applies to the preview, the virtual webcam and the Mac recording.
struct BackgroundCard: View {
    @ObservedObject var fx: BackgroundEffects

    var body: some View {
        Card(title: "Fondo") {
            Picker("Fondo", selection: $fx.mode) {
                ForEach(BackgroundMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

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
                Picker("Calidad", selection: $fx.quality) {
                    ForEach(SegmentationQuality.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                ProcessingTime(fx: fx)
            }
        }
    }

    private func float(_ b: Binding<Double>) -> Binding<Float> {
        Binding(get: { Float(b.wrappedValue) }, set: { b.wrappedValue = Double($0) })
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
