#if os(macOS)
import SwiftUI
import AppKit

final class DesktopAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in DesktopModel.shared.start() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { DesktopModel.shared.client.disconnect() }
    }
}

/// Menu commands and keyboard shortcuts (⌘P photo, ⌘R record, ⌘G rotate, ⌘D disconnect).
struct DesktopCommands: Commands {
    var body: some Commands {
        CommandMenu("Cámara") {
            Button("Tomar foto") {
                let c = DesktopModel.shared.client
                c.takePhoto(destination: .desktop, burst: 1, timerSeconds: 0)
            }.keyboardShortcut("p")
            Button("Grabar / detener en la Mac") {
                let c = DesktopModel.shared.client
                if c.capture.pcRecording != nil { c.stopPcRecording() } else { c.startPcRecording(.mp4) }
            }.keyboardShortcut("r")
            Button("Girar 90°") { DesktopModel.shared.client.rotate() }.keyboardShortcut("g")
            Button("Webcam virtual encendida/apagada") {
                let v = DesktopModel.shared.vcam
                if v.install == .installed { v.enabled.toggle() } else { v.installExtension() }
            }.keyboardShortcut("k")
            Divider()
            Button("Desconectar") { DesktopModel.shared.disconnect() }.keyboardShortcut("d")
        }
        // Help › the guide, in the Settings window (macOS's own help book is not used).
        CommandGroup(replacing: .help) {
            OpenSettingsButton(tab: .guide) { Text("Guía de PhoneVision") }
                .keyboardShortcut("?", modifiers: .command)
        }
    }
}

struct DesktopRootView: View {
    @ObservedObject private var model = DesktopModel.shared
    @ObservedObject private var client = DesktopModel.shared.client
    @AppStorage("pv.ui.tab") private var tab: InspectorTab = .sources
    @State private var showInspector = true
    /// Our own sidebar button (with a short label, so it fits beside the gear in any language).
    @State private var columns: NavigationSplitViewVisibility = .all


    static let inspectorWidth: CGFloat = 340

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            DeviceSidebar(model: model, client: model.client, macCameras: model.macCameras)
                // The content's own minimum too: without the system sidebar button the column
                // opened narrower than its minimum on the first launch.
                .frame(minWidth: Self.sidebarMinWidth)
                .navigationSplitViewColumnWidth(min: Self.sidebarMinWidth, ideal: Self.sidebarMinWidth + 10, max: 360)
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    // Language, guide and the rest of the settings, next to the sidebar button.
                    // Only while the sidebar shows: hidden, they would pile up in the overflow menu.
                    if columns != .detailOnly {
                        ToolbarItemGroup {
                            settingsButton
                            Button { withAnimation { columns = .detailOnly } } label: {
                                Label("Ocultar", systemImage: "sidebar.left")
                            }
                            .help("Ocultar la barra lateral (⌃⌘S)")
                        }
                    }
                }
        } detail: {
            VStack(spacing: 0) {
                if model.studio.enabled {
                    StudioArea(studio: model.studio, scenes: model.scenes, client: client, assists: model.assists, background: model.background)
                } else {
                    PreviewArea(client: client, assists: model.assists, background: model.background)
                }
                Divider()
                SceneBar(scenes: model.scenes, client: client, studio: model.studio)
            }
                .inspector(isPresented: $showInspector) {
                    VStack(spacing: 0) {
                        InspectorTabBar(selection: $tab)
                            .equatable()
                            .padding(10)
                        Divider()
                        ScrollView {
                            Group {
                                switch tab {
                                case .sources: SourcesPanel(model: model, client: client)
                                case .composition: CompositionPanel(model: model, client: client)
                                case .audio: AudioPanel(client: client)
                                case .outputs: OutputsPanel(model: model, client: client)
                                }
                            }
                            .padding(12)
                            // Content never sets the column width (it would push the video and
                            // move the slider under the mouse): it fills the fixed width instead.
                            .frame(width: Self.inspectorWidth, alignment: .leading)
                        }
                        Divider()
                        // Set once and rarely touched: in the Settings window.
                        OpenSettingsButton(tab: .stream) {
                            Label("Calidad de transmisión, carpetas y atajos…", systemImage: "gearshape")
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.borderless)
                        .help("Abre los Ajustes (⌘,)")
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    .frame(width: Self.inspectorWidth)
                    .inspectorColumnWidth(Self.inspectorWidth)
                }
        }
        .navigationTitle(client.phoneName.map { "PhoneVision — \($0)" } ?? "PhoneVision")
        .navigationSubtitle(ProfileSubtitle.text(model.profiles))
        .toolbar {
            // With the sidebar hidden, its buttons move to the start of the window's toolbar.
            if columns == .detailOnly {
                ToolbarItemGroup(placement: .navigation) {
                    Button { withAnimation { columns = .all } } label: {
                        Label("Barra lateral", systemImage: "sidebar.left")
                    }
                    .help("Mostrar la barra lateral (⌃⌘S)")
                    settingsButton
                }
            }
            ToolbarItemGroup {
                Button { client.takePhoto(destination: .desktop, burst: 1, timerSeconds: 0) } label: {
                    Label("Foto", systemImage: "camera")
                }
                .help("Tomar una foto a resolución completa con el iPhone (⌘P)")
                .disabled(client.stream == nil || client.videoSource != .phone)
                Button { client.rotate() } label: { Label("Girar", systemImage: "rotate.right") }
                    .help("Girar la imagen 90° (⌘G)")
                    .disabled(client.displayStream == nil)
                // Red and pulsing while recording (on the Mac, or on the iPhone: then it stops that).
                let macRec = client.capture.pcRecording != nil
                let phoneRec = client.capture.phoneRecording?.active == true
                Button {
                    if macRec { client.stopPcRecording() }
                    else if phoneRec { client.stopPhoneRecording() }
                    else { client.startPcRecording(.mp4) }
                } label: {
                    StatusIcon(title: macRec || phoneRec ? "Detener" : "Grabar",
                               symbol: macRec || phoneRec ? "record.circle.fill" : "record.circle",
                               color: macRec || phoneRec ? .red : nil, pulse: macRec || phoneRec)
                }
                .help(macRec ? "Grabando en la Mac: haz clic para detener (⌘R)"
                      : phoneRec ? "Grabando en el iPhone: haz clic para detener" : "Grabar en la Mac (⌘R)")
                .disabled(client.displayStream == nil && !phoneRec)
                // The outputs side by side: record, go live, virtual webcam.
                LiveToolbarButton(live: model.live) { tab = .outputs; showInspector = true }
                Button {
                    if model.vcam.install == .installed { model.vcam.enabled.toggle() } else { tab = .outputs; showInspector = true }
                } label: {
                    StatusIcon(title: "Webcam",
                               symbol: model.vcam.enabled && model.vcam.connected ? "web.camera.fill" : "web.camera",
                               color: model.vcam.enabled && model.vcam.connected ? .green : nil)
                }
                .help(model.vcam.enabled && model.vcam.connected ? "La webcam virtual está enviando la imagen (⌘K)" : "Webcam virtual apagada (⌘K)")
                Button { model.studio.enabled.toggle() } label: {
                    StatusIcon(title: "Estudio",
                               symbol: model.studio.enabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                               color: model.studio.enabled ? .blue : nil)
                }
                .help("Modo estudio: prepara la siguiente escena en una vista previa y pásala al aire con una transición")
                ProfilesMenu(profiles: model.profiles)
                MuteToolbarButton(sources: model.audioSources)
                Button { showInspector.toggle() } label: { Label("Panel", systemImage: "sidebar.right") }
                    .help(showInspector ? "Ocultar el panel de controles" : "Mostrar el panel de controles")
            }
        }
        .sheet(isPresented: Binding(get: { client.pinPrompt != nil }, set: { if !$0 { client.submitPin(nil) } })) {
            PinSheet(phone: client.pinPrompt ?? "") { client.submitPin($0) }
        }
    }
}

extension DesktopRootView {
    /// Wide enough for the window buttons plus "Ajustes" and "Ocultar" with their labels in the
    /// language the app shows (in German they are twice as long as in English; with less room
    /// the second one moves to a menu nobody finds).
    static let sidebarMinWidth: CGFloat = {
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let labels = [String(localized: "Ajustes"), String(localized: "Ocultar")]
            .map { max(38, ($0 as NSString).size(withAttributes: [.font: font]).width) }
            .reduce(0, +)
        return max(250, (170 + labels).rounded(.up))
    }()

    private var settingsButton: some View {
        OpenSettingsButton(tab: .general) {
            Label("Ajustes", systemImage: "gearshape")
        }
        .help("Ajustes: idioma, guía de uso, calidad, carpetas y atajos (⌘,)")
    }
}

/// "Perfil": switch between complete studio setups, create, rename, duplicate, delete.
struct ProfilesMenu: View {
    @ObservedObject var profiles: Profiles

    var body: some View {
        Menu {
            // An inline picker: macOS marks the current profile with its own check mark.
            Picker("Perfiles", selection: Binding(
                get: { profiles.currentID },
                set: { id in
                    guard let p = profiles.profiles.first(where: { $0.id == id }) else { return }
                    if let why = profiles.blockedReason { Self.inform(why) } else { profiles.switchTo(p) }
                })) {
                ForEach(profiles.profiles) { p in Text(p.name.loc).tag(Optional(p.id)) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Nuevo perfil (copia del actual)…") {
                if let why = profiles.blockedReason { Self.inform(why); return }
                if let n = Self.askName(String(localized: "Nuevo perfil"), detail: String(localized: "Empieza como copia de «\(profiles.current?.name.loc ?? "")»."), initial: "") {
                    profiles.create(name: n, empty: false)
                }
            }
            Button("Nuevo perfil vacío…") {
                if let why = profiles.blockedReason { Self.inform(why); return }
                if let n = Self.askName(String(localized: "Nuevo perfil vacío"), detail: String(localized: "Empieza con las escenas y ajustes predeterminados, sin imágenes ni textos."), initial: "") {
                    profiles.create(name: n, empty: true)
                }
            }
            if let c = profiles.current {
                Button("Renombrar «\(c.name.loc)»…") {
                    if let n = Self.askName(String(localized: "Renombrar perfil"), detail: "", initial: c.name.loc) { profiles.rename(c, to: n) }
                }
                Button("Duplicar «\(c.name.loc)»") { profiles.duplicate(c) }
            }
            if profiles.profiles.count > 1 {
                Menu("Eliminar") {
                    ForEach(profiles.profiles.filter { $0.id != profiles.currentID }) { p in
                        Button(p.name.loc) {
                            if Self.confirm(String(localized: "¿Eliminar el perfil «\(p.name.loc)»?"), detail: String(localized: "No se puede deshacer.")) { profiles.delete(p) }
                        }
                    }
                }
            }
        } label: {
            Label(profiles.current?.name.loc ?? String(localized: "Perfil"), systemImage: "person.crop.rectangle.stack")
        }
        .help("Perfil: todo el estudio (escenas, imágenes, textos, audio, directo). Se guarda solo al cambiar.")
    }

    static func askName(_ title: String, detail: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title.loc
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        field.placeholderString = String(localized: "Nombre (p. ej. Clase)")
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Aceptar"))
        alert.addButton(withTitle: String(localized: "Cancelar"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let n = field.stringValue.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? nil : n
    }

    static func inform(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text.loc
        alert.runModal()
    }

    static func confirm(_ text: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = text
        alert.informativeText = detail
        alert.addButton(withTitle: String(localized: "Eliminar"))
        alert.addButton(withTitle: String(localized: "Cancelar"))
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// A toolbar icon that shows its state by colour: grey when off, coloured when on (and pulsing
/// for what is being recorded or broadcast), so it reads at a glance.
struct StatusIcon: View {
    let title: String
    let symbol: String
    var color: Color? = nil
    var pulse = false

    var body: some View {
        Label {
            Text(title.loc)
        } icon: {
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
                .symbolEffect(.pulse, options: .repeating, isActive: pulse)
        }
    }
}

/// Mutes the microphone (recordings, live stream, virtual microphone). Red while muted.
struct MuteToolbarButton: View {
    @ObservedObject var sources: AudioSources

    var body: some View {
        Button { sources.micMuted.toggle() } label: {
            StatusIcon(title: sources.micMuted ? "Silenciado" : "Micrófono",
                       symbol: sources.micMuted ? "mic.slash.fill" : "mic",
                       color: sources.micMuted ? .red : nil)
        }
        .help(sources.micMuted ? "El micrófono está silenciado: haz clic para activarlo" : "Silenciar el micrófono")
    }
}

/// Starts or stops the live stream when it is set up; else opens its tab. Its own view, so the
/// stream's per-second stats do not redraw the window.
struct LiveToolbarButton: View {
    @ObservedObject var live: LiveController
    let openTab: () -> Void

    var body: some View {
        Button {
            if live.isLive { live.stop() } else if live.hasKey { live.start() } else { openTab() }
        } label: {
            // Red and pulsing on the air; orange while it connects or reconnects.
            StatusIcon(title: live.isLive ? "Al aire" : "Directo",
                       symbol: live.isLive ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right",
                       color: live.phase == .live ? .red : live.isLive ? .orange : nil,
                       pulse: live.isLive)
        }
        .help(live.phase == .live ? "En directo: haz clic para terminar"
              : live.isLive ? "Conectando con el servidor… (clic para cancelar)" : "Emitir en directo")
    }
}

/// Equal-width tab bar for the inspector. Replaces the AppKit segmented control, which
/// recomputed its segment widths on every redraw and made the tabs shift while dragging
/// sliders. Its own view with only the selection as input, so state changes elsewhere do not
/// redraw it.
struct InspectorTabBar: View, Equatable {
    @Binding var selection: InspectorTab

    static func == (a: InspectorTabBar, b: InspectorTabBar) -> Bool { a.selection == b.selection }

    var body: some View {
        bar(InspectorTab.allCases)
    }

    private func bar(_ tabs: [InspectorTab]) -> some View {
        HStack(spacing: 2) {
            ForEach(tabs) { t in
                let selected = t == selection
                Button { selection = t } label: {
                    Text(t.rawValue.loc)
                        .font(.callout)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.rawValue.loc)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - PIN sheet

struct PinSheet: View {
    let phone: String
    let done: (String?) -> Void
    @State private var pin = ""

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield").font(.system(size: 36)).foregroundStyle(.tint)
            Text("Emparejar con \(phone)").font(.headline)
            Text("Escribe el PIN de 6 dígitos que muestra el iPhone.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            TextField("000000", text: $pin)
                .font(.system(size: 28, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(width: 180)
                .onChange(of: pin) { _, v in pin = String(v.filter(\.isNumber).prefix(6)) }
                .onSubmit { if pin.count == 6 { done(pin) } }
            HStack {
                Button("Cancelar", role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Emparejar") { done(pin) }.keyboardShortcut(.defaultAction).disabled(pin.count != 6)
            }
        }
        .padding(28)
        .frame(width: 340)
    }
}

// MARK: - Sidebar

struct DeviceSidebar: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var client: PhoneClient
    @ObservedObject var macCameras: MacCameras
    /// Typing an address is the exception (discovery finds the iPhone): folded by default.
    @AppStorage("pv.ui.manualOpen") private var manualOpen = false

    var body: some View {
        List {
            Section("Cámaras de la Mac") {
                if macCameras.devices.isEmpty {
                    Text("No hay cámaras conectadas").foregroundStyle(.secondary).font(.callout)
                }
                ForEach(macCameras.devices) { d in
                    DeviceRow(symbol: d.kind == "Integrada" ? "laptopcomputer" : "web.camera", title: d.name,
                              subtitle: macCameras.startingID == d.id ? "Abriendo…" : d.kind,
                              current: macCameras.activeID == d.id, enabled: macCameras.startingID == nil,
                              actionTitle: String(localized: "Usar")) { macCameras.use(d) }
                }
                if macCameras.activeID != nil {
                    if !macCameras.systemEffects.isEmpty {
                        Text("macOS aplica: \(macCameras.systemEffects.joined(separator: ", "))")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Button("Efectos de video de macOS…") { macCameras.openSystemVideoEffects() }
                        .help("macOS no deja a las apps quitar sus efectos (retrato, luz de estudio, fondo); se desactivan en este panel del sistema")
                    Button("Cerrar la cámara de la Mac") { macCameras.stop() }
                }
                if let e = macCameras.error { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            Section("Por cable") {
                if model.iphones.isEmpty {
                    Text("Conecta el iPhone con un cable").foregroundStyle(.secondary).font(.callout)
                }
                ForEach(model.iphones) { d in
                    let t = ConnectTarget.iphoneUsb(d)
                    DeviceRow(symbol: "iphone", title: model.label(d), subtitle: String(localized: "Cable USB"),
                              current: model.isCurrent(t)) { model.connect(t, label: model.label(d)) }
                }
            }
            Section("iPhone en la red") {
                if model.wifi.phones.isEmpty {
                    Text("Buscando…").foregroundStyle(.secondary).font(.callout)
                }
                ForEach(model.wifi.phones) { p in
                    let t = ConnectTarget.wifi(endpoint: p.endpoint, label: p.name, shortId: p.shortId)
                    DeviceRow(symbol: "wifi", title: p.name, subtitle: model.isTrusted(p) ? "Wi-Fi · emparejado" : "Wi-Fi · requiere PIN",
                              current: model.isCurrent(t)) { model.connect(t, label: p.name) }
                }
                if let e = model.wifi.error { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            Section("Conexión manual (por IP)", isExpanded: $manualOpen) {
                HStack {
                    TextField("IP del iPhone", text: $model.manualHost)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.connectManual() }
                    Button("Conectar") { model.connectManual() }
                }
            }
            if !model.trusted.isEmpty {
                Section("Emparejados") {
                    ForEach(model.trusted) { p in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(p.name.isEmpty ? "iPhone" : p.name)
                                Text(Fingerprint.display(p.fingerprint)).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Olvidar") { model.forget(p) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            Section {
                Toggle("Conectar automáticamente", isOn: $model.autoConnect)
                if client.isActive {
                    Button("Desconectar", role: .destructive) { model.disconnect() }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

struct DeviceRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    let current: Bool
    var enabled = true
    var actionTitle = String(localized: "Conectar")
    let connect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(current ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).fontWeight(current ? .semibold : .regular)
                // In use: said in words too, not only with the green colour.
                (current ? Text("En uso · \(subtitle.loc)") : Text(subtitle.loc)).font(.caption)
                    .foregroundStyle(current ? Color.green : Color.secondary).lineLimit(1)
            }
            Spacer()
            if current {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel("En uso")
            } else {
                Button(actionTitle.loc, action: connect).buttonStyle(.borderless).disabled(!enabled)
            }
        }
    }
}

// MARK: - Preview

struct PreviewArea: View {
    @ObservedObject var client: PhoneClient
    @ObservedObject var assists: PreviewAssists
    @ObservedObject var background: BackgroundEffects
    @State private var focusPoint: CGPoint?
    @State private var focusToken = 0
    /// Full technical stats, or (default) one small line with frame rate and latency.
    @AppStorage("pv.ui.statsExpanded") private var showStats = false
    @ObservedObject private var macCameras = DesktopModel.shared.macCameras

    private var rotation: Int { ((client.displayStream?.sensorOrientation ?? 0) + client.userRotation) % 360 }

    var body: some View {
        ZStack {
            // With a background effect the frames arrive already upright (rotation 0); the sensor
            // rotation is still what maps clicks to the camera.
            // Frames reach the screen already upright (see MediaPipeline.display).
            VideoSurface(pipeline: client.pipeline, rotation: 0, mirror: assists.mirror) { p, size in tapped(p, size) }
            if let s = client.displayStream {
                // With a fixed canvas the guides frame the output picture.
                if let c = client.canvasSize {
                    GuidesOverlay(assists: assists, telemetry: client.telemetry,
                                  stream: StreamStarted(codec: s.codec, width: Int(c.width), height: Int(c.height), fps: s.fps,
                                                        bitrateBps: 0, sensorOrientation: 0, cameraId: "", lensFacing: ""),
                                  rotation: 0)
                } else {
                    GuidesOverlay(assists: assists, telemetry: client.telemetry, stream: s, rotation: rotation)
                }
            } else {
                statusOverlay
            }
            // Drag the picture-in-picture box (only the box takes clicks).
            PipHandles(client: client, mirror: assists.mirror)
            // Images above it (they are drawn on top).
            ImageHandles(images: DesktopModel.shared.images, pipeline: client.pipeline, mirror: assists.mirror)
            if let f = focusPoint {
                RoundedRectangle(cornerRadius: 3).stroke(Color.yellow, lineWidth: 2)
                    .frame(width: 70, height: 70)
                    .position(f)
                    .allowsHitTesting(false)
            }
            VStack {
                HStack(alignment: .top) {
                    if client.displayStream != nil {
                        Button { showStats.toggle() } label: {
                            StatsOverlay(client: client, telemetry: client.telemetry, compact: !showStats)
                        }
                        .buttonStyle(.plain)
                        .help(showStats ? "Ocultar los detalles técnicos" : "Ver los detalles técnicos (resolución, latencia, batería…)")
                    }
                    Spacer()
                }
                Spacer()
                if let n = client.notice ?? client.capture.message {
                    Text(n.loc).font(.callout).padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                        .onTapGesture { client.notice = nil; client.capture.message = nil }
                        .padding(.bottom, 12)
                }
            }
            .padding(10)
        }
        .background(Color.black)
        .contextMenu {
            Toggle("Detalles técnicos", isOn: $showStats)
            Button("Girar 90°") { client.rotate() }
        }
    }

    private var statusOverlay: some View {
        VStack(spacing: 12) {
            switch client.phase {
            case .disconnected:
                Image(systemName: "iphone.gen3.radiowaves.left.and.right").font(.system(size: 52)).foregroundStyle(.secondary)
                Text("Conecta tu iPhone").font(.title2)
                Text("Por cable o elige uno en «iPhone en la red». Abre PhoneVision en el iPhone.\nO trabaja sin iPhone con la cámara de la Mac.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            case .connecting, .reconnecting, .connected, .pairing, .streaming:
                ProgressView().controlSize(.large)
                Text(phaseText).font(.title3)
            }
            if let e = client.error {
                Text(e.loc).foregroundStyle(.orange).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            // Working without an iPhone: the Mac's own camera is one click away.
            if !macCameras.devices.isEmpty {
                Button {
                    macCameras.openDefault()
                } label: {
                    Label(macCameras.startingID != nil ? "Abriendo la cámara de la Mac…" : "Usar la cámara de la Mac",
                          systemImage: "web.camera")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(macCameras.startingID != nil)
                .padding(.top, 8)
                if let e = macCameras.error {
                    Text(e).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center).frame(maxWidth: 420)
                }
            }
        }
        .foregroundStyle(.white)
        .padding()
    }

    private var phaseText: String {
        let who = client.phoneName ?? client.targetLabel ?? String(localized: "el iPhone")
        switch client.phase {
        case .connecting: return String(localized: "Conectando con \(who)…")
        case .reconnecting: return String(localized: "Reconectando con \(who)…")
        case .pairing: return String(localized: "Emparejando con \(who)…")
        case .connected: return String(localized: "Conectado a \(who). Esperando video…")
        default: return ""
        }
    }

    private func tapped(_ p: CGPoint, _ size: CGSize) {
        // Tap to focus drives the iPhone: only with the iPhone's picture.
        guard client.videoSource == .phone, let s = client.stream, (client.camera.capabilities?.controls.afRegions ?? 0) > 0 else { return }
        // With the mirrored preview, undo the flip before mapping the click to the frame.
        let px = assists.mirror ? size.width - p.x : p.x
        // With a fixed canvas, find the iPhone picture inside it (fitted or filled).
        let point: (Double, Double)?
        if let c = client.canvasSize {
            point = FrameGeometry.viewToCanvasFrame(px: px, py: p.y, viewW: size.width, viewH: size.height,
                                                    canvasW: c.width, canvasH: c.height, fill: client.canvas.fit == .fill,
                                                    frameW: s.width, frameH: s.height, rotation: rotation)
        } else {
            point = FrameGeometry.viewToFrame(px: px, py: p.y, viewW: size.width, viewH: size.height,
                                              frameW: s.width, frameH: s.height, rotation: rotation)
        }
        guard let (x, y) = point else { return }
        client.tapToFocus(x: x, y: y)
        focusPoint = p
        focusToken += 1
        let token = focusToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if focusToken == token { focusPoint = nil } }
    }
}

struct StatsOverlay: View {
    let client: PhoneClient
    @ObservedObject var telemetry: LiveTelemetry
    var compact = false

    var body: some View {
        let s = telemetry.stats
        VStack(alignment: .leading, spacing: 2) {
            if compact {
                // At a glance: is it smooth and how late. A click shows everything.
                HStack(spacing: 6) {
                    Circle().fill(health(s)).frame(width: 7, height: 7)
                    Text("\(String(format: "%.0f", s.displayedFps)) fps\(s.latencyMs.map { String(format: " · %.0f ms", $0) } ?? "")")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                }
            } else {
            if case .mac(_, let name, let w, let h, _) = client.videoSource {
                Text("Cámara de la Mac: \(name)")
                Text("\(w)×\(h) · \(String(format: "%.0f", s.displayedFps)) fps · latencia \(ms(s.latencyMs))")
            } else if case .screen(let name, let w, let h, _) = client.videoSource {
                Text("Pantalla: \(name)").lineLimit(1).truncationMode(.middle)
                Text("\(w)×\(h) · \(String(format: "%.0f", s.displayedFps)) fps")
            } else {
            if let st = client.stream {
                Text("\(st.width)×\(st.height) · \(st.codec == .h264 ? "H.264" : "H.265") · \(client.transport?.rawValue ?? "")")
            }
            Text(String(format: String(localized: "%.0f fps recibidos · %.0f mostrados · %.1f Mbps"), s.receivedFps, s.displayedFps, Double(s.bitrateBps) / 1e6))
            Text("Latencia \(ms(s.latencyMs)) (iPhone \(ms(s.phoneLatencyMs)), red \(ms(s.networkLatencyMs))) · RTT \(ms(s.rttMs))")
            if s.droppedPackets > 0 { Text("Descartados: \(s.droppedPackets)") }
            if let p = s.phone {
                Text("Batería \(p.batteryPercent >= 0 ? "\(p.batteryPercent) %" : "?")\(p.charging ? " ⚡︎" : "") · \(thermal(p.thermalStatus))")
            }
            if s.audioFps > 0 { Text("Audio \(Int(s.audioFps)) paquetes/s · \(ms(s.audioLatencyMs))") }
            if let d = s.decoder { Text(d).foregroundStyle(.secondary) }
            }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
    }

    private func ms(_ v: Double?) -> String { v.map { String(format: "%.0f ms", $0) } ?? "–" }

    /// Green: smooth; orange: slow or late; red: barely moving.
    private func health(_ s: ClientStats) -> Color {
        if s.displayedFps < 5 { return .red }
        if let l = s.latencyMs, l > 250 { return .orange }
        if s.receivedFps > 0 && s.displayedFps < s.receivedFps * 0.8 { return .orange }
        return .green
    }

    private func thermal(_ s: Int) -> String {
        switch s {
        case 0: return String(localized: "temperatura normal")
        case 1, 2: return String(localized: "tibio")
        case 3: return String(localized: "caliente")
        case 4...: return String(localized: "muy caliente")
        default: return String(localized: "temperatura ?")
        }
    }
}
#endif

#if os(macOS)
enum ProfileSubtitle {
    @MainActor static func text(_ p: Profiles) -> String { p.profiles.count > 1 ? String(localized: "Perfil: \(p.current?.name.loc ?? "")") : "" }
}
#endif
