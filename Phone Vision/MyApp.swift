import SwiftUI

@main
struct MyApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(DesktopAppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 800)
        .commands { DesktopCommands() }
        // Icon and name: the buttons are recognised without hovering over each one.
        .windowToolbarLabelStyle(fixed: .titleAndIcon)
        #endif
        #if os(macOS)
        Settings { StudioSettingsView() }
        #endif
    }
}
