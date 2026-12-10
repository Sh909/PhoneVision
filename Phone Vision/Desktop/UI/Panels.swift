#if os(macOS)
import SwiftUI
import AppKit
import AVFoundation
import Combine

/// Rounded group with a title, like the grouped lists of the other PhoneVision apps.
struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.loc.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) { content }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.06)))
        }
        .padding(.bottom, 12)
    }
}

/// A small coloured dot before the text (the icon tinted, the title plain).
struct DotLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.imageScale(.small).font(.system(size: 6)); configuration.title }
    }
}

// MARK: - Transmisión

/// Ajustes › Transmisión: what the iPhone sends (presets, size, frame rate, codec, bitrate).
struct StreamPanel: View {
    @ObservedObject var client: PhoneClient
    @State private var draft = StreamConfig()
    @State private var loaded = false
    @State private var presetName = ""
    @State private var presetWithControls = false
    @State private var presets: [StreamPreset] = []

    /// The draft as it would be sent: the lens (Fuentes › iPhone) and the microphone (Audio)
    /// are chosen elsewhere, so never the ones this draft was loaded with.
    private var pendingConfig: StreamConfig {
        var c = draft
        c.cameraId = client.config.cameraId
        c.audio = client.config.audio
        return c
    }

    private static let sizes: [(Int, Int)] = [(3840, 2160), (2560, 1440), (1920, 1080), (1280, 720), (960, 540), (640, 480)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Card(title: "Presets") {
                ForEach(StreamPreset.builtIns + presets) { p in
                    HStack {
                        Button(p.name) { apply(p) }.buttonStyle(.link)
                        Spacer()
                        if !p.builtIn {
                            Button { delete(p) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }
                Divider()
                HStack {
                    TextField("Nombre del preset", text: $presetName).textFieldStyle(.roundedBorder)
                    Button("Guardar") { savePreset() }.disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Toggle("Incluir controles de cámara", isOn: $presetWithControls).controlSize(.small)
            }
            Card(title: "Video") {
                Picker("Resolución", selection: Binding(get: { "\(draft.width)x\(draft.height)" }, set: { v in
                    let parts = v.split(separator: "x").compactMap { Int($0) }
                    if parts.count == 2 { draft.width = parts[0]; draft.height = parts[1] }
                })) {
                    ForEach(Self.sizes, id: \.0) { w, h in Text("\(w)×\(h)").tag("\(w)x\(h)") }
                }
                Picker("Fotogramas", selection: $draft.fps) {
                    ForEach([15, 24, 30, 60], id: \.self) { Text("\($0) fps").tag($0) }
                }
                Picker("Códec", selection: $draft.codec) {
                    Text("H.264").tag(VideoCodec.h264)
                    Text("H.265 (HEVC)").tag(VideoCodec.h265)
                }.pickerStyle(.segmented)
                VStack(alignment: .leading) {
                    Text("Bitrate: \(String(format: "%.1f", Double(draft.bitrateBps) / 1e6)) Mbps")
                    Slider(value: Binding(get: { Double(draft.bitrateBps) / 1e6 }, set: { draft.bitrateBps = Int($0 * 1e6) }), in: 1...50, step: 0.5)
                }
                // Applying restarts the iPhone's camera: kept as one explicit step (not on every
                // slider move), but it says when something is waiting to be applied.
                let pending = pendingConfig != client.config
                HStack {
                    if pending {
                        Label("Cambios sin aplicar", systemImage: "circle.fill")
                            .font(.caption).foregroundStyle(.orange)
                            .labelStyle(DotLabelStyle())
                        Button("Descartar") { draft = client.config }.buttonStyle(.borderless).font(.caption)
                    }
                    Spacer()
                    Button("Aplicar") { client.updateConfig(pendingConfig) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(!pending)
                        .help("Aplica la resolución, fotogramas, códec y bitrate (⌘↩). La cámara del iPhone se reinicia un momento.")
                }
            }
            if let s = client.stream {
                Card(title: "En uso") {
                    Text("\(s.width)×\(s.height) @ \(s.fps) fps · \(s.codec == .h264 ? "H.264" : "H.265") · \(s.bitrateBps / 1_000_000) Mbps")
                    Text("El iPhone elige el tamaño compatible más cercano.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            if !loaded { draft = client.config; loaded = true }
            presets = client.settings.userPresets
        }
    }

    private func apply(_ p: StreamPreset) {
        guard var c = p.config else { return }
        c.cameraId = client.config.cameraId
        draft = c
        client.updateConfig(c)
        if let controls = p.controls { client.setControls(controls) }
    }

    private func savePreset() {
        let name = presetName.trimmingCharacters(in: .whitespaces)
        guard !StreamPreset.builtIns.contains(where: { $0.name == name }) else { return }
        var list = client.settings.userPresets.filter { $0.name != name }
        list.append(StreamPreset(name: name, config: draft, controls: presetWithControls ? client.camera.controls : nil))
        client.settings.userPresets = list
        presets = list
        presetName = ""
    }

    private func delete(_ p: StreamPreset) {
        let list = client.settings.userPresets.filter { $0.name != p.name }
        client.settings.userPresets = list
        presets = list
    }
}

struct FolderRow: View {
    let title: String
    @State var url: URL
    let set: (URL) -> Void

    var body: some View {
        HStack {
            Text(title.loc)
            Text(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Cambiar…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = url
                if panel.runModal() == .OK, let u = panel.url { url = u; set(u) }
            }.controlSize(.small)
        }
    }
}

// MARK: - Cámara

struct CameraPanel: View {
    @ObservedObject var client: PhoneClient

    var body: some View {
        if case .mac(_, let name, _, _, _) = client.videoSource {
            Text("En pantalla: \(name), una cámara de la Mac. Estos controles son del iPhone; vuelve al iPhone en la barra lateral.")
                .foregroundStyle(.secondary).padding(.top, 20).fixedSize(horizontal: false, vertical: true)
        } else if let caps = client.camera.capabilities, client.stream != nil {
            content(caps)
        } else {
            Text("Los controles aparecen mientras el iPhone transmite.").foregroundStyle(.secondary).padding(.top, 20)
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<CameraControls, T>) -> Binding<T> {
        Binding(get: { client.camera.controls[keyPath: kp] }, set: { v in
            var c = client.camera.controls
            c[keyPath: kp] = v
            client.setControls(c)
        })
    }

    @ViewBuilder
    private func content(_ caps: CameraCapabilities) -> some View {
        let k = caps.controls
        let c = client.camera.controls
        VStack(alignment: .leading, spacing: 0) {
            Card(title: "Cámara") {
                Picker("Lente", selection: Binding(get: { caps.activeCameraId }, set: { id in
                    if id != caps.activeCameraId { client.selectCamera(id) }
                })) {
                    ForEach(caps.cameras) { cam in
                        Text(cam.focal35mm > 0 ? "\(cam.name) (\(Int(safe: cam.focal35mm.rounded())) mm)" : cam.name).tag(cam.id)
                    }
                }
                if k.zoomMax > k.zoomMin {
                    let presets = caps.cameras.first { $0.id == caps.activeCameraId }?.zoomPresets ?? []
                    if !presets.isEmpty {
                        HStack {
                            ForEach(presets, id: \.self) { z in
                                Button(zoomLabel(z)) { var n = c; n.zoomRatio = z; client.setControls(n) }
                                    .buttonStyle(.bordered).tint(abs(c.zoomRatio - z) < 0.05 ? .accentColor : nil)
                            }
                        }
                    }
                    LabeledSlider(title: "Zoom", value: binding(\.zoomRatio), range: k.zoomMin...k.zoomMax, format: { zoomLabel($0) })
                }
            }
            if k.autoFocus || k.manualFocus {
                Card(title: "Enfoque") {
                    Picker("", selection: binding(\.focusMode)) {
                        Text("Automático").tag(FocusMode.continuous)
                        Text("Bloqueado").tag(FocusMode.locked)
                        if k.manualFocus { Text("Manual").tag(FocusMode.manual) }
                    }.pickerStyle(.segmented).labelsHidden()
                    if c.focusMode == .manual && k.minFocusDistance > 0 {
                        LabeledSlider(title: "Distancia", value: binding(\.focusDistance), range: 0...k.minFocusDistance,
                                      format: { $0 <= 0.01 ? "∞" : String(format: "%.2f m", 1 / $0) })
                    }
                    if k.afRegions > 0 { Text("Clic en la imagen para enfocar y medir la luz ahí.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if k.manualSensor || k.evMax > k.evMin || k.aeLock {
            Card(title: "Exposición") {
                if k.manualSensor {
                    Picker("", selection: binding(\.exposureMode)) {
                        Text("Automática").tag(ExposureMode.auto)
                        Text("Manual").tag(ExposureMode.manual)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                if c.exposureMode == .auto {
                    if k.evMax > k.evMin {
                        let step = Float(k.evStepNumerator) / Float(max(k.evStepDenominator, 1))
                        LabeledSlider(title: "Compensación",
                                      value: Binding(get: { Float(c.evIndex) }, set: { v in var n = client.camera.controls; n.evIndex = Int(v.rounded()); client.setControls(n) }),
                                      range: Float(k.evMin)...Float(k.evMax), step: 1,
                                      format: { String(format: "%+.1f EV", $0 * step) })
                    }
                    if k.aeLock { Toggle("Bloquear exposición", isOn: binding(\.aeLock)) }
                } else {
                    let isoValue = c.iso > 0 ? c.iso : (client.camera.live?.iso ?? k.isoMin)
                    LabeledSlider(title: "ISO",
                                  value: Binding(get: { Float(isoValue) }, set: { v in var n = client.camera.controls; n.iso = Int(v); client.setControls(n) }),
                                  range: Float(k.isoMin)...Float(max(k.isoMax, k.isoMin + 1)), format: { "\(Int($0))" })
                    let ns = c.exposureTimeNs > 0 ? c.exposureTimeNs : (client.camera.live?.exposureTimeNs ?? k.exposureMinNs)
                    // Logarithmic shutter slider.
                    let lo = log(Double(max(k.exposureMinNs, 1))), hi = log(Double(max(k.exposureMaxNs, k.exposureMinNs + 1)))
                    LabeledSlider(title: "Obturación",
                                  value: Binding(get: { Float(log(Double(max(ns, 1)))) }, set: { v in var n = client.camera.controls; n.exposureTimeNs = Int64(exp(Double(v))); client.setControls(n) }),
                                  range: Float(lo)...Float(hi), format: { shutter(Int64(exp(Double($0)))) })
                }
            }
            }
            Card(title: "Balance de blancos") {
                Picker("Modo", selection: Binding(get: { c.whiteBalance }, set: { wb in
                    var n = client.camera.controls
                    // Manual starts from what the camera is using now, so the picture does not jump.
                    if wb == .manual && n.whiteBalance != .manual, let live = client.camera.live, live.kelvin > 0 {
                        n.wbKelvin = live.kelvin
                        n.wbTint = live.tintValue
                    }
                    n.whiteBalance = wb
                    client.setControls(n)
                })) {
                    ForEach(k.whiteBalances.isEmpty ? [WhiteBalance.auto] : k.whiteBalances, id: \.self) { Text(wbName($0)).tag($0) }
                }
                if c.whiteBalance == .manual {
                    LabeledSlider(title: "Temperatura", value: Binding(get: { Float(c.wbKelvin) }, set: { v in
                        var n = client.camera.controls; n.wbKelvin = Int(v); client.setControls(n)
                    }), range: 2000...10000, step: 50, format: { "\(Int($0)) K" })
                    LabeledSlider(title: "Tinte", value: binding(\.wbTint), range: -150...150, step: 1,
                                  format: { String(format: "%+.0f", $0) })
                    Text("Valores de la luz de la escena: menos Kelvin = imagen más fría; tinte + = más magenta.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    if k.awbLock && c.whiteBalance == .auto { Toggle("Bloquear balance de blancos", isOn: binding(\.awbLock)) }
                    // Always present (placeholder until known) so the card never changes height.
                    Text(client.camera.live.map { $0.kelvin > 0 ? "Ahora: \($0.kelvin) K, tinte \(String(format: "%+.0f", $0.tintValue))" : "Ahora: —" } ?? "Ahora: —")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    if k.colorGains {
                        LabeledSlider(title: "Calidez", value: binding(\.warmth), range: -1...1, format: { String(format: "%+.2f", $0) })
                        LabeledSlider(title: "Matiz", value: binding(\.tint), range: -1...1, format: { String(format: "%+.2f", $0) })
                        Button("Restablecer color") { var n = c; n.warmth = 0; n.tint = 0; client.setControls(n) }.controlSize(.small)
                    }
                }
            }
            if k.stabilizationModes.count > 1 {
                Card(title: "Estabilización") {
                    Picker("Modo", selection: Binding(get: { c.stabilization }, set: { m in
                        var n = client.camera.controls; n.stabilization = m; n.eis = m != .off; client.setControls(n)
                    })) {
                        ForEach(k.stabilizationModes, id: \.self) { Text(stabName($0)).tag($0) }
                    }
                    Text(c.stabilization == .off ? "Sin recorte ni retraso añadido."
                         : (c.stabilization == .lowLatency ? "Estabiliza con el mínimo retraso: la mejor para transmitir."
                            : "Recorta la imagen y añade retraso; mejor para grabar que para transmitir."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if k.smoothFocus || k.faceDriven || k.videoHdr || k.lowLightBoost {
                Card(title: "Imagen para video") {
                    if k.smoothFocus { Toggle("Enfoque suave (sin saltos)", isOn: binding(\.smoothFocus)) }
                    if k.faceDriven { Toggle("Enfoque y exposición en caras", isOn: binding(\.faceDriven)) }
                    if k.videoHdr { Toggle("Video HDR (más rango en luces y sombras)", isOn: binding(\.videoHdr)) }
                    if k.lowLightBoost { Toggle("Realce con poca luz", isOn: binding(\.lowLightBoost)) }
                }
            }
            if k.torch || k.ois {
                Card(title: "Otros") {
                    if k.torch { Toggle("Linterna", isOn: binding(\.torch)) }
                    if k.ois { Toggle("Estabilización óptica (OIS)", isOn: binding(\.ois)) }
                }
            }
            if let live = client.camera.live {
                Card(title: "En vivo") {
                    Text("ISO \(live.iso) · \(shutter(live.exposureTimeNs)) · \(afName(live.afState)) · \(zoomLabel(live.zoomRatio))")
                        .font(.callout.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            Button("Restablecer controles") { client.setControls(CameraControls()) }
        }
    }

    private func zoomLabel(_ z: Float) -> String {
        z < 1 ? String(format: "%.1fx", z) : (abs(z - z.rounded()) < 0.05 ? "\(Int(safe: z.rounded()))x" : String(format: "%.1fx", z))
    }

    private func shutter(_ ns: Int64) -> String {
        guard ns > 0 else { return "–" }
        let s = Double(ns) / 1e9
        return s >= 0.5 ? String(format: "%.1f s", s) : "1/\(Int(safe: (1 / s).rounded())) s"
    }

    private func stabName(_ m: Stabilization) -> String {
        switch m {
        case .off: return String(localized: "Apagada")
        case .standard: return String(localized: "Estándar")
        case .cinematic: return String(localized: "Cinematográfica")
        case .cinematicExtended: return String(localized: "Cinematográfica extendida")
        case .cinematicExtendedEnhanced: return String(localized: "Extendida mejorada")
        case .lowLatency: return String(localized: "Baja latencia")
        }
    }

    private func wbName(_ w: WhiteBalance) -> String {
        switch w {
        case .auto: return String(localized: "Automático")
        case .daylight: return String(localized: "Luz de día")
        case .cloudy: return String(localized: "Nublado")
        case .incandescent: return String(localized: "Incandescente")
        case .fluorescent: return String(localized: "Fluorescente")
        case .shade: return String(localized: "Sombra")
        case .twilight: return String(localized: "Crepúsculo")
        case .warmFluorescent: return String(localized: "Fluorescente cálida")
        case .manual: return "Manual (Kelvin)"
        }
    }

    private func afName(_ s: Int) -> String {
        switch s {
        case AfState.passiveScan, AfState.activeScan: return "enfocando"
        case AfState.passiveFocused, AfState.focusedLocked: return "enfocado"
        case AfState.notFocusedLocked, AfState.passiveUnfocused: return "desenfocado"
        default: return String(localized: "AF inactivo")
        }
    }
}

/// Slider that does not fight the user: while dragging it shows its own value, sends at most
/// ~15 updates per second and the exact value on release, and ignores the iPhone's echo
/// until the finger is up. Fixed-width value text, so the layout never shifts.
struct LabeledSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var step: Float? = nil
    let format: (Float) -> String

    @State private var draft: Float = 0
    @State private var editing = false
    @State private var lastSent = Date.distantPast

    private func clamped(_ v: Float) -> Float { min(max(v, range.lowerBound), range.upperBound) }

    private var shown: Float { editing ? draft : clamped(value) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title.loc).lineLimit(1)
                Spacer(minLength: 8)
                Text(format(shown))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(minWidth: 84, alignment: .trailing)
            }
            slider
        }
    }

    @ViewBuilder private var slider: some View {
        let binding = Binding<Float>(get: { shown }, set: { v in
            draft = v
            // Throttle while dragging; the exact value goes out on release.
            if !editing || Date().timeIntervalSince(lastSent) > 1.0 / 15 {
                lastSent = Date()
                value = v
            }
        })
        let changed: (Bool) -> Void = { isEditing in
            if isEditing {
                draft = clamped(value)
                editing = true
            } else {
                editing = false
                if draft != value { value = draft }
            }
        }
        if let step {
            Slider(value: binding, in: range, step: step, onEditingChanged: changed)
        } else {
            Slider(value: binding, in: range, onEditingChanged: changed)
        }
    }
}

// MARK: - Capturar

struct CapturePanel: View {
    @ObservedObject var client: PhoneClient
    @State private var destination: CaptureDestination = .desktop
    @State private var timer = 0
    @State private var burst = 1
    @State private var container: RecordContainer = .mp4
    @State private var rec = RecordingConfig(codec: .h265, width: 3840, height: 2160, fps: 30, bitrateBps: 40_000_000)

    var body: some View {
        let cap = client.capture
        VStack(alignment: .leading, spacing: 0) {
            recordMacCard
            recordPhoneCard
            transfersCard
            ReplayCard(replay: DesktopModel.shared.replay)
            Card(title: "Foto (resolución completa)") {
                Picker("Guardar en", selection: $destination) {
                    Text("Mac").tag(CaptureDestination.desktop)
                    Text("iPhone").tag(CaptureDestination.phone)
                    Text("Ambos").tag(CaptureDestination.both)
                }.pickerStyle(.segmented)
                Picker("Temporizador", selection: $timer) {
                    Text("No").tag(0); Text("3 s").tag(3); Text("10 s").tag(10)
                }.pickerStyle(.segmented)
                Picker("Ráfaga", selection: $burst) {
                    Text("×1").tag(1); Text("×3").tag(3); Text("×5").tag(5)
                }.pickerStyle(.segmented)
                Button { client.takePhoto(destination: destination, burst: burst, timerSeconds: timer) } label: {
                    Label("Tomar foto", systemImage: "camera.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(client.stream == nil || client.videoSource != .phone)
            }
            VirtualCameraCard(vcam: DesktopModel.shared.vcam)
            if let f = cap.lastSaved {
                Button("Mostrar último archivo en Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }
            }
        }
    }

    @ViewBuilder private var recordMacCard: some View {
        let cap = client.capture
        Card(title: client.mainSource == .screen ? "Grabar en la Mac (lo que se ve)" : client.videoSource != .phone ? "Grabar en la Mac (cámara de la Mac)"
             : DesktopModel.shared.background.active ? String(localized: "Grabar en la Mac (con el fondo)") : String(localized: "Grabar en la Mac (sin recodificar)")) {
            if let r = cap.pcRecording {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text("● \(elapsed(r.startedAt)) · \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file))")
                        .foregroundStyle(.red).monospacedDigit()
                }
                Button("Detener") { client.stopPcRecording() }.buttonStyle(.borderedProminent).tint(.red)
            } else {
                Picker("Formato", selection: $container) {
                    ForEach(RecordContainer.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Button("Grabar") { client.startPcRecording(container) }.disabled(client.displayStream == nil)
            }
        }
    }

    @ViewBuilder private var recordPhoneCard: some View {
        let cap = client.capture
        Card(title: "Grabar en el iPhone (máxima calidad)") {
            if let r = cap.phoneRecording, r.active {
                Text("● \(r.width)×\(r.height) @ \(r.fps) · \(r.elapsedMs / 1000) s · \(ByteCountFormatter.string(fromByteCount: r.sizeBytes, countStyle: .file))")
                    .foregroundStyle(.red).monospacedDigit()
                Text("Libre en el iPhone: \(ByteCountFormatter.string(fromByteCount: r.freeBytes, countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Detener") { client.stopPhoneRecording() }.buttonStyle(.borderedProminent).tint(.red)
            } else {
                Picker("Resolución", selection: Binding(get: { rec.height }, set: { h in rec.height = h; rec.width = h == 2160 ? 3840 : 1920 })) {
                    Text("4K").tag(2160); Text("1080p").tag(1080)
                }.pickerStyle(.segmented)
                Picker("Fotogramas", selection: $rec.fps) { Text("30").tag(30); Text("60").tag(60) }.pickerStyle(.segmented)
                Picker("Códec", selection: $rec.codec) { Text("H.264").tag(VideoCodec.h264); Text("H.265").tag(VideoCodec.h265) }.pickerStyle(.segmented)
                Button("Grabar en el iPhone") {
                    var c = rec
                    c.bitrateBps = c.height >= 2160 ? 40_000_000 : 16_000_000
                    client.startPhoneRecording(c)
                }.disabled(client.stream == nil)
                Text("Mientras graba, la vista previa baja a 1080p.").font(.caption).foregroundStyle(.secondary)
                if let r = cap.phoneRecording, !r.active, !r.fileId.isEmpty {
                    Divider()
                    Text(r.name).lineLimit(1)
                    Button("Transferir a la Mac") { client.requestFile(r.fileId, name: r.name, kind: "video") }
                }
            }
        }
    }

    @ViewBuilder private var transfersCard: some View {
        let cap = client.capture
        if !cap.transfers.isEmpty {
            Card(title: "Transferencias") {
                ForEach(cap.transfers.reversed()) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.name).lineLimit(1).font(.callout)
                        if t.done {
                            HStack {
                                Text("Guardado").font(.caption).foregroundStyle(.green)
                                if let f = t.file { Button("Mostrar") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.buttonStyle(.link).font(.caption) }
                            }
                        } else {
                            ProgressView(value: t.progress)
                        }
                    }
                }
            }
        }
    }

    private func elapsed(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - Audio

struct AudioPanel: View {
    @ObservedObject var client: PhoneClient
    @State private var devices: [AudioOutputDevice] = []

    var body: some View {
        let a = client.audio
        VStack(alignment: .leading, spacing: 0) {
            MixerCard(sources: DesktopModel.shared.audioSources)
            AudioSourceCard(sources: DesktopModel.shared.audioSources)
            Card(title: "Micrófono del iPhone") {
                // Switched on here (it used to be in Video, behind "Aplicar").
                Toggle("Enviar el audio del iPhone", isOn: Binding(get: { client.config.audio }, set: { client.setPhoneAudio($0) }))
                    .help("La imagen del iPhone se detiene un instante al cambiarlo")
                if a.active {
                    Text("Activo · AAC \(a.sampleRate / 1000) kHz · \(a.channels == 1 ? "mono" : "estéreo")")
                        .font(.caption).foregroundStyle(.secondary)
                } else if client.config.audio {
                    Text(client.stream == nil ? "Se activa cuando el iPhone transmita." : "Abriendo el micrófono del iPhone…")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let e = a.error { Text(e).foregroundStyle(.orange).font(.callout) }
                Toggle("Escuchar en la Mac", isOn: Binding(get: { a.listening }, set: { client.setListening($0) }))
                LabeledSlider(title: "Volumen", value: Binding(get: { a.volume }, set: { client.setVolume($0) }), range: 0...2,
                              format: { "\(Int($0 * 100)) %" })
                Picker("Salida", selection: Binding(get: { a.device }, set: { client.setOutputDevice($0) })) {
                    Text("Predeterminada del sistema").tag(AudioOutputDevice?.none)
                    ForEach(devices) { Text($0.name).tag(AudioOutputDevice?.some($0)) }
                }
            }
            ScreenAudioCard(source: DesktopModel.shared.screenSource, audio: DesktopModel.shared.audioSources)
            AudioFiltersCard(sources: DesktopModel.shared.audioSources)
            VirtualMicCard(mic: DesktopModel.shared.virtualMic, sources: DesktopModel.shared.audioSources)
        }
        .onAppear { devices = AudioOutputDevice.all() }
    }
}
#endif

#if os(macOS)
/// "Micrófono virtual": install PhoneVision's own audio device once, then send the recordings'
/// audio to it so Zoom, FaceTime or Meet can pick it as their microphone.
struct VirtualMicCard: View {
    @ObservedObject var mic: VirtualMicrophone
    @ObservedObject var sources: AudioSources

    var body: some View {
        Card(title: "Micrófono virtual") {
            if mic.installed {
                Toggle("Enviar el audio a «PhoneVision Micrófono»", isOn: $mic.enabled)
                if mic.running {
                    Text(sources.source == .none && !sources.screenAudioActive
                         ? "No hay audio que enviar: elige el micrófono del iPhone o de la Mac arriba, o el audio de la pantalla."
                         : "En Zoom, FaceTime o Meet elige «PhoneVision Micrófono» como micrófono. Lleva el mismo audio que las grabaciones (el micrófono elegido arriba y, si está activado, el de la pantalla).")
                        .font(.caption).foregroundStyle(sources.source == .none && !sources.screenAudioActive ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Desinstalar…") { mic.uninstall() }
                    .buttonStyle(.borderless).font(.caption)
                    .disabled(mic.busy)
            } else {
                Text("Crea un micrófono «PhoneVision Micrófono» que otras apps pueden usar. Se instala una sola vez: macOS pedirá tu contraseña de administrador y el sonido se cortará un segundo.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button {
                    mic.install()
                } label: {
                    Label(mic.busy ? "Instalando…" : "Instalar micrófono virtual…", systemImage: "mic.badge.plus")
                }
                .disabled(mic.busy)
            }
            if let e = mic.error {
                Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { mic.refresh() }
    }
}
#endif

#if os(macOS)

/// "Filtros del micrófono": gain, rumble filter, noise gate, compressor and limiter on the
/// chosen microphone (recordings, live stream and virtual microphone), plus macOS's own voice
/// isolation.
struct AudioFiltersCard: View {
    @ObservedObject var sources: AudioSources
    @State private var micMode = AVCaptureDevice.activeMicrophoneMode

    var body: some View {
        Card(title: "Filtros del micrófono") {
            Toggle("Activar filtros", isOn: bind(\.enabled))
            if sources.filters.enabled {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    let m = sources.mixer.micMeter
                    VStack(alignment: .leading, spacing: 4) {
                        LevelBar(db: m.level)
                        Text(String(format: String(localized: "Salida %@ · reducción %.0f dB"), m.level > -100 ? String(format: String(localized: "%.0f dB"), m.level) : String(localized: "silencio"), m.reduction))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                LabeledSlider(title: "Ganancia", value: Binding(get: { Float(sources.filters.gainDb) }, set: { sources.filters.gainDb = Double($0.rounded()) }),
                              range: (-12)...24) { String(format: "%+.0f dB", $0) }
                Toggle("Quitar graves (golpes, aire acondicionado)", isOn: bind(\.highPass))
                Toggle("Puerta de ruido (silencio cuando no hablas)", isOn: bind(\.gate))
                if sources.filters.gate {
                    LabeledSlider(title: "Umbral de la puerta", value: Binding(get: { Float(sources.filters.gateThresholdDb) }, set: { sources.filters.gateThresholdDb = Double($0.rounded()) }),
                                  range: (-80)...(-20)) { String(format: "%.0f dB", $0) }
                }
                Toggle("Compresor (iguala voz fuerte y suave)", isOn: bind(\.compressor))
                if sources.filters.compressor {
                    LabeledSlider(title: "Umbral del compresor", value: Binding(get: { Float(sources.filters.compressorThresholdDb) }, set: { sources.filters.compressorThresholdDb = Double($0.rounded()) }),
                                  range: (-40)...(-5)) { String(format: "%.0f dB", $0) }
                }
                Toggle("Limitador (evita que sature)", isOn: bind(\.limiter))
                Text(sources.source == .none ? "Elige el micrófono del iPhone o de la Mac arriba para usar los filtros."
                     : "Se aplican a las grabaciones, la emisión en directo y el micrófono virtual. Si la puerta corta el principio de las palabras, baja su umbral.")
                    .font(.caption).foregroundStyle(sources.source == .none ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if sources.source == .mac {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Aislamiento de voz de macOS")
                        Text("Modo actual: \(modeName)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cambiar…") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
                }
                Text("macOS no deja a las apps activarlo por sí mismas; se elige en su panel mientras el micrófono está en uso.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            micMode = AVCaptureDevice.activeMicrophoneMode
        }
    }

    private var modeName: String {
        switch micMode {
        case .voiceIsolation: return String(localized: "aislamiento de voz")
        case .wideSpectrum: return "espectro amplio"
        default: return String(localized: "estándar")
        }
    }

    private func bind(_ key: WritableKeyPath<AudioFilterSettings, Bool>) -> Binding<Bool> {
        Binding(get: { sources.filters[keyPath: key] }, set: { sources.filters[keyPath: key] = $0 })
    }
}
#endif

#if os(macOS)
/// "Repetición instantánea": keep the last seconds of the program and save them on demand.
struct ReplayCard: View {
    @ObservedObject var replay: ReplayController

    var body: some View {
        Card(title: "Repetición instantánea") {
            Toggle("Guardar siempre los últimos segundos", isOn: $replay.enabled)
            if replay.enabled {
                HStack(spacing: 10) {
                    Text("Duración")
                    EqualSegments(options: ReplayController.choices, selection: $replay.seconds) { $0 < 60 ? "\($0) s" : "\($0 / 60) min" }
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(String(format: String(localized: "En memoria: %.0f s de %d"), min(replay.heldSeconds, Double(replay.seconds)), replay.seconds))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button {
                    Task { await replay.save() }
                } label: {
                    Label(replay.saving ? "Guardando…" : "Guardar repetición", systemImage: "gobackward").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(replay.saving)
                Text("También con ⌃⌥⌘S desde cualquier app (Ajustes › Atajos). Guarda lo que sale al aire, con el audio de las grabaciones, sin detener nada.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let u = replay.lastSaved {
                    HStack {
                        Text(u.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Mostrar en Finder") { replay.reveal() }.buttonStyle(.borderless).font(.caption)
                    }
                }
            }
            if let e = replay.error {
                Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
