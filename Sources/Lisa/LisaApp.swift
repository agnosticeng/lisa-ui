import LisaUI
import SwiftUI

/// The app on the Mac, the iPhone and the iPad: SwiftPM builds it for the Mac (make app), App/Lisa.xcodeproj for all three.
@main struct LisaApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
#if os(macOS)
        Window("Lisa", id: "main") {
            ContentView().environmentObject(store)
                .frame(minWidth: 720, minHeight: 520)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in store.save() }
        }
        .defaultSize(width: 1100, height: 760)
        .commands { commands }
#else
        WindowGroup {
            ContentView().environmentObject(store)
                // iOS may end an app in the background without a word, and refuses it the GPU there.
                .onChange(of: phase) { if phase == .background { store.pause() } }
        }
        .commands { commands }
#endif
    }
    @CommandsBuilder private var commands: some Commands {
        CommandGroup(replacing: .newItem) { Button("New Chat", action: store.newChat).keyboardShortcut("n").disabled(!store.ready) }
        CommandGroup(replacing: .appSettings) { Button("Settings…") { store.panel = .settings }.keyboardShortcut(",") }
        CommandGroup(after: .textEditing) { Button("Search Chats") { store.showSearch = true }.keyboardShortcut("f") }
    }
}
