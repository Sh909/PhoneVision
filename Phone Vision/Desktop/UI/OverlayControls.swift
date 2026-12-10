#if os(macOS)
import SwiftUI
import AppKit

/// One image or text in a list: thumbnail, name, status and the show/hide eye.
struct OverlayRow: View {
    @ObservedObject var images: ImageSources
    let o: ImageOverlay

    var body: some View {
        let selected = images.selectedID == o.id
        HStack(spacing: 8) {
            Group {
                if let t = images.thumbnail(o) {
                    Image(nsImage: t).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: o.isText ? "textformat" : "photo")
                }
            }
            .frame(width: 40, height: 28)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                Text(o.isText ? (o.text?.text ?? o.name) : o.name).lineLimit(1).truncationMode(.middle)
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                images.update(o.id) { $0.visible.toggle() }
            } label: {
                Image(systemName: o.visible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .help(o.visible ? "Ocultar" : "Mostrar")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { images.selectedID = o.id }
    }

    private var status: String {
        guard o.visible else { return String(localized: "Oculta") }
        var parts: [String] = []
        if let list = o.scenes {
            parts.append(list.count == 1 ? String(localized: "1 escena") : String(localized: "\(list.count) escenas"))
            if !images.isShown(o) { parts.append(String(localized: "no en esta escena")) }
        } else {
            parts.append(String(localized: "Todas las escenas"))
        }
        if o.locked { parts.append("bloqueada") }
        if !o.isText && images.isAnimated(o.id) { parts.append("animada") }
        return parts.joined(separator: " · ")
    }
}

/// What images and texts share: size, opacity, position, lock, scenes, order, delete.
struct OverlayControls: View {
    @ObservedObject var images: ImageSources
    @ObservedObject var scenes: Scenes
    let client: PhoneClient
    let o: ImageOverlay

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledSlider(title: "Tamaño", value: Binding(get: { Float(o.width) }, set: { v in images.update(o.id) { $0.width = Double(v) } }),
                          range: 0.03...1.5) { "\(Int(($0 * 100).rounded())) %" }
            LabeledSlider(title: "Opacidad", value: Binding(get: { Float(o.opacity) }, set: { v in images.update(o.id) { $0.opacity = Double(v) } }),
                          range: 0...1) { "\(Int(($0 * 100).rounded())) %" }
            Text("Posición").font(.callout)
            HStack(alignment: .top, spacing: 12) {
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    ForEach(0..<3, id: \.self) { r in
                        GridRow {
                            ForEach(0..<3, id: \.self) { c in
                                let p = ImagePlacement.allCases[r * 3 + c]
                                Button { images.place(o.id, p, output: output) } label: {
                                    Image(systemName: p.symbol).frame(width: 22, height: 18)
                                }
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Button { images.place(o.id, .fullScreen, output: output) } label: {
                        Label("Pantalla completa", systemImage: ImagePlacement.fullScreen.symbol)
                    }
                    Toggle("Bloquear posición", isOn: Binding(get: { o.locked }, set: { v in images.update(o.id) { $0.locked = v } }))
                        .help("No se puede arrastrar en la vista previa ni tapa sus clics")
                }
            }
            scenesSection
            HStack {
                Button { images.bringForward(o.id) } label: { Label("Al frente", systemImage: "square.2.layers.3d.top.filled") }
                Button { images.sendBackward(o.id) } label: { Label("Atrás", systemImage: "square.2.layers.3d.bottom.filled") }
                Spacer()
                Button(role: .destructive) { images.remove(o.id) } label: { Image(systemName: "trash") }
                    .help(o.isText ? "Quitar el texto" : "Quitar la imagen")
            }
            Text("En la vista previa: haz clic para elegirlo, arrástralo para moverlo y tira de una esquina para cambiar su tamaño.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Which scenes show it: all of them, or the ones ticked.
    @ViewBuilder
    private var scenesSection: some View {
        Text("Escenas").font(.callout)
        Toggle("En todas las escenas", isOn: Binding(
            get: { o.scenes == nil },
            set: { all in
                images.update(o.id) { img in
                    // "Only here" is the usual intent: start with the scene on screen.
                    img.scenes = all ? nil : (scenes.currentSceneID().map { [$0] } ?? scenes.scenes.map(\.id))
                }
            }))
        if let list = o.scenes {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(scenes.scenes) { s in
                    Toggle(isOn: Binding(
                        get: { list.contains(s.id) },
                        set: { on in
                            images.update(o.id) { img in
                                var ids = img.scenes ?? []
                                if on { if !ids.contains(s.id) { ids.append(s.id) } } else { ids.removeAll { $0 == s.id } }
                                img.scenes = ids
                            }
                        })) {
                        HStack(spacing: 4) {
                            Text(s.name.loc)
                            if scenes.currentSceneID() == s.id {
                                Text("· en pantalla").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(.leading, 18)
        }
    }

    private var output: CGSize { OverlayControls.output(client) }

    /// The output size (for quick placements): what was drawn last, else the canvas, else
    /// the picture on screen.
    static func output(_ client: PhoneClient) -> CGSize {
        if let o = client.pipeline.imageLayouts?.output { return o }
        if let c = client.canvasSize { return c }
        if let s = client.displayStream { return CGSize(width: s.width, height: s.height) }
        return CGSize(width: 1920, height: 1080)
    }
}
#endif
