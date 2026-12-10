#if os(macOS)
import SwiftUI
import AppKit

/// "Texto": titles, name captions and banners written in the app, over any scene.
struct TextPanel: View {
    @ObservedObject var images: ImageSources
    @ObservedObject var client: PhoneClient
    @ObservedObject var scenes: Scenes

    private static let fonts: [String] = [""] + NSFontManager.shared.availableFontFamilies.sorted()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Card(title: "Textos") {
                if texts.isEmpty {
                    Text("Escribe un título, tu nombre con tu cargo o un cartel. Se muestran encima de cualquier escena y salen en la grabación y en la webcam virtual.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(texts.reversed()) { o in OverlayRow(images: images, o: o) }
                Text("Añadir").font(.callout)
                HStack(spacing: 6) {
                    ForEach(TextTemplate.allCases) { t in
                        Button {
                            images.addText(t, output: OverlayControls.output(client))
                        } label: {
                            Label(t.short, systemImage: t.symbol).lineLimit(1)
                        }
                        .help(t == .lowerThird ? "Rótulo inferior: nombre y cargo abajo a la izquierda" : t.rawValue)
                    }
                }
            }
            if let o = images.selected, let style = o.text {
                Card(title: "Texto seleccionado") {
                    content(o, style)
                    Divider()
                    looks(o, style)
                    Divider()
                    OverlayControls(images: images, scenes: scenes, client: client, o: o)
                }
            }
        }
    }

    private var texts: [ImageOverlay] { images.items.filter(\.isText) }

    // MARK: Content and look

    @ViewBuilder
    private func content(_ o: ImageOverlay, _ s: TextStyle) -> some View {
        TextField("Texto", text: binding(o, \.text), axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...4)
        TextField("Subtítulo (opcional, más pequeño)", text: binding(o, \.subtitle), axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...3)
    }

    @ViewBuilder
    private func looks(_ o: ImageOverlay, _ s: TextStyle) -> some View {
        HStack(spacing: 10) {
            Text("Letra")
            Picker("Letra", selection: binding(o, \.font)) {
                ForEach(Self.fonts, id: \.self) { f in
                    Text(f.isEmpty ? String(localized: "Sistema") : f).tag(f)
                }
            }
            .labelsHidden()
        }
        HStack(spacing: 12) {
            Toggle("Negrita", isOn: binding(o, \.bold))
            Toggle("Cursiva", isOn: binding(o, \.italic))
            Spacer()
            Text("Color")
            ColorPicker("Color", selection: colorBinding(o, \.color), supportsOpacity: false)
                .labelsHidden()
        }
        HStack(spacing: 10) {
            Text("Alinear")
            EqualSegments(options: TextAlign.allCases, selection: binding(o, \.align)) { $0.rawValue }
        }
        HStack(spacing: 12) {
            Toggle("Caja detrás", isOn: binding(o, \.box))
            Spacer()
            ColorPicker("Color de la caja", selection: colorBinding(o, \.boxColor), supportsOpacity: false)
                .labelsHidden()
                .disabled(!s.box)
        }
        if s.box {
            LabeledSlider(title: "Opacidad de la caja", value: Binding(get: { Float(s.boxOpacity) }, set: { v in update(o) { $0.boxOpacity = Double(v) } }),
                          range: 0.1...1) { "\(Int(($0 * 100).rounded())) %" }
        }
        Toggle("Sombra", isOn: binding(o, \.shadow))
    }

    // MARK: Bindings into the text style

    private func update(_ o: ImageOverlay, _ change: @escaping (inout TextStyle) -> Void) {
        images.update(o.id) { img in
            guard var t = img.text else { return }
            change(&t)
            img.text = t
        }
    }

    private func binding<V>(_ o: ImageOverlay, _ key: WritableKeyPath<TextStyle, V>) -> Binding<V> {
        Binding(
            get: { (images.items.first { $0.id == o.id }?.text ?? TextStyle())[keyPath: key] },
            set: { v in update(o) { $0[keyPath: key] = v } })
    }

    private func colorBinding(_ o: ImageOverlay, _ key: WritableKeyPath<TextStyle, [Double]>) -> Binding<Color> {
        Binding(
            get: {
                let c = ((images.items.first { $0.id == o.id }?.text ?? TextStyle())[keyPath: key]) + [1, 1, 1]
                return Color(.sRGB, red: c[0], green: c[1], blue: c[2])
            },
            set: { color in
                guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
                update(o) { $0[keyPath: key] = [Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent)] }
            })
    }
}
#endif
