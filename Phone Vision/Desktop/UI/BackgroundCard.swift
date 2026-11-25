#if os(macOS)
import SwiftUI

/// "Fondo": blur, solid colour or image behind the person, computed on the Mac (Vision).
/// Applies to the preview, the virtual webcam and the Mac recording.
struct BackgroundCard: View {
    @ObservedObject var fx: BackgroundEffects

    var body: some View {
        Card(title: "Fondo") {
            // Own equal-width segments: the AppKit segmented control re-measures its segments
            // when the content changes and pushed the whole inspector wider.
            EqualSegments(options: BackgroundMode.allCases, selection: $fx.mode) { $0.rawValue }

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
                HStack(spacing: 10) {
                    Text("Calidad")
                    EqualSegments(options: SegmentationQuality.allCases, selection: $fx.quality) { $0.rawValue }
                }
                HStack(spacing: 10) {
                    Text("Máscara")
                    EqualSegments(options: MaskSource.allCases, selection: $fx.source) { $0.rawValue }
                }
                HStack(spacing: 10) {
                    Text("Ver")
                    EqualSegments(options: BackgroundView.allCases, selection: $fx.view) { $0.rawValue }
                }
                ProcessingTime(fx: fx)
            }
        }
    }

    private func float(_ b: Binding<Double>) -> Binding<Float> {
        Binding(get: { Float(b.wrappedValue) }, set: { b.wrappedValue = Double($0) })
    }
}

/// Fixed, equal-width segmented choice (never changes its size or the panel's).
struct EqualSegments<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let title: (T) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { o in
                let selected = o == selection
                Button { selection = o } label: {
                    Text(title(o))
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(o))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Measured cost per frame, refreshed once a second (fixed height: it must not move the panel).
private struct ProcessingTime: View {
    let fx: BackgroundEffects

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let lines = Self.lines(fx)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    Text(i < lines.count ? lines[i] : " ")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(height: 48)
    }

    /// Fixed three lines (the panel must not move): Mac cost, iPhone mask, iPhone depth / note.
    @MainActor
    static func lines(_ fx: BackgroundEffects) -> [String] {
        guard fx.active else { return ["Elige una imagen para activar el efecto."] }
        let s = fx.processor.stats
        var out = [s.macMs.map { String(format: "Mac: %.1f ms por fotograma", $0) } ?? "Esperando video…"]
        if fx.macSourceActive {
            out.append("Cámara de la Mac: la máscara la calcula la Mac")
            return out
        }
        guard fx.source != .mac else { return out }
        if s.maskFps > 0 {
            out.append(String(format: "iPhone máscara %@: %.1f ms · %.0f/s · desfase %.0f ms · %.0f KB/s",
                              s.maskSize ?? "?", s.phoneMaskMs ?? 0, s.maskFps, s.maskOffsetMs ?? 0, s.kbps))
        } else {
            out.append(s.usingMacFallback ? "Sin máscara del iPhone: la calcula la Mac" : "iPhone: esperando la máscara…")
        }
        if fx.source == .phoneDepth {
            if s.depthFps > 0 {
                out.append(String(format: "Profundidad %@: %.1f ms · %.0f/s", s.depthSize ?? "?", s.phoneDepthMs ?? 0, s.depthFps))
            } else {
                out.append(s.note ?? "Profundidad: esperando… (lente «Principal»)")
            }
        } else if let n = s.note {
            out.append(n)
        }
        return out
    }
}
#endif

#if os(macOS)
/// "Imagen en imagen": the iPhone and a Mac camera at once, one of them in a corner window.
struct PipCard: View {
    @ObservedObject var client: PhoneClient

    private enum Main: String, CaseIterable, Hashable { case phone = "iPhone", mac = "Mac" }

    var body: some View {
        Card(title: "Imagen en imagen") {
            Toggle("Mostrar la otra fuente en una ventana", isOn: Binding(get: { client.pip.enabled }, set: { client.pip.enabled = $0 }))
            if client.macCamera == nil {
                Text("Abre una cámara de la Mac en la barra lateral («Usar») para combinarla con el iPhone.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if client.stream == nil {
                Text("Conecta el iPhone para verlo junto a la cámara de la Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Text("Principal")
                EqualSegments(options: Main.allCases, selection: Binding(
                    get: { client.mainIsMac ? .mac : .phone },
                    set: { client.setMain(mac: $0 == .mac) })) { $0.rawValue }
                    .disabled(client.macCamera == nil)
                Button { client.setMain(mac: !client.mainIsMac) } label: { Image(systemName: "arrow.left.arrow.right") }
                    .buttonStyle(.borderless)
                    .help("Intercambiar la principal y la ventana")
                    .disabled(client.macCamera == nil)
            }
            if client.pip.enabled {
                HStack(spacing: 10) {
                    Text("Esquina")
                    EqualSegments(options: PipCorner.allCases, selection: Binding(
                        get: { client.pip.corner }, set: { client.pip.corner = $0 })) { $0.symbol }
                }
                LabeledSlider(title: "Tamaño", value: Binding(get: { Float(client.pip.size) }, set: { client.pip.size = Double($0) }),
                              range: 0.15...0.5) { "\(Int(($0 * 100).rounded())) %" }
                Toggle("Esquinas redondeadas", isOn: Binding(get: { client.pip.rounded }, set: { client.pip.rounded = $0 }))
            }
        }
    }
}
#endif

#if os(macOS)
/// Scene buttons under the preview (fixed height: it never moves the video). ⌘1…⌘9 switch.
struct SceneBar: View {
    @ObservedObject var scenes: Scenes
    @ObservedObject var client: PhoneClient
    @State private var adding = false
    @State private var newName = ""

    var body: some View {
        HStack(spacing: 8) {
            Text("Escenas").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(scenes.scenes.enumerated()), id: \.element.id) { i, s in
                        sceneButton(s, index: i)
                    }
                    Button { newName = ""; adding = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("Guardar lo que se ve ahora como escena")
                        .popover(isPresented: $adding) { addPopover }
                }
                .padding(.vertical, 2)
            }
            if let m = scenes.message {
                Text(m).font(.caption).foregroundStyle(.orange).lineLimit(1).frame(maxWidth: 260, alignment: .trailing)
            }
            EqualSegments(options: SceneTransition.allCases, selection: $scenes.transition) { $0.rawValue }
                .frame(width: 150)
                .help("Cómo cambia la imagen entre escenas")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func sceneButton(_ s: SceneLayout, index i: Int) -> some View {
        let live = scenes.isLive(s)
        let button = Button { scenes.activate(s) } label: {
            HStack(spacing: 6) {
                Text(s.name).lineLimit(1)
                if i < 9 { Text("⌘\(i + 1)").font(.caption2.monospacedDigit()).foregroundStyle(live ? .white.opacity(0.8) : .secondary) }
            }
            .padding(.horizontal, 10).frame(height: 26)
            .foregroundStyle(live ? Color.white : Color.primary)
            .background(live ? Color.accentColor : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(s.name)
        .contextMenu {
            Button("Actualizar con lo que se ve ahora") { scenes.updateWithCurrent(s) }
            Button("Eliminar", role: .destructive) { scenes.delete(s) }
        }
        if i < 9 {
            button.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
        } else {
            button
        }
    }

    private var addPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Nueva escena con lo que se ve ahora").font(.headline)
            TextField("Nombre", text: $newName).textFieldStyle(.roundedBorder).frame(width: 220)
                .onSubmit { save() }
            HStack {
                Spacer()
                Button("Cancelar") { adding = false }
                Button("Guardar") { save() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
    }

    private func save() {
        scenes.saveCurrent(name: newName)
        adding = false
    }
}
#endif

#if os(macOS)
/// "Lienzo": fixed output size and how each source sits on it.
struct CanvasCard: View {
    @ObservedObject var client: PhoneClient

    var body: some View {
        Card(title: "Lienzo") {
            Picker("Tamaño", selection: Binding(get: { client.canvas.size }, set: { client.canvas.size = $0 })) {
                ForEach(CanvasSize.allCases) { Text(label($0)).tag($0) }
            }
            if client.canvas.size != .auto {
                EqualSegments(options: CanvasFit.allCases, selection: Binding(get: { client.canvas.fit }, set: { client.canvas.fit = $0 })) {
                    $0 == .blurred ? "Desenfocado" : $0.rawValue
                }
                Text("La grabación y la webcam virtual mantienen este tamaño al cambiar de escena.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Sigue a la fuente principal: el tamaño cambia entre el iPhone en vertical y la Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func label(_ s: CanvasSize) -> String {
        switch s {
        case .auto: return "Automático"
        case .landscape1080: return "1920×1080 horizontal"
        case .portrait1080: return "1080×1920 vertical"
        case .landscape720: return "1280×720 horizontal"
        }
    }
}
#endif

#if os(macOS)
/// "Audio de las grabaciones": iPhone microphone, a Mac microphone, or none; with a level meter.
struct AudioSourceCard: View {
    @ObservedObject var sources: AudioSources

    var body: some View {
        Card(title: "Audio de las grabaciones") {
            EqualSegments(options: AudioSourceKind.allCases, selection: $sources.source) { $0.rawValue }
            switch sources.source {
            case .phone:
                Text("El micrófono del iPhone (actívalo en Video → «Audio del micrófono del iPhone»).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .mac:
                Picker("Micrófono", selection: Binding(get: { sources.selected?.id ?? "" }, set: { sources.micID = $0 })) {
                    ForEach(sources.devices) { Text($0.name).tag($0.id) }
                }
                LevelMeter(sources: sources)
                Text("Se graba con la imagen en las grabaciones de la Mac. En Zoom o FaceTime elige el micrófono en esa app.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .none:
                Text("Las grabaciones de la Mac se guardan sin sonido.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let e = sources.error { Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// Input level bar, refreshed 10 times a second (fixed height).
private struct LevelMeter: View {
    let sources: AudioSources

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let db = sources.running ? sources.level : -160
            // -60 dB … 0 dB → 0 … 1
            let v = CGFloat(min(max((db + 60) / 60, 0), 1))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.1))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(v > 0.9 ? Color.red : v > 0.7 ? Color.yellow : Color.green)
                        .frame(width: g.size.width * v)
                }
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Nivel del micrófono")
    }
}
#endif
