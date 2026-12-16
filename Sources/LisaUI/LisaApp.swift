import SwiftUI

@main struct LisaApp: App {
    @StateObject private var store = AppStore()
    var body: some Scene {
        Window("Lisa", id: "main") {
            ContentView().environmentObject(store)
                .frame(minWidth: 720, minHeight: 520)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in store.save() }
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) { Button("New Chat", action: store.newChat).keyboardShortcut("n").disabled(!store.ready) }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { store.panel = .settings }.keyboardShortcut(",") }
            CommandGroup(after: .textEditing) { Button("Search Chats") { store.showSearch = true }.keyboardShortcut("f") }
        }
    }
}
