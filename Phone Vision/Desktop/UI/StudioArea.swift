#if os(macOS)
import SwiftUI
import AVFoundation

/// Studio mode: "Vista previa" (prepare, only you see it) and "Programa" (on air) side by side,
/// with the transition button between them.
struct StudioArea: View {
    @ObservedObject var studio: StudioMode
    @ObservedObject var scenes: Scenes
    let client: PhoneClient
    let assists: PreviewAssists
    let background: BackgroundEffects

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header(String(localized: "Vista previa"), detail: studio.previewScene?.name.loc ?? String(localized: "Elige una escena abajo"), color: .accentColor)
                ZStack {
                    StudioPreviewSurface(renderer: studio.renderer)
                    if let k = studio.waitingFor {
                        Text(k == .phone ? "Esperando el iPhone…" : k == .mac ? "Abriendo la cámara de la Mac…" : "Abriendo la captura de pantalla…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            VStack(spacing: 10) {
                Spacer()
                Button { studio.transition() } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "arrow.right.circle.fill").font(.system(size: 30))
                        Text("Transición").font(.caption.weight(.semibold))
                        Text(scenes.transition.rawValue.loc).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(width: 84, height: 96)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Pasar la vista previa al aire (⌘↩ aquí, ⌃⌥⌘T desde cualquier app)")
                .disabled(studio.previewScene.map(scenes.isLive) ?? true)
                Spacer()
            }
            .frame(width: 96)
            .background(Color(nsColor: .windowBackgroundColor))
            VStack(spacing: 0) {
                header(String(localized: "Programa"), detail: String(localized: "AL AIRE"), color: .red)
                PreviewArea(client: client, assists: assists, background: background)
            }
        }
    }

    private func header(_ title: String, detail: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.callout.weight(.semibold))
            Text(detail).font(.caption.weight(.semibold))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(color.opacity(0.2), in: Capsule())
                .foregroundStyle(color)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// The layer the preview renderer draws into.
struct StudioPreviewSurface: NSViewRepresentable {
    let renderer: StudioPreviewRenderer?

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let l = AVSampleBufferDisplayLayer()
        l.videoGravity = .resizeAspect
        l.backgroundColor = NSColor.black.cgColor
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer = CALayer()
        v.layer?.backgroundColor = NSColor.black.cgColor
        v.layer?.addSublayer(l)
        renderer?.layer = l
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.layer?.sublayers?.first?.frame = v.bounds
        CATransaction.commit()
        if let l = v.layer?.sublayers?.first as? AVSampleBufferDisplayLayer, renderer?.layer !== l { renderer?.layer = l }
    }
}
#endif
