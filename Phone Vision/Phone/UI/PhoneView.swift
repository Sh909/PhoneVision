#if os(iOS)
import SwiftUI
import AVFoundation

struct PhoneRootView: View {
    @StateObject private var server = PhoneServer()
    @State private var cameraAuth = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var showPreview = false
    @State private var blackout = false
    @State private var editingName = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if let p = server.state.pairing { pairingSection(p) }
                if cameraAuth != .authorized && !PhoneServer.simulator { permissionSection }
                if showPreview && server.state.stream != nil && !server.testPattern {
                    Section { CameraPreview(session: server.camera.session).frame(height: 240).listRowInsets(EdgeInsets()) }
                }
                connectionSection
                optionsSection
                trustedSection
                identitySection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("PhoneVision")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { blackout = true } label: { Image(systemName: "moon.fill") }
                        .accessibilityLabel("Pantalla negra")
                        .accessibilityHint("Oscurece la pantalla para ahorrar batería; la cámara sigue transmitiendo")
                }
            }
        }
        .overlay {
            if blackout {
                Color.black.ignoresSafeArea()
                    .overlay(alignment: .bottom) {
                        Text("Toca para volver").font(.footnote).foregroundStyle(.gray.opacity(0.4)).padding(.bottom, 40)
                    }
                    .onTapGesture { blackout = false }
                    .statusBarHidden()
            }
        }
        .task {
            server.start()
            editingName = server.deviceName
            await requestPermissions()
        }
        .onChange(of: phase) { _, p in
            if p == .active { cameraAuth = AVCaptureDevice.authorizationStatus(for: .video) }
        }
    }

    private func requestPermissions() async {
        if cameraAuth == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuth = AVCaptureDevice.authorizationStatus(for: .video)
        }
        if micAuth == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
        }
    }

    // MARK: Sections

    private var statusSection: some View {
        Section {
            HStack(spacing: 14) {
                IconTile(symbol: statusSymbol, color: statusColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle).font(.headline)
                    Text(statusSubtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            if let s = server.state.stream {
                LabeledContent("Video", value: "\(s.width)×\(s.height) @ \(s.fps) · \(s.codec == .h264 ? "H.264" : "H.265")")
                LabeledContent("Codificador", value: String(format: "%.0f fps · %.1f Mbps", server.state.encoderFps,
                                                            Double(server.state.bitrateBps) / 1_000_000))
                if server.state.droppedFrames > 0 { LabeledContent("Descartados", value: "\(server.state.droppedFrames)") }
                LabeledContent("Micrófono", value: server.state.audioOn ? String(localized: "Enviando a la Mac") : String(localized: "Apagado"))
                LabeledContent("Temperatura", value: DeviceThermal.label())
            }
            if server.state.stream != nil {
                Button { blackout = true } label: {
                    Label("Pantalla negra (ahorra batería)", systemImage: "moon.fill")
                }
            }
            if server.state.peerName != nil {
                Button("Desconectar", role: .destructive) { server.disconnect() }
            }
            if let n = server.state.notice { Label(n, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary) }
            if let e = server.state.lastError {
                Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                    .onTapGesture { server.clearError() }
            }
        } footer: {
            if server.state.stream != nil {
                Text("Mantén PhoneVision abierta: iOS pausa la cámara cuando la app pasa a segundo plano.")
            }
        }
    }

    private var statusTitle: String {
        if let peer = server.state.peerName {
            return server.state.stream != nil ? String(localized: "Transmitiendo a \(peer)") : String(localized: "Conectado a \(peer)")
        }
        return String(localized: "Esperando conexión")
    }

    private var statusSubtitle: String {
        if let t = server.state.peerTransport { return String(localized: "Por \(t)") }
        var ways: [String] = []
        if server.state.usbListening { ways.append(String(localized: "cable USB")) }
        if server.state.wifiListening { ways.append("Wi-Fi") }
        return ways.isEmpty ? String(localized: "Sin conexiones activas") : String(localized: "Abre PhoneVision en la Mac (\(ways.joined(separator: String(localized: " o "))))")
    }

    private var statusSymbol: String {
        server.state.stream != nil ? "video.fill" : (server.state.peerName != nil ? "link" : "antenna.radiowaves.left.and.right")
    }

    private var statusColor: Color {
        server.state.stream != nil ? .red : (server.state.peerName != nil ? .green : .blue)
    }

    private func pairingSection(_ p: PairingPrompt) -> some View {
        Section {
            VStack(spacing: 10) {
                Text("«\(p.desktopName)» quiere conectarse").font(.headline)
                Text(p.pin.prefix(3) + " " + p.pin.suffix(3))
                    .font(.system(size: 46, weight: .semibold, design: .monospaced))
                    .kerning(2)
                    .accessibilityLabel("PIN \(p.pin.map(String.init).joined(separator: " "))")
                Text("Escribe este PIN en la Mac").font(.subheadline).foregroundStyle(.secondary)
                Button("Rechazar", role: .destructive) { server.rejectPairing() }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } header: { Text("Emparejamiento") }
    }

    private var permissionSection: some View {
        Section {
            Label("PhoneVision necesita acceso a la cámara", systemImage: "camera.fill").foregroundStyle(.orange)
            Button("Abrir Ajustes") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        }
    }

    private var connectionSection: some View {
        Section {
            HStack {
                IconTile(symbol: "cable.connector", color: .gray)
                VStack(alignment: .leading) {
                    Text("Cable USB")
                    Text(server.state.peerTransport == "USB" ? "En uso"
                         : server.state.usbListening ? "Listo: conecta el iPhone a la Mac" : "No disponible")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $server.wifiEnabled) {
                HStack {
                    IconTile(symbol: "wifi", color: .blue)
                    VStack(alignment: .leading) {
                        Text("Permitir conexiones por Wi-Fi")
                        if server.wifiEnabled {
                            Text(wifiDetail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: { Text("Conexión") } footer: {
            Text("Por Wi-Fi la conexión va cifrada (TLS) y la primera vez se empareja con un PIN.")
        }
    }

    private var wifiDetail: String {
        if let e = server.state.wifiError { return e }
        if !server.state.wifiListening { return String(localized: "Iniciando…") }
        // 169.254.x.x is a link-local address (the cable, not the Wi-Fi network): not useful here.
        let ips = server.state.addresses.filter { !$0.hasPrefix("169.254.") }.map { "\($0):\(WireProtocol.wifiPort)" }
        return ips.isEmpty ? String(localized: "Sin red Wi-Fi") : ips.joined(separator: ", ")
    }

    private var optionsSection: some View {
        Section("Opciones") {
            Toggle("Vista previa local", isOn: $showPreview)
            Toggle("Protección térmica", isOn: $server.thermalProtection)
            Toggle("Patrón de prueba (sin cámara)", isOn: $server.testPattern)
            HStack {
                Text("Nombre")
                TextField("iPhone", text: $editingName)
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
                    .onSubmit {
                        let n = editingName.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty, n != server.deviceName else { return }
                        server.deviceName = n
                        server.republishName()
                    }
            }
            // iOS keeps a language per app (it appears once the app has more than one).
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                LabeledContent("Idioma") {
                    HStack(spacing: 4) {
                        Text(Locale.current.localizedString(forLanguageCode: Bundle.main.preferredLocalizations.first ?? "es")?.capitalized ?? "")
                        Image(systemName: "arrow.up.forward.app")
                    }
                }
            }
            .accessibilityHint("Abre los Ajustes del iPhone para elegir el idioma de PhoneVision")
        }
    }

    private var trustedSection: some View {
        Section {
            if server.state.trusted.isEmpty {
                Text("Ninguna todavía").foregroundStyle(.secondary)
            }
            ForEach(server.state.trusted) { d in
                HStack {
                    IconTile(symbol: "desktopcomputer", color: .indigo)
                    VStack(alignment: .leading) {
                        Text(d.name)
                        Text(d.pairedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Olvidar", role: .destructive) { server.forget(d) }.buttonStyle(.borderless)
                }
            }
        } header: { Text("Mac emparejadas") }
    }

    private var identitySection: some View {
        Section {
            LabeledContent("Huella", value: Fingerprint.display(server.state.fingerprint))
                .font(.system(.body, design: .monospaced))
            Button("Restablecer identidad", role: .destructive) { server.resetIdentity() }
        } header: { Text("Identidad") } footer: {
            Text("Restablecerla obliga a emparejar de nuevo todas las Mac.")
        }
    }
}

/// Coloured rounded tile with an SF Symbol (iOS Settings style).
struct IconTile: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Local preview of the capture session.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        if let c = v.previewLayer.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
#endif
