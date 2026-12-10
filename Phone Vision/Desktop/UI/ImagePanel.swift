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
            if let o = images.selected, !o.isText {
                Card(title: "Imagen seleccionada") {
                    OverlayControls(images: images, scenes: scenes, client: client, o: o)
                }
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
            if pictures.isEmpty {
                Text("Añade un logo, una diapositiva, un cartel o un GIF animado. Se muestran encima de cualquier escena y salen en la grabación y en la webcam virtual. También puedes soltar archivos aquí.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            // Front image first (the list shows the top of the stack at the top).
            ForEach(pictures.reversed()) { o in OverlayRow(images: images, o: o) }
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

    private var pictures: [ImageOverlay] { images.items.filter { !$0.isText } }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ImageSources.allowedTypes
        panel.prompt = String(localized: "Añadir")
        guard panel.runModal() == .OK else { return }
        images.add(panel.urls)
    }
}
#endif
