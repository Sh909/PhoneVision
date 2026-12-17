#if os(macOS)
import SwiftUI
import AppKit

// MARK: - Ajustes › General

struct GeneralSettings: View {
    @ObservedObject private var model = DesktopModel.shared
    @ObservedObject private var live = DesktopModel.shared.live
    @AppStorage("pv.ui.settingsTab") private var tab: SettingsTab = .general
    @State private var language = AppLanguage.chosen
    /// What this run of the app was opened with: macOS applies the language at launch.
    private static let atLaunch = AppLanguage.chosen

    private var busy: Bool { model.client.capture.pcRecording != nil || live.isLive }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Card(title: "Idioma") {
                Picker("Idioma de la app", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.name).tag($0) }
                }
                .onChange(of: language) { _, v in AppLanguage.chosen = v }
                Text("«Automático» usa el idioma de la Mac (Ajustes del Sistema › General › Idioma y región). Si no es ninguno de los de PhoneVision, se usa el primero de tu lista que lo sea.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if language != Self.atLaunch {
                    HStack {
                        Label("Se aplica al volver a abrir PhoneVision", systemImage: "circle.fill")
                            .font(.caption).foregroundStyle(.orange).labelStyle(DotLabelStyle())
                        Spacer()
                        Button("Reiniciar ahora") { Self.relaunch() }
                            .disabled(busy)
                            .help(busy ? "Termina la grabación o la emisión antes de reiniciar" : "Cierra PhoneVision y la vuelve a abrir en el idioma elegido")
                    }
                }
                Divider()
                Label {
                    Text("La app del iPhone usa el idioma del iPhone. Para cambiar solo el de PhoneVision: Ajustes del iPhone › Apps › PhoneVision › Idioma.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "iphone").foregroundStyle(.secondary)
                }
            }
            Card(title: "Ayuda") {
                Text("Una guía con imágenes de cada parte de PhoneVision: conectar el iPhone, fuentes, composición, audio, grabar y emitir.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button {
                    tab = .guide
                } label: {
                    Label("Abrir la guía", systemImage: "book")
                }
                .buttonStyle(.borderedProminent)
                Text("También en el menú Ayuda (⌘?).").font(.caption).foregroundStyle(.secondary)
            }
            Card(title: "Acerca de") {
                Text("PhoneVision \(Self.version)")
                Text("Convierte el iPhone en la cámara de la Mac: vista previa, grabación, webcam virtual y emisión en directo.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// Quits and opens the app again (the language is read at launch). A small detached shell
    /// waits for this process to end, so the iPhone is free when the new one connects.
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        try? p.run()
        NSApp.terminate(nil)
    }
}

// MARK: - Settings › Guide

/// One topic of the guide: a picture of that part of the app with numbered marks, and what
/// each number does. The pictures are screenshots in the app's language
/// (`guide-<name>-<lang>.jpg`); the marks are drawn on top, so they stay sharp.
private struct GuideTopic: Identifiable, Hashable {
    let id: String
    let title: LocalizedStringKey
    let symbol: String
    let image: String?
    /// A second, unmarked picture beside the first (the iPhone's screen), numbered 1.
    var side: String? = nil
    /// Where each numbered mark goes, as fractions of the picture's width and height; nil for a
    /// step that has no place in the picture.
    let marks: [CGPoint?]
    let intro: LocalizedStringKey
    let steps: [LocalizedStringKey]
    var tips: [LocalizedStringKey] = []

    static func == (a: GuideTopic, b: GuideTopic) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct GuideView: View {
    @State private var selection = "connect"

    var body: some View {
        HStack(spacing: 0) {
            List(Self.topics, selection: $selection) { t in
                Label(t.title, systemImage: t.symbol).tag(t.id)
            }
            .listStyle(.sidebar)
            .frame(width: 230)
            Divider()
            if let t = Self.topics.first(where: { $0.id == selection }) {
                ScrollView {
                    GuidePage(topic: t).padding(24)
                }
                .id(t.id)
            }
        }
    }

    private static let topics: [GuideTopic] = [
        GuideTopic(
            id: "connect", title: "Conectar el iPhone", symbol: "iphone.gen3.radiowaves.left.and.right",
            image: "connect", side: "iphone", marks: [nil, CGPoint(x: 0.36, y: 0.40), CGPoint(x: 0.50, y: 0.61), CGPoint(x: 0.57, y: 0.046)],
            intro: "Abre PhoneVision en el iPhone y en la Mac. La Mac encuentra el iPhone sola.",
            steps: [
                "En el iPhone, PhoneVision muestra su nombre y cómo puede conectarse (cable o Wi-Fi). Déjala abierta.",
                "Por cable: aparece en «Por cable». Es lo más estable y con menos retraso. Pulsa «Conectar».",
                "Por Wi-Fi: aparece en «iPhone en la red». La primera vez, escribe en la Mac el PIN de 6 dígitos que muestra el iPhone. Después se conecta solo.",
                "Sin iPhone también puedes trabajar con las cámaras de la Mac («Cámaras de la Mac» › «Usar»).",
            ],
            tips: ["Si no aparece, comprueba que los dos están en la misma red Wi-Fi o usa el cable."]),
        GuideTopic(
            id: "window", title: "La ventana", symbol: "macwindow",
            image: "window", marks: [CGPoint(x: 0.10, y: 0.78), CGPoint(x: 0.46, y: 0.50), CGPoint(x: 0.31, y: 0.113), CGPoint(x: 0.20, y: 0.972), CGPoint(x: 0.555, y: 0.032), CGPoint(x: 0.87, y: 0.34)],
            intro: "Todo está en una sola ventana: a la izquierda de dónde viene la imagen, en el centro lo que sale y a la derecha los controles.",
            steps: [
                "Barra lateral: el iPhone y las cámaras. El engranaje de arriba abre los Ajustes y esta guía.",
                "Vista previa: lo que se graba y se emite. Haz clic en la imagen para enfocar y medir la luz en ese punto.",
                "Indicador: fotogramas por segundo y retraso. Verde = fluido; naranja = lento. Haz clic para ver los detalles.",
                "Escenas: cambia lo que sale (⌘1…⌘9) con «Corte» o «Fundido». «+» guarda lo que ves como escena nueva.",
                "Barra de herramientas: foto, girar, grabar, directo, webcam virtual, modo estudio, perfil, micrófono y mostrar u ocultar el panel.",
                "Panel de controles, en cuatro pestañas: Fuentes, Composición, Audio y Salidas.",
            ]),
        GuideTopic(
            id: "sources", title: "Fuentes", symbol: "camera",
            image: "sources", marks: [CGPoint(x: 0.035, y: 0.103), CGPoint(x: 0.035, y: 0.22), CGPoint(x: 0.43, y: 0.07)],
            intro: "Lo que aparece en la imagen: la cámara del iPhone, la pantalla de la Mac, imágenes y textos.",
            steps: [
                "Elige qué quieres ajustar: iPhone, Pantalla, Imagen o Texto.",
                "iPhone: lente, zoom, enfoque, exposición y balance de blancos, como en una cámara profesional.",
                "Pantalla: comparte una pantalla, una ventana o una app, con tu cámara en un recuadro encima. Imagen y Texto: logos, GIF, títulos y rótulos que puedes arrastrar en la vista previa.",
            ]),
        GuideTopic(
            id: "composition", title: "Composición", symbol: "square.on.square",
            image: "composition", marks: [CGPoint(x: 0.035, y: 0.15), CGPoint(x: 0.035, y: 0.32), CGPoint(x: 0.035, y: 0.48), CGPoint(x: 0.035, y: 0.74)],
            intro: "Cómo se ve la imagen final.",
            steps: [
                "Lienzo: un tamaño fijo (por ejemplo 1920×1080) para que la grabación no cambie de tamaño entre escenas.",
                "Imagen en imagen: otra fuente en un recuadro que puedes mover y redimensionar en la vista previa.",
                "Fondo: desenfoca o cambia lo que hay detrás de ti, sin pantalla verde. «Máscara» elige quién recorta a la persona.",
                "Encuadre: guías de proporción, cuadrícula, nivel y espejo. Solo se ven en la vista previa.",
            ]),
        GuideTopic(
            id: "audio", title: "Audio", symbol: "waveform",
            image: "audio", marks: [CGPoint(x: 0.035, y: 0.147), CGPoint(x: 0.035, y: 0.545), CGPoint(x: 0.035, y: 0.71)],
            intro: "Lo que se oye en las grabaciones, el directo y el micrófono virtual.",
            steps: [
                "Mezclador: volumen, silencio y nivel de cada fuente. «Salida» es exactamente lo que se graba.",
                "Audio de las grabaciones: el micrófono del iPhone, el de la Mac o ninguno.",
                "Micrófono del iPhone: actívalo con «Enviar el audio del iPhone». Más abajo: audio de la pantalla, filtros de voz y micrófono virtual.",
            ],
            tips: ["Si una grabación sale sin sonido, revisa que el medidor de «Salida» se mueva al hablar."]),
        GuideTopic(
            id: "outputs", title: "Salidas", symbol: "record.circle",
            image: "outputs", marks: [CGPoint(x: 0.035, y: 0.155), CGPoint(x: 0.035, y: 0.31), CGPoint(x: 0.035, y: 0.60), CGPoint(x: 0.035, y: 0.71), CGPoint(x: 0.035, y: 0.96)],
            intro: "Adónde va la imagen: archivos, fotos, otras apps y plataformas de directo.",
            steps: [
                "Grabar en la Mac (⌘R): guarda un video en la carpeta elegida en Ajustes › Archivos.",
                "Grabar en el iPhone: máxima calidad (hasta 4K). Luego pásalo a la Mac en «Transferencias».",
                "Repetición instantánea: guarda los últimos segundos cuando pasa algo que quieres conservar (⌃⌥⌘S).",
                "Foto: a resolución completa, con temporizador y ráfaga (⌘P).",
                "Webcam virtual y Directo: usa PhoneVision como cámara en FaceTime, Zoom u OBS, o emite a YouTube o Twitch.",
            ],
            tips: ["La webcam virtual se instala una vez; macOS pide aprobarla en Ajustes del Sistema."]),
        GuideTopic(
            id: "settings", title: "Ajustes y atajos", symbol: "gearshape",
            image: "settings", marks: [CGPoint(x: 0.22, y: 0.055), CGPoint(x: 0.345, y: 0.055), CGPoint(x: 0.465, y: 0.055), CGPoint(x: 0.585, y: 0.055)],
            intro: "Lo que se elige una vez. Se abre con el engranaje de la barra lateral o con ⌘,.",
            steps: [
                "General: idioma de la app y esta guía.",
                "Transmisión: calidad que envía el iPhone (resolución, fotogramas, códec y bitrate).",
                "Archivos: carpetas de fotos y videos.",
                "Atajos: teclas que funcionan aunque PhoneVision esté detrás de otra app, por ejemplo mientras presentas.",
            ]),
        GuideTopic(
            id: "help", title: "Si algo no funciona", symbol: "questionmark.circle",
            image: nil, marks: [],
            intro: "Soluciones a los problemas más comunes.",
            steps: [
                "**No aparece el iPhone:** abre PhoneVision en el iPhone y déjala en primer plano. Por Wi-Fi, los dos deben estar en la misma red; si no, usa el cable.",
                "**La imagen va lenta o a saltos:** usa el cable, o baja a 720p o a 30 fps en Ajustes › Transmisión.",
                "**La grabación no tiene sonido:** en Audio, elige el micrófono en «Audio de las grabaciones» y activa «Enviar el audio del iPhone».",
                "**Otra app no ve la webcam virtual:** actívala en Salidas y vuelve a abrir esa app.",
                "**El iPhone se calienta:** PhoneVision baja la calidad solo. En el iPhone, «Pantalla negra» ahorra batería y calor.",
                "**Pide permisos otra vez:** macOS los guarda en Ajustes del Sistema › Privacidad y seguridad (Cámara, Micrófono, Grabación de pantalla).",
            ]),
    ]
}

private struct GuidePage: View {
    let topic: GuideTopic

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(topic.title).font(.title.weight(.semibold))
            Text(topic.intro).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let name = topic.image, let (img, lang) = GuideImages.image(name) {
                HStack(alignment: .top, spacing: 20) {
                    if let side = topic.side, let (s, _) = GuideImages.image(side) {
                        picture(s, marks: [], height: 420)
                            .overlay(alignment: .topLeading) { GuideMark(number: 1).padding(8) }
                    }
                    // Wide pictures (the window) use the page width; tall ones (the side panel)
                    // keep a readable height.
                    picture(img, marks: GuideImages.marks(topic.marks, image: name, lang: lang),
                            height: img.size.width > img.size.height * 1.2 ? nil : 480)
                }
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(topic.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if topic.image == nil {
                            Image(systemName: "checkmark.circle").foregroundStyle(.tint)
                        } else {
                            GuideMark(number: i + 1)
                        }
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            ForEach(Array(topic.tips.enumerated()), id: \.offset) { _, tip in
                Label {
                    Text(tip).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lightbulb").foregroundStyle(.yellow)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension GuidePage {
    func picture(_ img: NSImage, marks: [CGPoint?], height: CGFloat?) -> some View {
        Image(nsImage: img)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .overlay {
                GeometryReader { g in
                    ForEach(Array(marks.enumerated()), id: \.offset) { i, p in
                        if let p {
                            GuideMark(number: i + 1)
                                .position(x: p.x * g.size.width, y: p.y * g.size.height)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.15)))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .frame(maxHeight: height)
    }
}

/// A numbered circle: on the picture and before the matching step.
private struct GuideMark: View {
    let number: Int
    var body: some View {
        Text(verbatim: "\(number)")
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(Circle().fill(Color.accentColor))
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.35), radius: 2)
    }
}

enum GuideImages {
    /// The window screenshots are 1280 points wide. Their marks are placed for a 250-point
    /// sidebar; in languages with a wider sidebar (longer toolbar labels) the preview and the
    /// scene bar start further right, so marks between the sidebar and the panel move with them.
    static func windowMark(_ p: CGPoint) -> CGPoint {
        let window: CGFloat = 1280
        let s0 = 250 / window, s1 = DesktopRootView.sidebarMinWidth / window  // the sidebar opens at its minimum
        let right = 1 - DesktopRootView.inspectorWidth / window
        guard s1 != s0, p.x > s0 - 0.01, p.x < right, p.y > 0.08 else { return p }
        return CGPoint(x: s1 + (p.x - s0) * (right - s1) / (right - s0), y: p.y)
    }

    /// The screenshot in the language the app is showing; languages without their own
    /// screenshots use the English ones (Spanish as a last resort).
    /// Returns the picture and the language it was taken in.
    static func image(_ name: String) -> (NSImage, String)? {
        for lang in [AppLanguage.current.rawValue, "en", "es"] {
            if let url = Bundle.main.url(forResource: "guide-\(name)-\(lang)", withExtension: "jpg"),
               let img = NSImage(contentsOf: url) { return (img, lang) }
        }
        return nil
    }

    /// The topic's marks for the picture taken in `lang`. The tabs of the Settings window
    /// move with the length of their labels, so each mark goes next to its tab's icon
    /// (`settingsTabs`, measured from the pictures by Tests/GuideShots/gentabs.sh); the same
    /// for the section titles of "connect" (`connectMarks`).
    static func marks(_ marks: [CGPoint?], image: String, lang: String) -> [CGPoint?] {
        switch image {
        case "window":
            return marks.map { $0.map(windowMark) }
        case "settings":
            guard let tabs = settingsTabs[lang] else { return marks }
            return marks.enumerated().map { i, p in
                p.map { i < tabs.count ? CGPoint(x: tabs[i] - 0.045, y: $0.y) : $0 }
            }
        case "connect":
            // Marks 2…4 go just after their section titles, whose length depends on the language.
            guard let xs = connectMarks[lang] else { return marks }
            return marks.enumerated().map { i, p in
                p.map { i >= 1 && i - 1 < xs.count ? CGPoint(x: xs[i - 1], y: $0.y) : $0 }
            }
        default:
            return marks
        }
    }
}
#endif
