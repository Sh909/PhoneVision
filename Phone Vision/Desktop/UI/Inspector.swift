#if os(macOS)
import SwiftUI
import AppKit

/// The four tabs of the side panel, grouped by what you want to do: what goes in the picture,
/// how it is laid out, what it sounds like, and where it goes. Settings that are set once
/// (stream quality, folders, shortcuts) live in the Settings window (⌘,).
enum InspectorTab: String, CaseIterable, Identifiable {
    case sources = "Fuentes", composition = "Composición", audio = "Audio", outputs = "Salidas"
    var id: String { rawValue }
}

/// What the Fuentes tab shows.
enum SourceTab: String, CaseIterable, Identifiable {
    case phone = "iPhone", screen = "Pantalla", images = "Imagen", text = "Texto"
    var id: String { rawValue }
}

// MARK: - Fuentes

struct SourcesPanel: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var client: PhoneClient
    @AppStorage("pv.ui.sourceTab") private var sub: SourceTab = .phone

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            EqualSegments(options: SourceTab.allCases, selection: $sub) { $0.rawValue }
            switch sub {
            case .phone: CameraPanel(client: client)
            case .screen: ScreenPanel(source: model.screenSource, client: client, audio: model.audioSources)
            case .images: ImagePanel(images: model.images, client: client, scenes: model.scenes)
            case .text: TextPanel(images: model.images, client: client, scenes: model.scenes)
            }
        }
    }
}

// MARK: - Composición

struct CompositionPanel: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var client: PhoneClient

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CanvasCard(client: client)
            PipCard(client: client)
            BackgroundCard(fx: model.background)
            AssistPanel(assists: model.assists)
        }
    }
}

// MARK: - Salidas

struct OutputsPanel: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var client: PhoneClient

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CapturePanel(client: client)
            LivePanel(live: model.live)
        }
    }
}

// MARK: - Ajustes (⌘,)

/// The tabs of the Settings window. Remembered, and chosen by whoever opens it (the gear in
/// the sidebar opens General, the link under the side panel Transmisión, Help › Guía the guide).
enum SettingsTab: String {
    case general, stream, files, hotkeys, guide
}

/// The Settings window: what is chosen once and rarely touched again, and the guide.
struct StudioSettingsView: View {
    @ObservedObject private var model = DesktopModel.shared
    @AppStorage("pv.ui.settingsTab") private var tab: SettingsTab = .general

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: .general) {
                SettingsPage { GeneralSettings() }.frame(width: 520, height: 520)
            }
            Tab("Transmisión", systemImage: "dot.radiowaves.left.and.right", value: .stream) {
                SettingsPage { StreamPanel(client: model.client) }.frame(width: 520, height: 600)
            }
            Tab("Archivos", systemImage: "folder", value: .files) {
                SettingsPage { FilesSettings(client: model.client) }.frame(width: 520, height: 300)
            }
            Tab("Atajos", systemImage: "command", value: .hotkeys) {
                SettingsPage { HotkeysPanel(hotkeys: model.hotkeys, scenes: model.scenes) }.frame(width: 520, height: 600)
            }
            Tab("Guía", systemImage: "book", value: .guide) {
                GuideView().frame(width: 860, height: 640)
            }
        }
    }
}

/// Opens the Settings window on one tab.
struct OpenSettingsButton<Label: View>: View {
    let tab: SettingsTab
    @ViewBuilder let label: Label
    @Environment(\.openSettings) private var openSettings
    @AppStorage("pv.ui.settingsTab") private var current: SettingsTab = .general

    var body: some View {
        Button {
            current = tab
            openSettings()
        } label: { label }
    }
}

/// One settings tab: the same cards as the side panel, scrolling.
private struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView { content.padding(20).frame(maxWidth: .infinity, alignment: .leading) }
    }
}

struct FilesSettings: View {
    @ObservedObject var client: PhoneClient

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Card(title: "Carpetas") {
                FolderRow(title: "Fotos", url: client.settings.photosDir) { client.settings.photosDir = $0 }
                FolderRow(title: "Videos", url: client.settings.videosDir) { client.settings.videosDir = $0 }
                Text("Aquí se guardan las fotos, las grabaciones de la Mac, las repeticiones y lo que se transfiere desde el iPhone.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
