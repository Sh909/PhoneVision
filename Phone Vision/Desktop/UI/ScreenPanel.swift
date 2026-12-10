#if os(macOS)
import SwiftUI
import AppKit

/// "Pantalla": capture a display, a window or an app, like a live-production app. The choice
/// and the options are saved.
struct ScreenPanel: View {
    @ObservedObject var source: ScreenSource
    @ObservedObject var client: PhoneClient
    @ObservedObject var audio: AudioSources
    @State private var editingCrop = false
    @State private var newPresetName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusCard
            if source.permission != .granted {
                permissionCard
            }
            presetsCard
            targetCard
            regionCard
            optionsCard
            Text("El recuadro de cámara está en Composición y el audio de la pantalla, en Audio.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
        }
        .task {
            if source.permission == .granted { await source.refresh() }
        }
        .sheet(isPresented: $editingCrop) { ScreenCropEditor(source: source) }
    }

    // MARK: Status and actions

    private var statusCard: some View {
        Card(title: "Captura de pantalla") {
            HStack(spacing: 8) {
                Circle().fill(source.running ? Color.green : Color.secondary.opacity(0.4)).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.running ? (source.activeName ?? String(localized: "Capturando")) : String(localized: "Detenida"))
                        .lineLimit(1).truncationMode(.middle)
                    if source.running, let s = client.screen {
                        Text("\(s.width)×\(s.height) · \(s.fps) fps · \(client.mainSource == .screen ? "en pantalla" : client.overlaySource == .screen ? "en la ventana" : "en segundo plano")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if source.running {
                HStack {
                    if client.mainSource != .screen {
                        Button("Mostrar como principal") { client.setMain(.screen) }
                    }
                    Button("Detener", role: .destructive) { source.stop() }
                }
            } else {
                Button {
                    Task { await source.start(makeMain: true) }
                } label: {
                    Label(source.starting ? "Iniciando…" : "Empezar captura", systemImage: "rectangle.dashed.badge.record")
                }
                .buttonStyle(.borderedProminent)
                .disabled(source.starting)
            }
            Button {
                Task { await showWithCamera() }
            } label: {
                Label("Pantalla con mi cámara encima", systemImage: "person.crop.rectangle")
            }
            .help("La captura como imagen principal y tu cámara (iPhone o Mac) en un recuadro encima")
            .disabled(source.starting)
            if let e = source.error {
                Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Screen as the main picture with a camera in the window (the iPhone if it streams,
    /// else a Mac camera, opened if needed).
    private func showWithCamera() async {
        guard await source.ensureRunning(makeMain: true) else { return }
        var pip = client.pip
        pip.enabled = true
        if client.stream != nil {
            pip.source = .phone
        } else {
            pip.source = .mac
            if client.macCamera == nil { DesktopModel.shared.macCameras.openDefault(makeMain: false) }
        }
        client.pip = pip
        client.setMain(.screen)
    }

    private var permissionCard: some View {
        Card(title: "Permiso") {
            Text(source.permission == .denied
                 ? "macOS no deja a PhoneVision grabar la pantalla. Actívalo en Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema. Puede que tengas que volver a abrir PhoneVision."
                 : "Para capturar la pantalla, macOS pide tu permiso una vez.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Dar permiso") { source.requestPermission() }
                Button("Abrir Ajustes") { source.openPrivacySettings() }
            }
        }
    }

    // MARK: What to capture

    private var targetCard: some View {
        Card(title: "Qué capturar") {
            EqualSegments(options: ScreenCaptureKind.allCases, selection: Binding(
                get: { source.settings.kind },
                set: { k in source.settings.kind = k })) { $0.rawValue }
            let list = targets
            if source.permission != .granted {
                Text("La lista aparece cuando hay permiso.").font(.caption).foregroundStyle(.secondary)
            } else if list.isEmpty {
                Text(source.settings.kind == .display ? "Buscando pantallas…" : "No hay ventanas abiertas.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(list) { t in row(t) }
                    }
                }
                .frame(maxHeight: 240)
            }
            Button {
                Task { await source.refresh() }
            } label: {
                Label("Actualizar lista", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(source.permission != .granted)
        }
    }

    private var targets: [ScreenTarget] {
        switch source.settings.kind {
        case .display: return source.displays
        case .window: return source.windows
        case .app: return source.apps
        }
    }

    private func row(_ t: ScreenTarget) -> some View {
        let selected = source.isSelected(t)
        return Button { source.select(t) } label: {
            HStack(spacing: 8) {
                icon(t).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).lineLimit(1).truncationMode(.middle)
                    Text(t.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func icon(_ t: ScreenTarget) -> some View {
        if t.kind == .display {
            Image(systemName: "display").font(.system(size: 16))
        } else if let pid = t.pid, let img = NSRunningApplication(processIdentifier: pid)?.icon {
            Image(nsImage: img).resizable().interpolation(.high)
        } else {
            Image(systemName: "macwindow").font(.system(size: 16))
        }
    }

    // MARK: Named setups

    private var presetsCard: some View {
        Card(title: "Configuraciones guardadas") {
            if source.presets.isEmpty {
                Text("Guarda lo que tienes puesto (qué capturar, zona, audio y el recuadro de cámara) para volver a ello con un clic.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(source.presets) { p in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).lineLimit(1)
                        Text(source.summary(p)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Button("Usar") { Task { await source.apply(p) } }
                    Menu {
                        Button("Guardar lo actual aquí") { source.savePreset(name: p.name) }
                        Button("Eliminar", role: .destructive) { source.deletePreset(p) }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
            }
            HStack {
                TextField("Nombre (p. ej. Clase)", text: $newPresetName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Guardar", action: save)
            }
        }
    }

    private func save() {
        source.savePreset(name: newPresetName)
        newPresetName = ""
    }

    // MARK: Region and zoom

    private var regionCard: some View {
        Card(title: "Zona y zoom") {
            Text(source.settings.crop == nil ? String(localized: "Se muestra todo.") :
                    String(format: String(localized: "Se muestra una zona · zoom %.1f×"), source.settings.zoom))
                .font(.callout)
            LabeledSlider(title: "Zoom", value: Binding(get: { Float(source.settings.zoom) }, set: { source.setZoom(Double($0)) }),
                          range: 1...4) { String(format: "%.1f×", $0) }
            HStack {
                Button("Elegir zona…") { editingCrop = true }
                    .disabled(source.permission != .granted)
                if source.settings.crop != nil {
                    Button("Mostrar todo") { source.settings.crop = nil }
                }
            }
        }
    }

    // MARK: Options

    private var optionsCard: some View {
        Card(title: "Opciones") {
            HStack(spacing: 10) {
                Text("Fotogramas")
                EqualSegments(options: [15, 30, 60], selection: Binding(
                    get: { source.settings.fps }, set: { source.settings.fps = $0 })) { "\($0) fps" }
            }
            Toggle("Mostrar el cursor", isOn: Binding(get: { source.settings.showCursor }, set: { source.settings.showCursor = $0 }))
            Toggle("Resaltar los clics", isOn: Binding(get: { source.settings.showClicks }, set: { source.settings.showClicks = $0 }))
                .help("Un círculo marca cada clic, útil en tutoriales")
            Text("PhoneVision nunca sale en su propia captura. La configuración se guarda.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
/// Audio level bar for a dBFS value (-60 … 0 dB).
/// Audio › "Audio de la pantalla": the capture's sound, mixed with the microphone.
struct ScreenAudioCard: View {
    @ObservedObject var source: ScreenSource
    @ObservedObject var audio: AudioSources

    var body: some View {
        Card(title: "Audio de la pantalla") {
            Toggle(source.settings.kind == .display ? "Capturar el audio del sistema" : "Capturar el audio de la app",
                   isOn: Binding(get: { source.settings.audio }, set: { source.settings.audio = $0 }))
            if source.settings.audio {
                LabeledSlider(title: "Volumen", value: $audio.screenVolume, range: 0...1.5) { "\(Int(($0 * 100).rounded())) %" }
                if audio.screenAudioActive {
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        LevelBar(db: audio.screenLevel)
                    }
                }
                Text(audioNote)
                    .font(.caption).foregroundStyle(audio.source == .phone && !audio.screenAudioActive ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var audioNote: String {
        switch audio.source {
        case .mac: return String(localized: "Se mezcla con el micrófono de la Mac en las grabaciones. PhoneVision no se captura a sí misma.")
        case .none: return String(localized: "Las grabaciones llevarán solo el audio de la pantalla.")
        case .phone:
            return audio.screenAudioActive
                ? String(localized: "Se mezcla con el micrófono del iPhone en las grabaciones.")
                : String(localized: "Se mezclará con el micrófono del iPhone cuando el iPhone envíe audio (actívalo arriba, en «Micrófono del iPhone»).")
        }
    }
}

struct LevelBar: View {
    let db: Float

    var body: some View {
        let v = CGFloat(min(max((db + 60) / 60, 0), 1))
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.1))
                RoundedRectangle(cornerRadius: 3)
                    .fill(v > 0.9 ? Color.red : v > 0.7 ? Color.yellow : Color.green)
                    .frame(width: g.size.width * v)
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Nivel del audio de la pantalla")
    }
}
#endif
