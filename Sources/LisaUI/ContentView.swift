import SwiftUI

public struct ContentView: View {
    @EnvironmentObject private var store: AppStore
    /// On an iPhone, which shows one column: the chat, until the back button shows the list.
    @State private var column = NavigationSplitViewColumn.detail
    public init() {}
    public var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            Sidebar { column = .detail }.navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            ConversationView()
        }
        .task { await store.start() }
        .sheet(item: $store.panel) { PanelView(panel: $0).environmentObject(store) }
        .alert("Something went wrong", isPresented: $store.error.isSet()) {} message: { Text(store.error ?? "") }
    }
}

extension Binding {
    /// Whether there is a value; setting false removes it.
    func isSet<T>() -> Binding<Bool> where Value == T? {
        Binding<Bool> { wrappedValue != nil } set: { if !$0 { wrappedValue = nil } }
    }
}

private struct Sidebar: View {
    @EnvironmentObject private var store: AppStore
    /// Shows the chat chosen.
    let show: () -> Void
    @State private var deletion: Conversation?
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 1) {
                item("New chat", icon: "square.and.pencil") { store.newChat(); show() }.disabled(!store.ready)
                item("Models", icon: "square.stack.3d.up") { store.panel = .models }
                item("Settings", icon: "slider.horizontal.3") { store.panel = .settings }
                item("Activity", icon: "waveform.path.ecg") { store.panel = .activity }
                item("Search", icon: "magnifyingglass") { store.showSearch.toggle() }
                if store.showSearch { searchField.padding(.top, 6) }
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(groups, id: \.title) { group in
                        Text(group.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4)
                        ForEach(group.chats) { chat in ChatRow(chat: chat, open: show) { deletion = chat } }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            .overlay(alignment: .top) {
                if groups.isEmpty, !search.isEmpty { Text("No chats found").font(.callout).foregroundStyle(.secondary).padding(.top, 28) }
            }
        }
        .confirmationDialog("Delete this chat?", isPresented: $deletion.isSet(), titleVisibility: .visible, presenting: deletion) { chat in
            Button("Delete", role: .destructive) { store.deleteChat(chat.id) }
        } message: { Text("“\($0.title)” will be deleted from \(thisDevice). This cannot be undone.") }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            TextField("Search chats", text: $search).textFieldStyle(.plain).focused($searchFocused).font(.system(size: 13))
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).frame(height: 30).background(.primary.opacity(0.06), in: .rounded(8))
#if os(macOS)
        .onExitCommand { store.showSearch = false }
#endif
        .onAppear { searchFocused = true }
        .onDisappear { search = "" }
    }

    private func item(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
                Text(title)
            }
            .sidebarRow()
        }
        .buttonStyle(HoverStyle())
    }

    private var groups: [(title: String, chats: [Conversation])] {
        let calendar = Calendar.current, week = Date.now.addingTimeInterval(-7 * 86_400)
        let found = store.visibleChats.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        let groups = Dictionary(grouping: found) {
            calendar.isDateInToday($0.updated) ? "Today" : calendar.isDateInYesterday($0.updated) ? "Yesterday" : $0.updated > week ? "Previous 7 days" : "Earlier"
        }
        return ["Today", "Yesterday", "Previous 7 days", "Earlier"].compactMap { title in groups[title].map { (title, $0) } }
    }
}

private extension View {
    func sidebarRow() -> some View {
        font(.system(size: 13)).lineLimit(1).padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
    }
}

private struct ChatRow: View {
    @EnvironmentObject private var store: AppStore
    let chat: Conversation
    let open: () -> Void
    let delete: () -> Void
    @State private var hovered = false
    var body: some View {
        let replying = store.replyingID == chat.id
        Button { store.selectChat(chat.id); open() } label: { Text(chat.title).padding(.trailing, hovered || replying ? 22 : 0).sidebarRow() }
            .buttonStyle(HoverStyle(selected: store.activeID == chat.id))
            .overlay(alignment: .trailing) {
                Group {
                    if replying { ProgressView().controlSize(.mini).frame(width: 26) }
                    else if hovered { IconButton(icon: "trash", help: "Delete chat", action: delete) }
                }
                .padding(.trailing, 3)
            }
            .onHover { hovered = $0 }
            .contextMenu { Button("Delete…", role: .destructive, action: delete).disabled(replying) }
    }
}
