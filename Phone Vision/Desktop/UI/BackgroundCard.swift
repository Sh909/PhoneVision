#if os(macOS)
import SwiftUI
import AppKit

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
                    Text(fx.imageURL?.lastPathComponent ?? String(localized: "Sin imagen"))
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
                    Text("Ver")
                    EqualSegments(options: BackgroundView.allCases, selection: $fx.view) { $0.rawValue }
                }
                ProcessingTime(fx: fx)
            }
            // Also with «Normal»: the presenter cut-out uses the same mask source.
            // Label above: four choices need the whole width to be read in full.
            VStack(alignment: .leading, spacing: 4) {
                Text("Máscara (quién recorta a la persona)")
                EqualSegments(options: MaskSource.allCases, selection: $fx.source) { $0.label }
                    .help("Mac: la calcula esta Mac. iPhone: la calcula el iPhone (menos trabajo aquí). Profundidad: el iPhone con su cámara doble (lente «Principal»). Croma: fondo verde o azul.")
            }
            if fx.source == .chroma { chromaControls }
        }
    }

    private func float(_ b: Binding<Double>) -> Binding<Float> {
        Binding(get: { Float(b.wrappedValue) }, set: { b.wrappedValue = Double($0) })
    }

    // MARK: Chroma key

    private enum KeyPreset: String, CaseIterable, Hashable { case green = "Verde", blue = "Azul", other = "Otro" }

    @ViewBuilder
    private var chromaControls: some View {
        HStack(spacing: 8) {
            Text("Color del fondo")
            EqualSegments(options: KeyPreset.allCases, selection: Binding(
                get: { fx.chroma.color == ChromaSettings.green ? .green : fx.chroma.color == ChromaSettings.blue ? .blue : .other },
                set: { p in
                    switch p {
                    case .green: fx.chroma.color = ChromaSettings.green
                    case .blue: fx.chroma.color = ChromaSettings.blue
                    case .other: break
                    }
                })) { $0.rawValue }
        }
        HStack(spacing: 8) {
            ColorPicker("Color exacto", selection: Binding(
                get: { let c = fx.chroma.color + [0, 0, 0]; return Color(.sRGB, red: c[0], green: c[1], blue: c[2]) },
                set: { setKey(NSColor($0)) }), supportsOpacity: false)
            Spacer()
            Button {
                NSColorSampler().show { picked in if let picked { setKey(picked) } }
            } label: {
                Label("Tomar de la imagen", systemImage: "eyedropper")
            }
            .help("Haz clic en el fondo de la vista previa para usar su color exacto")
        }
        LabeledSlider(title: "Similitud", value: float($fx.chroma.similarity), range: 0...1) { "\(Int(($0 * 100).rounded())) %" }
        LabeledSlider(title: "Suavidad", value: float($fx.chroma.smoothness), range: 0...1) { "\(Int(($0 * 100).rounded())) %" }
        LabeledSlider(title: "Quitar reflejo", value: float($fx.chroma.spill), range: 0...1) { "\(Int(($0 * 100).rounded())) %" }
        Text("Ajusta con «Ver: Máscara»: el fondo debe quedar negro y tú, blanco. Sube «Similitud» si quedan manchas del fondo; bájala si desaparecen partes de ti. También recorta al presentador sobre la pantalla.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func setKey(_ ns: NSColor) {
        guard let c = ns.usingColorSpace(.sRGB) else { return }
        fx.chroma.color = [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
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
                    Text(title(o).loc)
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(o).loc)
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
        guard fx.active else { return [String(localized: "Elige una imagen para activar el efecto.")] }
        let s = fx.processor.stats
        var out = [s.macMs.map { String(format: String(localized: "Mac: %.1f ms por fotograma"), $0) } ?? String(localized: "Esperando video…")]
        if fx.source == .chroma {
            out.append(String(localized: "Croma: la máscara sale del color del fondo"))
            return out
        }
        if fx.macSourceActive {
            out.append(String(localized: "Cámara de la Mac: la máscara la calcula la Mac"))
            return out
        }
        guard fx.source != .mac else { return out }
        if s.maskFps > 0 {
            out.append(String(format: String(localized: "iPhone máscara %@: %.1f ms · %.0f/s · desfase %.0f ms · %.0f KB/s"),
                              s.maskSize ?? "?", s.phoneMaskMs ?? 0, s.maskFps, s.maskOffsetMs ?? 0, s.kbps))
        } else {
            out.append(s.usingMacFallback ? String(localized: "Sin máscara del iPhone: la calcula la Mac") : String(localized: "iPhone: esperando la máscara…"))
        }
        if fx.source == .phoneDepth {
            if s.depthFps > 0 {
                out.append(String(format: String(localized: "Profundidad %@: %.1f ms · %.0f/s"), s.depthSize ?? "?", s.phoneDepthMs ?? 0, s.depthFps))
            } else {
                out.append(s.note ?? String(localized: "Profundidad: esperando… (lente «Principal»)"))
            }
        } else if let n = s.note {
            out.append(n)
        }
        return out
    }
}
#endif

#if os(macOS)
/// "Imagen en imagen": one source as the main picture and another one in a window over it
/// (iPhone, Mac camera or screen).
struct PipCard: View {
    @ObservedObject var client: PhoneClient
    var title = String(localized: "Imagen en imagen")

    var body: some View {
        Card(title: title) {
            Toggle("Mostrar otra fuente en un recuadro", isOn: Binding(get: { client.pip.enabled }, set: { client.pip.enabled = $0 }))
            HStack(spacing: 10) {
                Text("Principal")
                EqualSegments(options: SourceKind.allCases, selection: Binding(
                    get: { client.mainSource }, set: { show($0) })) { $0.label }
            }
            if client.pip.enabled {
                HStack(spacing: 10) {
                    Text("Recuadro")
                    let others = SourceKind.allCases.filter { $0 != client.mainSource }
                    EqualSegments(options: others, selection: Binding(
                        get: { client.overlaySource ?? others[0] },
                        set: { k in
                            var p = client.pip
                            p.source = k
                            client.pip = p
                            open(k, makeMain: false)
                        })) { $0.label }
                    Button { swap() } label: { Image(systemName: "arrow.left.arrow.right") }
                        .buttonStyle(.borderless)
                        .help("Intercambiar la principal y el recuadro")
                }
                if let o = client.overlaySource, !client.isAvailable(o) {
                    if o == .phone {
                        Text("Conecta el iPhone para verlo en el recuadro.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button(o == .mac ? "Abrir la cámara de la Mac" : "Empezar la captura de pantalla") { open(o, makeMain: false) }
                    }
                }
                HStack(spacing: 10) {
                    Text("Esquina")
                    EqualSegments(options: PipCorner.allCases, selection: Binding(
                        get: { client.pip.corner },
                        set: { c in var p = client.pip; p.corner = c; p.x = nil; p.y = nil; client.pip = p })) { $0.symbol }
                }
                HStack(spacing: 10) {
                    Text("Tamaño")
                    EqualSegments(options: [0.2, 0.3, 0.45], selection: Binding(
                        get: { [0.2, 0.3, 0.45].min(by: { abs($0 - client.pip.size) < abs($1 - client.pip.size) })! },
                        set: { client.pip.size = $0 })) { $0 == 0.2 ? "Pequeño" : $0 == 0.3 ? "Mediano" : "Grande" }
                }
                LabeledSlider(title: "", value: Binding(get: { Float(client.pip.size) }, set: { client.pip.size = Double($0) }),
                              range: Float(PipSettings.sizeRange.lowerBound)...Float(PipSettings.sizeRange.upperBound)) { "\(Int(($0 * 100).rounded())) %" }
                Text("También puedes mover el recuadro arrastrándolo en la vista previa, y cambiar su tamaño desde una esquina.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if client.overlaySource?.isCamera == true {
                    Toggle("Recortar a la persona (sin fondo)", isOn: Binding(get: { client.pip.cutout }, set: { client.pip.cutout = $0 }))
                        .help("Solo tu figura encima de la imagen, sin recuadro ni fondo, como un presentador")
                }
                if !(client.pip.cutout && client.overlaySource?.isCamera == true) {
                    HStack(spacing: 10) {
                        Text("Forma")
                        EqualSegments(options: PipShape.allCases, selection: Binding(
                            get: { client.pip.shape }, set: { client.pip.shape = $0 })) { $0.rawValue }
                    }
                    HStack {
                        Toggle("Borde", isOn: Binding(get: { client.pip.border }, set: { client.pip.border = $0 }))
                        Spacer()
                        ColorPicker("Color del borde", selection: borderColor, supportsOpacity: false)
                            .labelsHidden()
                            .disabled(!client.pip.border)
                    }
                }
                Toggle("Sombra", isOn: Binding(get: { client.pip.shadow }, set: { client.pip.shadow = $0 }))
            }
        }
    }

    private var borderColor: Binding<Color> {
        Binding(
            get: {
                let c = client.pip.borderColor + [1, 1, 1]
                return Color(.sRGB, red: c[0], green: c[1], blue: c[2])
            },
            set: { color in
                guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
                client.pip.borderColor = [Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent)]
            })
    }

    /// Shows `k` as the main picture, opening the Mac camera or the screen capture if needed.
    private func show(_ k: SourceKind) {
        if client.isAvailable(k) || k == .phone { client.setMain(k) } else { open(k, makeMain: true) }
    }

    private func open(_ k: SourceKind, makeMain: Bool) {
        guard !client.isAvailable(k) else { return }
        switch k {
        case .phone: break
        case .mac: DesktopModel.shared.macCameras.openDefault(makeMain: makeMain)
        case .screen: Task { await DesktopModel.shared.screenSource.ensureRunning(makeMain: makeMain) }
        }
    }

    private func swap() {
        guard let o = client.overlaySource else { return }
        let main = client.mainSource
        var p = client.pip
        p.source = main
        client.pip = p
        show(o)
    }
}
#endif

#if os(macOS)
/// Scene buttons under the preview (fixed height: it never moves the video). ⌘1…⌘9 switch.
struct SceneBar: View {
    @ObservedObject var scenes: Scenes
    @ObservedObject var client: PhoneClient
    /// In studio mode a click puts the scene in the preview (on air: red, preview: blue).
    @ObservedObject var studio: StudioMode
    @State private var adding = false
    @State private var newName = ""

    var body: some View {
        HStack(spacing: 8) {
            Text("Escenas").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            // More scenes than fit: a thin scroll bar says so, and "+" stays in view (it used to
            // scroll away behind the last scene).
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 6) {
                    ForEach(Array(scenes.scenes.enumerated()), id: \.element.id) { i, s in
                        sceneButton(s, index: i)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.visible, axes: .horizontal)
            // The last scene fades out at the edge when more follow (macOS hides scroll bars
            // until you scroll, so a cut-off button alone did not say "there is more").
            .mask(HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
            })
            Button { newName = ""; adding = true } label: { Label("Nueva escena", systemImage: "plus").labelStyle(.iconOnly) }
                .buttonStyle(.bordered)
                .help("Guardar lo que se ve ahora como escena nueva")
                .popover(isPresented: $adding) { addPopover }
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
        let preview = studio.enabled && studio.previewID == s.id
        let filled = live || preview
        let fill: Color = studio.enabled ? (live ? .red : Color.accentColor) : Color.accentColor
        let button = Button { studio.enabled ? studio.setPreview(s) : scenes.activate(s) } label: {
            HStack(spacing: 6) {
                Text(s.name.loc).lineLimit(1)
                if i < 9 { Text("⌘\(i + 1)").font(.caption2.monospacedDigit()).foregroundStyle(filled ? .white.opacity(0.8) : .secondary) }
            }
            .padding(.horizontal, 10).frame(height: 26)
            .foregroundStyle(filled ? Color.white : Color.primary)
            .background(filled ? fill : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.accentColor, lineWidth: live && preview ? 2 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(s.name.loc)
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
        case .auto: return String(localized: "Automático")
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
                Text("El micrófono del iPhone (enciéndelo abajo, en «Micrófono del iPhone»).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .mac:
                Picker("Micrófono", selection: Binding(get: { sources.selected?.id ?? "" }, set: { sources.micID = $0 })) {
                    ForEach(sources.devices) { Text($0.name).tag($0.id) }
                }
                LevelMeter(sources: sources)
                Text("Se graba con la imagen en las grabaciones de la Mac. En Zoom o FaceTime elige el micrófono en esa app.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .none:
                Text(sources.screenAudioActive ? "Las grabaciones llevan solo el audio de la pantalla (abajo, «Audio de la pantalla»)." : "Las grabaciones de la Mac se guardan sin sonido.")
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
