import QuickLook
import SwiftUI

struct ConversationView: View {
    @EnvironmentObject private var store: AppStore
    @State private var dropping = false
    @State private var keys: Any?
    var body: some View {
        Group {
            if store.turns.isEmpty { Welcome() } else { Transcript().id(store.activeID) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if dropping {
                Label("Drop images to attach them", systemImage: "photo").font(.ui(15, weight: .medium))
                    .padding(.horizontal, 18).padding(.vertical, 12).glassEffect(.regular, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.background.opacity(0.7)).allowsHitTesting(false)
            }
        }
#if os(macOS)
        .overlay { DropTarget(store: store, dropping: $dropping) }
        // The text field takes ⌘V for itself and knows only text.
        .onAppear {
            keys = keys ?? NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command
                return command && event.charactersIgnoringModifiers?.lowercased() == "v" && store.ready && store.panel == nil && store.attach(from: .general) ? nil : event
            }
        }
        .onDisappear { keys.map(NSEvent.removeMonitor); keys = nil }
#else
        .navigationBarTitleDisplayMode(.inline)
#endif
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .principal) { modelSelector }.sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Button("New chat", systemImage: "square.and.pencil", action: store.newChat).help("New chat (⌘N)").disabled(!store.ready)
            }
        }
    }

    private var modelSelector: some View {
        Button { store.panel = .models } label: {
            HStack(spacing: 6) {
                Text(store.modelName).font(.ui(14, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.ui(10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(minHeight: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Choose model")
    }
}

#if os(macOS)
/// Takes the images dropped anywhere on the conversation. SwiftUI's own drop target lies below the text field, which
/// would write the path of a dropped file; this one is above it, and lets every click through.
private struct DropTarget: NSViewRepresentable {
    let store: AppStore
    @Binding var dropping: Bool
    final class Target: NSView {
        var accepts: (NSPasteboard) -> Bool = { _ in false }, take: (NSPasteboard) -> Bool = { _ in false }, show: (Bool) -> Void = { _ in }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draggingEntered(_ drag: any NSDraggingInfo) -> NSDragOperation {
            guard accepts(drag.draggingPasteboard) else { return [] }
            show(true)
            return .copy
        }
        override func draggingExited(_ drag: (any NSDraggingInfo)?) { show(false) }
        override func draggingEnded(_ drag: any NSDraggingInfo) { show(false) }
        override func performDragOperation(_ drag: any NSDraggingInfo) -> Bool { take(drag.draggingPasteboard) }
    }
    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.registerForDraggedTypes([.fileURL, .png, .tiff])
        return view
    }
    func updateNSView(_ view: Target, context: Context) {
        view.accepts = { store.ready && store.hasImages($0) }
        view.take = { store.attach(from: $0, dropped: true) }
        view.show = { dropping = $0 }
    }
}
#endif

private struct Welcome: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        VStack(spacing: 14) {
#if os(macOS)
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
#else
            // The app's asset catalog has the icon's picture under this name: iOS gives no app its own icon.
            Image("Lisa").resizable().frame(width: 72, height: 72).clipShape(.rounded(16)).accessibilityHidden(true)
#endif
            Text("How can I help?").font(.ui(24, weight: .semibold))
            Text(store.web && !store.drawing ? "Lisa may search the web. The model stays on \(thisDevice)." : "Everything stays on \(thisDevice).").font(.ui(14)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) { Composer() }
    }
}

private struct Transcript: View {
    private struct Extent: Equatable { var height, gap: CGFloat }
    @EnvironmentObject private var store: AppStore
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var atBottom = true
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: hovers ? 16 : 28) {
                ForEach(Array(store.turns.enumerated()), id: \.offset) { TurnView(turn: $1, last: $0 == store.turns.count - 1) }
            }
            .frame(maxWidth: columnWidth)
            .padding(.horizontal, 24).padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        // A long reply is followed from the bottom; a short conversation stays at the top.
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.top, for: .alignment)
        .onScrollGeometryChange(for: Extent.self) {
            Extent(height: $0.contentSize.height, gap: $0.contentSize.height - $0.visibleRect.maxY)
        } action: { old, new in
            // Growing text keeps the end in view, unless the reader has scrolled away from it.
            if new.height != old.height, atBottom { position.scrollTo(edge: .bottom) } else { atBottom = new.gap < 40 }
        }
        .onChange(of: store.turns.count) { atBottom = true; position.scrollTo(edge: .bottom) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Composer()
                .background {
                    // Text fades out before the field instead of showing through and below it.
                    let window = Color.window
                    VStack(spacing: 0) {
                        LinearGradient(colors: [window.opacity(0), window], startPoint: .top, endPoint: .bottom).frame(height: 28)
                        window
                    }
                    .padding(.top, -14).allowsHitTesting(false)
                }
                .overlay(alignment: .top) { if !atBottom { endButton } }
                .animation(.easeOut(duration: 0.15), value: atBottom)
        }
    }
    private var endButton: some View {
        Button { withAnimation(.smooth) { position.scrollTo(edge: .bottom) } } label: {
            Image(systemName: "arrow.down").font(.ui(13, weight: .medium)).frame(width: 32, height: 32).contentShape(Circle())
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: Circle())
        .help("Go to the end").accessibilityLabel("Go to the end")
        .offset(y: -38)
    }
}

private struct TurnView: View {
    @EnvironmentObject private var store: AppStore
    let turn: Turn
    let last: Bool
    @State private var hovered = false
    /// The image shown in Quick Look.
    @State private var preview: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: hovers ? 18 : 20) {
            VStack(alignment: .trailing, spacing: 8) {
                if !turn.images.isEmpty { images }
                if !turn.user.isEmpty {
                    Text(turn.user).lineSpacing(4).textSelection(.enabled)
                        .padding(.horizontal, 14).padding(.vertical, hovers ? 10 : 12)
                        .background(.primary.opacity(0.08), in: .rounded(hovers ? 18 : 22))
                }
            }
            .frame(maxWidth: 540, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(alignment: .leading, spacing: 6) {
                if !turn.assistant.isEmpty { MarkdownMessage(text: turn.assistant) }
                if let drawing = turn.drawing { picture(drawing) }
                if !(last && store.replyingHere) { footer } else if turn.drawing != nil {} else if turn.assistant.isEmpty { Working(status: store.replyStatus ?? "Reading…") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.ui(14))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .quickLookPreview($preview)
    }
    private func open(_ file: URL) {
#if os(macOS)
        NSWorkspace.shared.open(file)
#else
        preview = file
#endif
    }
    /// Rows of at most four, the last one against the right edge as the text is.
    private var images: some View {
        ForEach(Array(stride(from: 0, to: turn.images.count, by: 4)), id: \.self) { row in
            HStack(spacing: 8) {
                ForEach(turn.images[row...].prefix(4), id: \.self) { name in
                    Button { if let file = store.image(name) { open(file) } } label: {
                        Thumbnail(file: store.image(name), side: turn.images.count == 1 ? 200 : 126)
                    }
                    .buttonStyle(.plain).help("Open the image").accessibilityLabel("Image")
                }
            }
        }
    }
    /// The drawn image, or its place while it is drawn.
    @ViewBuilder private func picture(_ drawing: Drawing) -> some View {
        let scale = 420 / CGFloat(max(drawing.width, drawing.height)), width = CGFloat(drawing.width) * scale, height = CGFloat(drawing.height) * scale
        if let file = drawing.image.flatMap(store.image) {
            Button { open(file) } label: { Thumbnail(file: file, width: width, height: height) }
                .buttonStyle(.plain).help("Open the image").accessibilityLabel("Drawn image: \(turn.user)")
        } else if last, store.replyingHere {
            VStack(spacing: 10) {
                Working(status: "Drawing…")
                ProgressView(value: store.drawingProgress).frame(width: 140).animation(.smooth, value: store.drawingProgress)
            }
            .frame(width: width, height: height).panel()
        }
    }
#if os(macOS)
    private func savePicture(_ file: URL) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = String(turn.user.prefix(40)).replacing(#/[\/:\n]/#, with: " ").trimmed
        guard panel.runModal() == .OK, let place = panel.url else { return }
        do { try Data(contentsOf: file).write(to: place, options: .atomic) } catch { store.error = error.localizedDescription }
    }
#endif
    private var footer: some View {
        HStack(spacing: 4) {
            if !turn.complete {
                Label(turn.assistant.isEmpty && turn.drawing == nil ? "No reply" : "Stopped", systemImage: "stop.circle").font(.callout).foregroundStyle(.secondary)
                if last, store.canRetry(turn) { Button("Try again", action: store.retry).controlSize(.small).padding(.leading, 6) }
            }
            if !turn.assistant.isEmpty { CopyButton(text: turn.assistant, help: "Copy reply").opacity(hovered || !hovers ? 1 : 0) }
            if let file = turn.drawing?.image.flatMap(store.image) {
#if os(macOS)
                IconButton(icon: "square.and.arrow.down", help: "Save image…") { savePicture(file) }
#else
                ShareLink(item: file) { Image(systemName: "square.and.arrow.up").font(.ui(12)).foregroundStyle(.secondary).frame(width: 26, height: 26) }
                    .accessibilityLabel("Share image")
#endif
                IconButton(icon: "arrow.clockwise", help: "Draw another") { store.redraw(turn) }.disabled(!store.canRetry(turn))
                if store.canEdit, let name = turn.drawing?.image { IconButton(icon: "wand.and.sparkles", help: "Edit this image") { store.editDrawing(name) } }
            }
        }
        .frame(height: 26).padding(.leading, turn.complete ? -6 : 0)
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// Breathes while the model works on a reply.
private struct Working: View {
    let status: String
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Text(status).foregroundStyle(.secondary).frame(height: 26)
            .phaseAnimator(still ? [1.0] : [1.0, 0.4]) { $0.opacity($1) } animation: { _ in .easeInOut(duration: 0.8) }
    }
}

private struct Composer: View {
    @EnvironmentObject private var store: AppStore
    @FocusState private var focused: Bool
    @State private var choosing = false
    var body: some View {
        VStack(spacing: 10) {
            if store.loadingModel != nil {
                activity(store.loadStatus) { ProgressView().controlSize(.small) }
            } else if store.downloading != nil {
                activity("Downloading \(store.models.contains { $0.draws && $0.id == store.downloading } ? "the image model" : store.local.contains(store.downloading!) ? "the vision file" : "the model")… \(store.downloadProgress.formatted(.percent.precision(.fractionLength(0))))") {
                    ProgressView(value: store.downloadProgress).frame(width: 120)
                }
            } else if store.drawing, !store.draftImages.isEmpty, !store.canEdit || store.draftImages.count > Painter.most {
                activity(store.canEdit ? "At most \(Painter.most) images can be edited together" : "This image engine draws from text only: remove the images to send") { Image(systemName: "photo").foregroundStyle(.secondary) }
            } else if let model = store.blind, let vision = model.vision {
                HStack(spacing: 8) {
                    activity("Reading images needs one more file") { Image(systemName: "photo").foregroundStyle(.secondary) }
                    Button("Download \(vision.size.formatted(.byteCount(style: .file)))") { store.startDownload(model) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if !store.draftImages.isEmpty { images }
                // One row; a long message grows upwards and the buttons stay at the bottom.
                HStack(alignment: .bottom, spacing: 6) {
                    if !store.drawing || store.canEdit { attachButton }
                    if store.drawing { sizeMenu } else { webButton }
                    // Writing is always possible, sending once the model is free.
                    TextField(placeholder, text: $store.draft, axis: .vertical).accessibilityIdentifier("message")
                        .focused($focused).textFieldStyle(.plain).font(.ui(14)).lineSpacing(2).lineLimit(1...10)
                        .onSubmit(store.send)
                        .padding(.vertical, 6).frame(minHeight: controlSide)
                    VoiceButton(speech: store.speech) { store.draft = $0 } onError: { store.error = $0 }
                    if store.replyingHere { stopButton } else { sendButton }
                }
            }
            .disabled(!store.ready)
            .padding(9)
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .glassEffect(.regular, in: .rounded(hovers ? 24 : 28))
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let files): files.forEach { store.attach($0) }
                case .failure(let error): store.error = error.localizedDescription
                }
            }
        }
        .frame(maxWidth: columnWidth)
        .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
#if os(macOS)
        .onChange(of: [store.activeID, store.ready.description], initial: true) { focused = true }
#endif
    }

    private func activity(_ text: String, @ViewBuilder progress: () -> some View) -> some View {
        HStack(spacing: 8) {
            progress()
            Text(text).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 7).glassEffect(.regular, in: Capsule())
    }
    private var images: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(store.draftImages, id: \.self) { name in
                    Thumbnail(file: store.image(name), side: 64).accessibilityElement().accessibilityLabel("Attached image")
                        .overlay(alignment: .topTrailing) {
                            Button { store.removeImage(name) } label: {
                                Image(systemName: "xmark.circle.fill").font(.ui(16))
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6)).padding(4).contentShape(.rect)
                            }
                            .help("Remove image").accessibilityLabel("Remove image")
                        }
                }
            }
        }
        .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal).clipShape(.rounded(15))
    }
    private var attachButton: some View {
        Button { choosing = true } label: {
            Image(systemName: "plus").font(.ui(15)).foregroundStyle(.secondary).frame(width: controlSide, height: controlSide).contentShape(Circle())
        }
        .help("Attach images").accessibilityLabel("Attach images")
    }
    private var webButton: some View {
        Button { store.web.toggle() } label: {
            Image(systemName: "globe").font(.ui(15)).foregroundStyle(store.web ? Color.accentColor : .secondary).frame(width: controlSide, height: controlSide)
                .background(store.web ? Color.accentColor.opacity(0.15) : .clear, in: Circle()).contentShape(Circle())
        }
        .help(store.web ? "Web on: Lisa searches Wikipedia, checks the weather with Open-Meteo and opens the pages it needs" : "Let Lisa use the web in this chat")
        .accessibilityLabel("Use the web").accessibilityAddTraits(store.web ? .isSelected : [])
    }
    private var placeholder: String {
        if !store.drawing { return "Ask Lisa" }
        switch store.draftImages.count {
        case 0: return "Describe an image"
        case 1: return "Describe what to change"
        default: return "Describe the result, with <image1>, <image2>…"
        }
    }
    private var sizeMenu: some View {
        let editing = !store.draftImages.isEmpty, size = editing ? $store.editSize : $store.imageSize
        return Menu {
            Picker("Image size", selection: size) {
                if editing {
                    ForEach(Array(Drawing.sides.enumerated()), id: \.offset) { Text(verbatim: "\($1.name), about \($1.side) × \($1.side)").tag(-1 - $0) }
                }
                ForEach(Array(Drawing.sizes.enumerated()), id: \.offset) { Text(verbatim: "\($1.name), \($1.width) × \($1.height)").tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { Text(sizeName(size.wrappedValue)).font(.callout) }
            .menuStyle(.button).fixedSize().foregroundStyle(.secondary).frame(height: 30).padding(.leading, store.canEdit ? 0 : 8)
            .help("Image size").accessibilityLabel("Image size")
    }
    private func sizeName(_ choice: Int) -> String {
        if Drawing.sides.indices.contains(-1 - choice) { return Drawing.sides[-1 - choice].name }
        return Drawing.sizes.indices.contains(choice) ? Drawing.sizes[choice].name : "Size"
    }
    private var sendButton: some View {
        Button(action: store.send) {
            Image(systemName: "arrow.up").font(.ui(14, weight: .semibold))
                .foregroundStyle(store.canSend ? Color.white : .secondary).frame(width: controlSide, height: controlSide)
                .background(store.canSend ? Color.accentColor : .primary.opacity(0.1), in: Circle()).contentShape(Circle())
        }
        .disabled(!store.canSend).animation(.easeOut(duration: 0.15), value: store.canSend)
        .help(store.replyingID != nil ? "Lisa is replying in another chat" : "Send (return)").accessibilityLabel("Send")
    }
    private var stopButton: some View {
        Button(action: store.stop) {
            RoundedRectangle.rounded(2.5).fill(Color.window).frame(width: 10, height: 10)
                .frame(width: controlSide, height: controlSide).background(Color.label, in: Circle()).contentShape(Circle())
        }
        .keyboardShortcut(.cancelAction).help("Stop (esc)").accessibilityLabel("Stop")
    }
}
