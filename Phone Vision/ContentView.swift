import SwiftUI

/// iPhone/iPad: the phone side (camera → computer). Mac: the desktop side (viewer and remote control).
struct ContentView: View {
    var body: some View {
        #if os(iOS)
        PhoneRootView()
        #else
        DesktopRootView()
        #endif
    }
}
