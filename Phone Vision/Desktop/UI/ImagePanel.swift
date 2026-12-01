#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// "Imagen": logos, slides or banners over every scene. Add them with the button or by
/// dropping files here; move and resize them on the preview or with these controls.
struct ImagePanel: View {
    @ObservedObject var images: ImageSources
    @ObservedObject var client: PhoneClient
    @ObservedObject var scenes: Scenes
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            listCard
            if let o = images.selected {
                detailCard(o)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let ok = urls.filter { u in ImageSources.allowedTypes.contains { t in UTType(filenameExtension: u.pathExtension)?.conforms(to: t) == true } }
            guard !ok.isEmpty else { return false }
            images.add(ok)
            return true
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: List

    private var listCard: some View {
        Card(title: "Imágenes") {
            if images.items.isEmpty {
                Text("Añade un logo, una diapositiva o un cartel. Se muestran encima de cualquier escena y salen en la grabación y en la webcam virtual. También puedes soltar archivos aquí.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            // Front image first (the list shows the top of the stack at the top).
            ForEach(images.items.reversed()) { o in row(o) }
            Button {
                choose()
            } label: {
                Label("Añadir imágenes…", systemImage: "photo.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            if let e = images.error {
                Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ o: ImageOverlay) -> some View {
        let selected = images.selectedID == o.id
        return HStack(spacing: 8) {
            Group {
                if let t = images.thumbnail(o) {
                    Image(nsImage: t).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "photo")
                }
            }
            .frame(width: 40, height: 28)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                Text(o.name).lineLimit(1).truncationMode(.middle)
                Text(status(o)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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

    private func status(_ o: ImageOverlay) -> String {
        guard o.visible else { return "Oculta" }
        var parts: [String] = []
        if let list = o.scenes {
            parts.append(list.count == 1 ? "1 escena" : "\(list.count) escenas")
            if !images.isShown(o) { parts.append("no en esta escena") }
        } else {
            parts.append("Todas las escenas")
        }
        if o.locked { parts.append("bloqueada") }
        return parts.joined(separator: " · ")
    }

    // MARK: Selected image

    private func detailCard(_ o: ImageOverlay) -> some View {
        Card(title: "Imagen seleccionada") {
            TextField("Nombre", text: Binding(get: { o.name }, set: { n in images.update(o.id) { $0.name = n } }))
                .textFieldStyle(.roundedBorder)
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
            scenesSection(o)
            HStack {
                Button { images.bringForward(o.id) } label: { Label("Al frente", systemImage: "square.2.layers.3d.top.filled") }
                Button { images.sendBackward(o.id) } label: { Label("Atrás", systemImage: "square.2.layers.3d.bottom.filled") }
                Spacer()
                Button(role: .destructive) { images.remove(o.id) } label: { Image(systemName: "trash") }
                    .help("Quitar la imagen")
            }
            Text("En la vista previa: haz clic en una imagen para elegirla, arrástrala para moverla y tira de una esquina para cambiar su tamaño.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Which scenes show the image: all of them, or the ones ticked.
    @ViewBuilder
    private func scenesSection(_ o: ImageOverlay) -> some View {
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
                            Text(s.name)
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

    /// The output size (for quick placements): what was drawn last, else the canvas, else
    /// the picture on screen.
    private var output: CGSize {
        if let o = client.pipeline.imageLayouts?.output { return o }
        if let c = client.canvasSize { return c }
        if let s = client.displayStream { return CGSize(width: s.width, height: s.height) }
        return CGSize(width: 1920, height: 1080)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ImageSources.allowedTypes
        panel.prompt = "Añadir"
        guard panel.runModal() == .OK else { return }
        images.add(panel.urls)
    }
}
#endif
