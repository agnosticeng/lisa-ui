import SwiftUI

public struct ContentView: View {
    @EnvironmentObject private var store: AppStore
    /// On an iPhone, which shows one column: the chat, until the back button shows the list.
    @State private var column = NavigationSplitViewColumn.detail
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
#endif
    public init() {}
    public var body: some View {
        navigation
        .task { await store.start() }
        .sheet(item: $store.panel) { PanelView(panel: $0).environmentObject(store) }
        .alert("Something went wrong", isPresented: $store.error.isSet()) {} message: { Text(store.error ?? "") }
    }

    @ViewBuilder private var navigation: some View {
#if os(iOS)
        // An iPhone slides the chat aside to show the list, instead of swapping one for the other.
        if sizeClass == .compact { Drawer() } else { split }
#else
        split
#endif
    }

    private var split: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            Sidebar { column = .detail }.navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            ConversationView()
        }
    }
}

#if os(iOS)
/// The chats below, the conversation above: opening the list moves the conversation aside, still in view.
private struct Drawer: View {
    @EnvironmentObject private var store: AppStore
    @State private var open = false
    /// How far the finger has moved the conversation, while it does.
    @GestureState private var drag: CGFloat = 0
    var body: some View {
        GeometryReader { geometry in
            let width = min(340, geometry.size.width * 0.78)
            let shift = min(max((open ? width : 0) + drag, 0), width), shown = shift / width
            ZStack(alignment: .leading) {
                Color.window.ignoresSafeArea()
                Sidebar { close() }
                    .frame(width: width)
                    .opacity(0.4 + 0.6 * shown)
                    .accessibilityHidden(!open)
                NavigationStack {
                    ConversationView()
                        .toolbar(.hidden, for: .navigationBar)
                        .safeAreaInset(edge: .top, spacing: 0) { header }
                }
                .background {
                    // Set aside, the conversation lifts off the list: in the dark, by a lighter surface rather than a shadow.
                    Color.window.overlay(Color(uiColor: .secondarySystemBackground).opacity(shown)).ignoresSafeArea()
                }
                .overlay {
                    if open || drag != 0 {
                        Color.black.opacity(0.08 * shown).ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture(perform: close)
                            .accessibilityAddTraits(.isButton).accessibilityLabel("Close chats")
                    }
                }
                .mask { RoundedRectangle.rounded(32 * shown).ignoresSafeArea() }
                .overlay { RoundedRectangle.rounded(32 * shown).strokeBorder(.primary.opacity(0.08 * shown)).ignoresSafeArea().allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.12 * shown), radius: 12, x: -4)
                .offset(x: shift)
                .simultaneousGesture(swipe(width))
            }
            .mask { Rectangle().ignoresSafeArea() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { set(true) } label: {
                Image(systemName: "sidebar.left").font(.title3).frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("Open chats")
            Spacer(minLength: 0)
            Button { store.panel = .models } label: {
                HStack(spacing: 6) {
                    if store.loadingModel != nil { ProgressView().controlSize(.small) }
                    else if store.downloading != nil { ProgressView(value: store.downloadProgress).frame(width: 24) }
                    Text(store.modelName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).frame(height: 44)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .accessibilityLabel("Choose model")
            Spacer(minLength: 0)
            Button(action: store.newChat) {
                Image(systemName: "square.and.pencil").font(.title3).frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("New chat").disabled(!store.ready)
        }
        .buttonStyle(.plain).foregroundStyle(.primary)
        .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
    }

    /// Follows a sideways swipe, and settles where it was heading.
    private func swipe(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .updating($drag) { value, drag, _ in
                if abs(value.translation.width) > abs(value.translation.height) * 1.5 { drag = value.translation.width }
            }
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                let end = value.predictedEndTranslation.width
                if !open, end > width / 2 { set(true) } else if open, end < -width / 2 { set(false) }
            }
    }

    private func set(_ shown: Bool) {
        if shown { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        withAnimation(.smooth(duration: 0.3)) { open = shown }
    }
    private func close() { set(false) }
}
#endif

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
                item("Models", icon: "square.stack.3d.up") { show(); store.panel = .models }
                item("Settings", icon: "slider.horizontal.3") { show(); store.panel = .settings }
                item("Activity", icon: "waveform.path.ecg") { show(); store.panel = .activity }
                item("Search", icon: "magnifyingglass") { store.showSearch.toggle() }
                if store.showSearch { searchField.padding(.top, 6) }
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(groups, id: \.title) { group in
                        Text(group.title).font(.system(size: touch ? 13 : 11, weight: .medium)).foregroundStyle(.secondary)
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
            TextField("Search chats", text: $search).textFieldStyle(.plain).focused($searchFocused).font(.system(size: touch ? 16 : 13))
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).frame(height: touch ? 38 : 30).background(.primary.opacity(0.06), in: .rounded(touch ? 10 : 8))
#if os(macOS)
        .onExitCommand { store.showSearch = false }
#endif
        .onAppear { searchFocused = true }
        .onDisappear { search = "" }
    }

    private func item(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: touch ? 14 : 10) {
                Image(systemName: icon).frame(width: touch ? 24 : 18).foregroundStyle(.secondary)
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

/// Rows sized for a finger rather than a pointer.
#if os(iOS)
private let touch = true
#else
private let touch = false
#endif

private extension View {
    func sidebarRow() -> some View {
        font(.system(size: touch ? 17 : 13)).lineLimit(1).padding(.horizontal, touch ? 12 : 10)
            .frame(maxWidth: .infinity, minHeight: touch ? 44 : 30, alignment: .leading)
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
