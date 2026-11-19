#if os(macOS)
import SwiftUI
import AppKit

/// Install / status / on-off of the "PhoneVision Camera" virtual webcam.
struct VirtualCameraCard: View {
    @ObservedObject var vcam: VirtualCameraController

    var body: some View {
        Card(title: "Webcam virtual") {
            switch vcam.install {
            case .installed:
                Toggle("Enviar el video a «PhoneVision Camera»", isOn: $vcam.enabled)
                if vcam.enabled {
                    Label(vcam.connected ? "Activa: elígela como cámara en Zoom, FaceTime, Meet u OBS"
                                         : "Conectando con la cámara virtual…",
                          systemImage: vcam.connected ? "checkmark.circle.fill" : "hourglass")
                        .font(.callout).foregroundStyle(vcam.connected ? .green : .secondary)
                }
                Text("Sin teléfono conectado muestra «Sin señal». Resolución 1080p o 720p (la elige la otra app).")
                    .font(.caption).foregroundStyle(.secondary)
            case .needsApproval:
                Label("Aprueba la extensión en Ajustes del Sistema → General → Ítems de inicio y extensiones → Extensiones de cámara.",
                      systemImage: "exclamationmark.shield").font(.callout)
                Button("Abrir Ajustes del Sistema") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
            case .installing:
                ProgressView().controlSize(.small)
                Text("Instalando…").font(.callout)
            case .failed(let e):
                Text(e).foregroundStyle(.orange).font(.callout)
                installButton
            case .unknown:
                Text("Instala la cámara virtual para usar el teléfono como webcam en otras apps.").font(.callout)
                installButton
            }
            if !vcam.isInApplications && vcam.install != .installed {
                Text("macOS solo instala extensiones si PhoneVision está en la carpeta Aplicaciones.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var installButton: some View {
        Button("Instalar cámara virtual") { vcam.installExtension() }.buttonStyle(.borderedProminent)
    }
}
#endif
