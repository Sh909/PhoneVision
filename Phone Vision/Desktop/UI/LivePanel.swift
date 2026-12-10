#if os(macOS)
import SwiftUI

/// "Directo": stream what the preview shows (scenes, images, texts) to YouTube, Twitch,
/// Facebook or any RTMP server.
struct LivePanel: View {
    @ObservedObject var live: LiveController
    @State private var showKey = false
    @State private var keyDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusCard
            serviceCard
            qualityCard
        }
        .onAppear { keyDraft = live.streamKey }
        .onChange(of: live.settings.service) { _, _ in keyDraft = live.streamKey }
    }

    // MARK: Status

    private var statusCard: some View {
        Card(title: "Emitir en directo") {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 10, height: 10)
                Text(statusText).font(.headline)
                Spacer()
                if let start = live.startedAt, live.isLive {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(Self.elapsed(start)).monospacedDigit()
                    }
                }
            }
            if live.phase == .live {
                Text(String(format: String(localized: "%.1f Mbps · %.0f fps · %d perdidos%@"), live.stats.kbps / 1000, live.stats.fps, live.stats.dropped,
                            live.stats.queuedMs > 500 ? String(format: String(localized: " · red lenta (%.1f s en cola)"), live.stats.queuedMs / 1000) : ""))
                    .font(.caption.monospacedDigit()).foregroundStyle(live.stats.queuedMs > 500 ? Color.orange : Color.secondary)
            }
            if case .failed(let e) = live.phase {
                Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let m = live.message, live.phase != .live {
                Text(m).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if live.isLive {
                Button(role: .destructive) { live.stop() } label: {
                    Label("Terminar emisión", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            } else {
                Button {
                    saveKey()
                    live.start()
                } label: {
                    Label("Empezar emisión", systemImage: "dot.radiowaves.left.and.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Se emite lo mismo que ves en la vista previa: escenas, recuadro de cámara, imágenes y textos, con el audio de las grabaciones.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dotColor: Color {
        switch live.phase {
        case .live: return .red
        case .connecting, .reconnecting: return .yellow
        case .failed: return .orange
        case .idle: return .secondary.opacity(0.4)
        }
    }

    private var statusText: String {
        switch live.phase {
        case .idle: return String(localized: "Sin emitir")
        case .connecting: return String(localized: "Conectando…")
        case .live: return String(localized: "EN DIRECTO")
        case .reconnecting: return String(localized: "Reconectando…")
        case .failed: return String(localized: "No se pudo emitir")
        }
    }

    private static func elapsed(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    // MARK: Service

    private var serviceCard: some View {
        Card(title: "Destino") {
            EqualSegments(options: LiveService.allCases, selection: Binding(
                get: { live.settings.service }, set: { saveKey(); live.settings.service = $0 })) { $0.rawValue }
                .disabled(live.isLive)
            Text("Servidor").font(.callout)
            TextField("rtmp://…", text: Binding(
                get: { live.settings.server },
                set: { v in live.settings.servers[live.settings.service.rawValue] = v }))
                .textFieldStyle(.roundedBorder)
                .disabled(live.isLive)
            HStack {
                Text("Clave de transmisión").font(.callout)
                Spacer()
                Button(showKey ? "Ocultar" : "Mostrar") { showKey.toggle() }.buttonStyle(.borderless)
            }
            Group {
                if showKey {
                    TextField("Clave", text: $keyDraft)
                } else {
                    SecureField("Clave", text: $keyDraft)
                }
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit(saveKey)
            .disabled(live.isLive)
            Text(live.settings.service.keyHelp + " Se guarda en el llavero de la Mac, no en texto plano. No la compartas: quien la tenga puede emitir en tu canal.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func saveKey() {
        let k = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if k != live.streamKey { live.streamKey = k }
    }

    // MARK: Quality

    private var qualityCard: some View {
        Card(title: "Calidad") {
            HStack(spacing: 10) {
                Text("Resolución")
                EqualSegments(options: LiveResolution.allCases, selection: Binding(
                    get: { live.settings.resolution }, set: { live.settings.resolution = $0 })) { $0.rawValue }
            }
            HStack(spacing: 10) {
                Text("Fotogramas")
                EqualSegments(options: [30, 60], selection: Binding(
                    get: { live.settings.fps }, set: { live.settings.fps = $0 })) { "\($0) fps" }
            }
            LabeledSlider(title: "Velocidad de vídeo", value: Binding(
                get: { Float(live.settings.bitrateKbps) },
                set: { live.settings.bitrateKbps = Int(($0 / 250).rounded() * 250) }),
                          range: 1500...12000) { String(format: "%.1f Mbps", $0 / 1000) }
            Text("Recomendado: 1080p30 a 4,5–6 Mbps; 720p30 a 3 Mbps; 1080p60 a 6–9 Mbps (Twitch admite hasta 6). Tu conexión de subida debe tener al menos un 50 % más.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(live.isLive)
    }
}
#endif
