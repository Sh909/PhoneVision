#if os(macOS)
import SwiftUI
import AppKit

/// "Atajos": global keyboard shortcuts (they work from any app).
struct HotkeysPanel: View {
    @ObservedObject var hotkeys: Hotkeys
    @ObservedObject var scenes: Scenes
    @State private var recording: HotkeyAction?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Card(title: "Atajos de teclado globales") {
                Toggle("Activar atajos (funcionan desde cualquier app)", isOn: $hotkeys.enabled)
                Text("Cambia de escena, graba, emite o silencia el micrófono sin volver a PhoneVision, por ejemplo mientras presentas. Un aviso arriba en la pantalla confirma cada uno.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Card(title: "Controles (cada atajo enciende o apaga)") {
                ForEach([HotkeyAction.record, .live, .mute, .webcam, .transition, .replay]) { row($0) }
            }
            Card(title: "Escenas") {
                ForEach(HotkeyAction.allCases.filter { ($0.sceneIndex ?? 99) < scenes.scenes.count }) { row($0) }
            }
            HStack {
                Button("Restablecer los predeterminados") { hotkeys.resetAll() }
                Spacer()
            }
            .padding(.bottom, 12)
        }
        .onDisappear { stopRecording() }
    }

    private func row(_ a: HotkeyAction) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(hotkeys.title(a)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if hotkeys.conflicts.contains(a) {
                    Text("Otra app ya usa esta combinación").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            Button {
                recording == a ? stopRecording() : startRecording(a)
            } label: {
                Text(recording == a ? "Pulsa las teclas…" : (hotkeys.combos[a]?.display ?? "Ninguno"))
                    .font(.callout.monospaced())
                    .frame(minWidth: 96)
            }
            .buttonStyle(.bordered)
            .tint(recording == a ? .accentColor : nil)
            .help("Haz clic y pulsa la combinación (con ⌘, ⌃ o ⌥). Esc cancela.")
            Button { hotkeys.clear(a) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Quitar el atajo")
                .disabled(hotkeys.combos[a] == nil)
        }
        // Editable (and readable) while the shortcuts are off: they only act once enabled.
    }

    private func startRecording(_ a: HotkeyAction) {
        stopRecording()
        recording = a
        hotkeys.paused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stopRecording(); return nil }   // Esc cancels
            guard let combo = KeyCombo(event: e) else { NSSound.beep(); return nil }
            hotkeys.set(a, combo)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = nil
        hotkeys.paused = false
    }
}
#endif
