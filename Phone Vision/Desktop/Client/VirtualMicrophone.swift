#if os(macOS)
import Foundation
import AppKit
import Combine

/// "PhoneVision Micrófono": the Core Audio plug-in (installed once with an administrator
/// password) and sending the recordings' audio mix to it while it is on.
@MainActor
final class VirtualMicrophone: ObservableObject {
    @Published private(set) var installed = false
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "pv.vmic")
            apply()
        }
    }
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published var error: String?

    weak var sources: AudioSources?
    private var output: VirtualMicOutput?

    static let installDir = "/Library/Audio/Plug-Ins/HAL"
    static let bundleName = "PhoneVisionMic.driver"

    init() {
        enabled = UserDefaults.standard.bool(forKey: "pv.vmic")
    }

    func attach(_ sources: AudioSources) {
        self.sources = sources
        refresh()
    }

    /// Re-reads whether the device exists (after installing, or when the panel opens).
    func refresh() {
        installed = VirtualMicOutput.deviceID() != nil
        apply()
    }

    private func apply() {
        guard let sources else { return }
        if enabled && installed {
            if output == nil, let id = VirtualMicOutput.deviceID() {
                do {
                    let o = try VirtualMicOutput(device: id)
                    output = o
                    sources.mixer.onMixedPCM = { [weak o] samples in o?.push(samples) }
                    running = true
                    error = nil
                } catch {
                    self.error = String(localized: "No se pudo abrir «PhoneVision Micrófono»: \(error.localizedDescription)")
                    running = false
                }
            }
        } else {
            sources.mixer.onMixedPCM = nil
            output?.stop()
            output = nil
            running = false
        }
        sources.virtualMicOn = enabled && running
    }

    // MARK: Install / uninstall (administrator)

    func install() {
        guard let src = Bundle.main.url(forResource: "PhoneVisionMic", withExtension: "driver") else {
            error = String(localized: "La app no incluye el micrófono virtual (vuelve a compilarla)")
            return
        }
        let dst = "\(Self.installDir)/\(Self.bundleName)"
        run("""
            mkdir -p \(Self.quote(Self.installDir)) && rm -rf \(Self.quote(dst)) && \
            cp -R \(Self.quote(src.path)) \(Self.quote(dst)) && \
            launchctl kickstart -k system/com.apple.audio.coreaudiod
            """, done: "instalado")
    }

    func uninstall() {
        enabled = false
        run("rm -rf \(Self.quote("\(Self.installDir)/\(Self.bundleName)")) && launchctl kickstart -k system/com.apple.audio.coreaudiod",
            done: "desinstalado")
    }

    /// Runs a shell command as administrator (macOS asks for the password), then waits for
    /// Core Audio to come back.
    private func run(_ command: String, done: String) {
        busy = true
        error = nil
        let source = "do shell script \"\(command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            let message = err?[NSAppleScript.errorMessage] as? String
            let cancelled = (err?[NSAppleScript.errorNumber] as? Int) == -128
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self else { return }
                self.busy = false
                if let message, !cancelled { self.error = message }
                self.refresh()
                Log.info("Virtual microphone \(done): \(self.installed ? "present" : "absent")\(message.map { " (\($0))" } ?? "")")
            }
        }
    }

    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
#endif
