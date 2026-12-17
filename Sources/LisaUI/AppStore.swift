import SwiftUI
import UniformTypeIdentifiers

@MainActor public final class AppStore: ObservableObject {
    public enum Panel: Identifiable { case models, settings, activity; public var id: Self { self } }
    static let defaultSystem = "You are Lisa, a helpful and knowledgeable AI assistant. Answer clearly and concisely."

    let speech = SpeechController()
    let models = ModelChoice.all
    let engines = EngineFiles()
    private let engine = Engine()
    private let painter = Painter()
    private let cache = ModelCache()

    public init() {}

    @Published public var panel: Panel?
    @Published public var showSearch = false
    @Published var error: String?
    @Published private(set) var logs: [String] = []

    /// nil until the saved chats are read.
    @Published private var files: ChatFiles?
    @Published private var chats: [Conversation] = []
    @Published private(set) var activeID: String?
    private var pendingSave: Task<Void, Never>?

    /// The models on disk, and those whose vision file is.
    @Published private(set) var local: Set<String> = []
    @Published private(set) var seeing: Set<String> = []
    @Published private(set) var loadedModel: String?
    @Published private(set) var loadingModel: String?
    @Published private(set) var loadStatus = ""
    @Published private(set) var downloading: String?
    @Published private(set) var downloadProgress = 0.0
    private var download: Task<Void, Never>?
    /// The engine that loaded last. Metal keeps the kernels it compiled, so only an engine's first load compiles them.
    @AppStorage("lisa.lastEngine") private var lastEngine = ""
    /// An engine newer than the one this app names, which the user installed from the Models window.
    private func savedUpdate(_ engine: String) -> Data? { UserDefaults.standard.data(forKey: Self.updateKey(engine)) }
    private func saveUpdate(_ update: Data?, _ engine: String) { UserDefaults.standard.set(update, forKey: Self.updateKey(engine)) }
    private static func updateKey(_ engine: String) -> String { "lisa.engineUpdate.\(engine)" }
    /// The releases the running engines came from, by model.
    @Published private(set) var runningEngines: [String: EngineRelease] = [:]
    /// The latest release by engine name, once the Models window asked for it.
    @Published private var latestEngines: [String: EngineRelease] = [:]
    @Published private(set) var updatingEngine = false

    /// The chat whose reply is being produced. The others stay usable meanwhile.
    @Published private(set) var replyingID: String?
    @Published private(set) var replyStatus: String?
    @Published private(set) var drawingProgress = 0.0
    /// Whether the model that draws is the one chosen, and at which of Drawing.sizes it does.
    @AppStorage("lisa.draws") private var draws = false
    /// The model that draws last chosen, when several are installed, and the one to chat with.
    @AppStorage("lisa.imageModel") private var chosenImageModel = ""
    @AppStorage("lisa.chatModel") private var chosenChatModel = ""
    @AppStorage("lisa.imageSize") var imageSize = 0
    /// The same for an edited image; below 0, one of Drawing.sides with the image's own proportions.
    @AppStorage("lisa.editSize") var editSize = -1
    /// Whether the image engine also edits images.
    @Published private(set) var canEdit = false
    private var reply: Task<Void, Never>?
    @Published private(set) var efforts: [String] = []
    @AppStorage("lisa.effort") var effort = ""
    @AppStorage("lisa.speakReplies") var speakReplies = false

    public var ready: Bool { files != nil }
    var busy: Bool { loadingModel != nil || replyingID != nil }
    var canAsk: Bool { ready && !busy && loadedModel != nil }
    var canSend: Bool { drawing ? canDraw && !draft.trimmed.isEmpty && (draftImages.isEmpty || canEdit && draftImages.count <= Painter.most) : canAsk && !(draft.trimmed.isEmpty && draftImages.isEmpty) && blind == nil }
    /// The model that draws. Its engine starts with the first image.
    var imageModel: ModelChoice? {
        let usable = models.filter { $0.draws && $0.fits && local.contains($0.id) }
        return usable.first { $0.id == chosenImageModel } ?? usable.first
    }
    var canDraw: Bool { ready && !busy && imageModel != nil }
    /// Whether messages are prompts to draw: the model that draws is the one in use.
    var drawing: Bool { draws && imageModel != nil }
    func isUsed(_ model: ModelChoice) -> Bool { model.draws ? drawing && model.id == imageModel?.id : !drawing && model.id == loadedModel }
    /// One model is in memory at a time: the one chosen. Choosing another unloads it; the one that draws loads with its
    /// first image, a model to chat with at once.
    func use(_ model: ModelChoice) {
        guard !busy, !updatingEngine else { return }
        draws = model.draws
        if model.draws { chosenImageModel = model.id } else { chosenChatModel = model.id }
        panel = nil
        Task {
            if model.draws {
                await unloadChat()
                await unloadPainter(keeping: model)
                await checkEditing()
            } else {
                await unloadPainter()
                if loadedModel != model.id { await unloadChat() }
                await load(model)
            }
        }
    }
    /// The model to chat with, when it is in memory.
    private func unloadChat() async {
        guard let id = loadedModel else { return }
        do {
            try await engine.unload()
            loadedModel = nil; efforts = []
            runningEngines[id] = nil
            log("Unloaded \(id)")
        } catch { fail("Unloading \(id)", error) }
    }
    /// The model that draws, when one is in memory and it is not `keeping`.
    private func unloadPainter(keeping: ModelChoice? = nil) async {
        for model in models where model.draws && model.id != keeping?.id && runningEngines[model.id] != nil {
            do {
                try await painter.unload()
                runningEngines[model.id] = nil
                log("Unloaded \(model.id)")
            } catch { fail("Unloading \(model.id)", error) }
        }
    }
    func canRetry(_ turn: Turn) -> Bool { turn.drawing != nil ? canDraw && (turn.images.isEmpty || canEdit) : !drawing && canAsk && blind == nil }
    /// The model in use, when this chat has images and the file to read them is missing.
    var blind: ModelChoice? {
        guard !drawing, !draftImages.isEmpty || turns.contains(where: { $0.complete && $0.drawing == nil && !$0.images.isEmpty }) else { return nil }
        return models.first { $0.id == loadedModel && $0.vision != nil && !seeing.contains($0.id) }
    }
    var replyingHere: Bool { replyingID != nil && replyingID == activeID }
    var modelName: String { drawing ? imageModel!.name : models.first { $0.id == loadedModel ?? loadingModel }?.name ?? "Lisa" }
    var visibleChats: [Conversation] { chats.filter(\.hasContent).sorted { $0.updated > $1.updated } }
    var turns: [Turn] { current?.turns ?? [] }
    var draft: String { get { current?.draft ?? "" } set { edit { $0.draft = newValue } } }
    var draftImages: [String] { current?.draftImages ?? [] }
    /// Whether the model may use the web in this chat.
    var web: Bool { get { current?.web ?? false } set { edit { $0.web = newValue } } }
    var system: String { get { current?.system ?? Self.defaultSystem } set { edit { $0.system = newValue } } }

    func start() async {
        guard !ready else { return }
        do {
            let files = try ChatFiles(), saved = try files.load()
            self.files = files
            chats = saved.chats
            if !saved.errors.isEmpty { error = saved.errors.joined(separator: "\n") }
        } catch { return fail("Reading the chats", error) }
        if let chat = chats.first { activeID = chat.id } else { newChat() }
        refreshModels()
        Task { await checkEditing() }
        // Drawing, nothing loads before the first image.
        let usable = models.filter { !$0.draws && $0.fits && local.contains($0.id) }
        if drawing { return }
        if let model = usable.first(where: { $0.id == chosenChatModel }) ?? usable.first { await load(model) } else { panel = .models }
    }

    private func log(_ line: String) { logs = (logs + ["\(Date.now.formatted(date: .omitted, time: .standard))  \(line)"]).suffix(500) }
    private func fail(_ what: String, _ error: Error, advice: String = "") {
        log("\(what) failed: \(error.localizedDescription)")
        self.error = error.localizedDescription + advice
    }

    // MARK: Chats

    private var current: Conversation? { chats.first { $0.id == activeID } }
    private func update(_ id: String?, _ change: (inout Conversation) -> Void) {
        if let i = chats.firstIndex(where: { $0.id == id }) { change(&chats[i]) }
    }
    /// Change the chat on screen, and save it once the typing pauses.
    private func edit(_ change: (inout Conversation) -> Void) {
        update(activeID, change)
        pendingSave?.cancel()
        pendingSave = Task {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            save()
        }
    }
    public func save() { pendingSave?.cancel(); save(activeID) }
    /// iOS refuses the GPU to an app in the background, and fails every later call once one is refused: the reply stops
    /// before the app leaves the foreground.
    public func pause() {
        stop()
        leave()
    }
    private func save(_ id: String?) {
        guard let files, let chat = chats.first(where: { $0.id == id }) else { return }
        // An empty chat needs no file, unless it had one.
        do { if chat.hasContent { try files.save(chat) } else { try files.delete(chat.id) } } catch { fail("Saving the chat", error) }
    }
    private func leave() { speech.stop(); save() }

    public func newChat() {
        guard ready else { return }
        leave()
        if let current, !current.hasContent { return }
        let chat = Conversation(system: Self.defaultSystem)
        chats.insert(chat, at: 0)
        activeID = chat.id
    }
    func selectChat(_ id: String) {
        guard id != activeID else { return }
        leave()
        activeID = id
    }
    func deleteChat(_ id: String) {
        guard id != replyingID else { return }
        do { try files?.delete(id) } catch { return fail("Deleting the chat", error) }
        chats.removeAll { $0.id == id }
        if activeID == id { newChat() }
    }

    // MARK: Images

    /// The file of an image of the chat on screen.
    func image(_ name: String) -> URL? { activeID.flatMap { files?.images($0).appending(path: name) } }
    func attach(_ image: Data) {
        guard let files, let activeID else { return }
        do {
            let name = try files.add(image, to: activeID)
            if !draftImages.contains(name) { edit { $0.draftImages = ($0.draftImages ?? []) + [name] } }
        } catch { fail("Attaching the image", error) }
    }
    func attach(_ file: URL) {
        do {
            guard try file.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .image) == true
            else { throw LisaError("\(file.lastPathComponent) is not an image.") }
            attach(try Data(contentsOf: file))
        } catch { fail("Attaching the image", error) }
    }
#if os(macOS)
    private func imageFiles(_ clipboard: NSPasteboard) -> [URL] {
        clipboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL] ?? []
    }
    func hasImages(_ clipboard: NSPasteboard) -> Bool {
        (!drawing || canEdit) && (!imageFiles(clipboard).isEmpty || clipboard.availableType(from: [.fileURL]) == nil && clipboard.availableType(from: [.png, .tiff]) != nil)
    }
    /// Attach the images that were pasted or dropped. False when there are none, or there is text to paste instead.
    func attach(from clipboard: NSPasteboard, dropped: Bool = false) -> Bool {
        guard hasImages(clipboard) else { return false }
        let urls = imageFiles(clipboard)
        if !urls.isEmpty { urls.forEach { attach($0) }; return true }
        // An image dragged from a browser comes with its address.
        guard dropped || clipboard.string(forType: .string) == nil else { return false }
        // A screenshot is there as PNG; what is only there as TIFF becomes PNG, which is smaller.
        guard let image = clipboard.data(forType: .png) ?? clipboard.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        else { return false }
        attach(image)
        return true
    }
#endif
    func removeImage(_ name: String) {
        guard let files, let activeID else { return }
        edit { $0.draftImages?.removeAll { $0 == name } }
        guard !turns.contains(where: { $0.images.contains(name) || $0.drawing?.image == name }) else { return }
        do { try files.remove(name, from: activeID) } catch { fail("Removing the image", error) }
    }

    // MARK: Models

    func refreshModels() {
        local = Set(models.filter(cache.has).map(\.id))
        seeing = Set(models.filter(cache.hasVision).map(\.id))
    }

    /// The engine a model runs on: the one this app names for it, or the newer one the user installed.
    func engine(for model: ModelChoice) -> EngineRelease {
        guard let update = try? JSONDecoder().decode(EngineRelease.self, from: savedUpdate(model.engine.name) ?? Data()), update.isNewer(than: model.engine), engines.has(update)
        else { return model.engine }
        return update
    }
    /// The release to offer in place of it.
    func engineUpdate(for model: ModelChoice) -> EngineRelease? {
        latestEngines[model.engine.name].flatMap { $0.isNewer(than: engine(for: model)) ? $0 : nil }
    }
    func checkEngines() async {
#if os(macOS) // the iOS app has its engine in it
        for release in models.map(\.engine) where engines.local[release.name] == nil && latestEngines[release.name] == nil {
            do { latestEngines[release.name] = try await release.latest() } catch { log("Looking for a newer engine failed: \(error.localizedDescription)") }
        }
#endif
    }
    func updateEngine(of model: ModelChoice) async {
        guard let update = engineUpdate(for: model), !updatingEngine, loadingModel == nil else { return }
        updatingEngine = true
        defer { updatingEngine = false }
        log("Downloading the engine \(update.label)")
        do {
            // Its interface is compared with that of the engine this app names.
            if !engines.has(model.engine) { try await engines.download(model.engine) }
            try await engines.download(update, fitting: model.engine)
            saveUpdate(try JSONEncoder().encode(update), update.name)
            log("Installed \(update.label)")
            await checkEditing()
        } catch { fail("The engine's update", error) }
    }

    func load(_ model: ModelChoice) async {
        guard !model.draws, ready, !busy, !updatingEngine, loadedModel == nil else { return }
        loadingModel = model.id
        defer { loadingModel = nil }
        let release = engine(for: model)
        if !engines.has(release) {
            loadStatus = "Downloading the engine \(release.label)…"
            log(loadStatus)
            do { try await engines.download(release) } catch { return fail("The engine's download", error) }
        }
        loadStatus = lastEngine == release.id ? "Loading model…" : "Preparing the GPU kernels. Only the first launch takes this long…"
        log("Loading \(model.id) with \(release.label)")
        let start = ContinuousClock.now
        do {
            efforts = try await trying(release, for: model) { try await engine.load(cache.engineName(model), library: $0) }
            loadedModel = model.id
            lastEngine = release.id
            log("Model ready in \((ContinuousClock.now - start).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))")
        } catch {
            // A load that failed half way leaves part of a model: unloaded, another load may be tried.
            let cleared = (try? await engine.unload()) != nil
            fail("The load", error, advice: cleared ? "" : "\n\nQuit and reopen Lisa to try again.")
        }
    }

    /// Start an engine. An update that fails to load, or takes the app down, is forgotten: the next launch runs the app's
    /// own engine.
    private func trying<T: Sendable>(_ release: EngineRelease, for model: ModelChoice, _ load: (URL) async throws -> T) async throws -> T {
        let update = savedUpdate(release.name)
        if release != model.engine { saveUpdate(nil, release.name) }
        let result = try await load(engines.library(release))
        runningEngines[model.id] = release
        if release != model.engine { saveUpdate(update, release.name) }
        return result
    }
    /// Have the engine that draws, when it is in use, and see whether it edits images. The one that runs stays until its
    /// model is unloaded.
    private func checkEditing() async {
        guard let model = imageModel else { return }
        let release = runningEngines[model.id] ?? engine(for: model)
        if drawing, !engines.has(release) {
            log("Downloading the engine \(release.label)")
            do { try await engines.download(release) } catch { return log("The download failed: \(error.localizedDescription)") }
        }
        canEdit = model.edits && engines.has(release) && Painter.edits(engines.library(release))
    }
    /// Put a drawn image in the message, to say what to change in it.
    func editDrawing(_ name: String) {
        draws = true
        if !draftImages.contains(name) { edit { $0.draftImages = ($0.draftImages ?? []) + [name] } }
    }
    /// The engine that draws starts with the first image.
    private func startPainter() async throws {
        guard let model = imageModel else { throw LisaError("The model that draws is not installed.") }
        guard runningEngines[model.id] == nil else { return }
        // One model in memory at a time: the one to chat with, or another that draws, goes first.
        await unloadChat()
        await unloadPainter(keeping: model)
        if loadedModel != nil || models.contains(where: { $0.draws && runningEngines[$0.id] != nil }) {
            throw LisaError("The model in memory could not be unloaded. Quit and reopen Lisa to draw with \(model.name).")
        }
        let release = engine(for: model)
        if !engines.has(release) {
            log("Downloading the engine \(release.label)")
            try await engines.download(release)
        }
        log("Loading \(model.id) with \(release.label)")
        try await trying(release, for: model) { try await painter.load(cache.engineName(model), library: $0) }
        await checkEditing()
    }

    func startDownload(_ model: ModelChoice) {
        guard downloading == nil else { return }
        downloading = model.id; downloadProgress = 0
        log("Downloading \(model.id)")
        download = Task {
            do { try await cache.download(model) { downloadProgress = $0 }; log("Downloaded \(model.id)") }
            catch where Task.isCancelled { log("Download paused") }
            catch { fail("The download", error) }
            downloading = nil
            refreshModels()
            // Out of this task, whose late cancel must not reach the load.
            if !model.draws, local.contains(model.id), loadedModel == nil, !drawing { Task { await load(model) } }
        }
    }
    /// What arrived stays on disk: the next download continues it.
    func pauseDownload() { download?.cancel() }

    // MARK: Replies

    func send() {
        guard canSend else { return }
        let choice = draftImages.isEmpty ? max(imageSize, 0) : editSize, size = Drawing.sizes[min(max(choice, 0), Drawing.sizes.count - 1)]
        var new: Drawing?
        if drawing { new = Drawing(width: size.width, height: size.height, side: choice < 0 ? Drawing.sides[min(-choice, Drawing.sides.count) - 1].side : nil) }
        let turn = Turn(user: draft.trimmed, images: draftImages, drawing: new)
        edit { $0.draft = ""; $0.draftImages = nil }
        ask(turn)
    }
    /// Ask again for a reply that was stopped.
    func retry() {
        guard let turn = turns.last, !turn.complete, canRetry(turn) else { return }
        update(activeID) { $0.turns.removeLast() }
        ask(Turn(user: turn.user, images: turn.images, drawing: turn.drawing))
    }
    /// Another image from the same prompt, at the same size.
    func redraw(_ turn: Turn) {
        guard canRetry(turn), let old = turn.drawing else { return }
        ask(Turn(user: turn.user, images: turn.images, drawing: Drawing(width: old.width, height: old.height, side: old.side)))
    }
    func stop() { reply?.cancel() }

    private func ask(_ turn: Turn) {
        guard let files, let chat = current else { return }
        speech.stop()
        let request = Engine.Request(chat: chat.id, system: chat.system, effort: efforts.contains(effort) ? effort : "",
                                     history: chat.turns.filter { $0.complete && $0.drawing == nil }, message: turn, images: files.images(chat.id), web: chat.web ?? false,
                                     reasoningBudget: models.first { $0.id == loadedModel }?.reasoningBudget)
        func updateTurn(_ change: (inout Turn) -> Void) { update(chat.id) { change(&$0.turns[$0.turns.count - 1]) } }
        update(chat.id) { $0.turns.append(turn); $0.updated = .now }
        replyingID = chat.id
        drawingProgress = 0
        save()
        reply = Task {
            do {
                if let drawing = turn.drawing {
                    try await startPainter()
                    let start = ContinuousClock.now
                    for try await event in painter.draw(turn.user, drawing, images: turn.images.map { files.images(chat.id).appending(path: $0) }) {
                        switch event {
                        case .size(let width, let height): updateTurn { $0.drawing?.width = width; $0.drawing?.height = height }
                        case .progress(let done): drawingProgress = done
                        case .image(let image):
                            let name = try files.add(image, to: chat.id)
                            updateTurn { $0.drawing?.image = name }
                            log("\(turn.images.isEmpty ? "Drew" : "Edited") an image in \((ContinuousClock.now - start).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))")
                        }
                    }
                } else {
                    for try await event in engine.reply(to: request) {
                        switch event {
                        case .status(let status): replyStatus = status
                        case .log(let line): log(line)
                        case .text(let text): updateTurn { $0.assistant = text }
                        }
                    }
                }
                try Task.checkCancellation()
                updateTurn { $0.complete = true }
            } catch is CancellationError { log(turn.drawing == nil ? "Reply stopped" : "Drawing stopped") } catch { fail(turn.drawing == nil ? "The reply" : "The drawing", error) }
            replyStatus = nil; replyingID = nil
            save(chat.id)
            if speakReplies, let turn = chats.first(where: { $0.id == chat.id })?.turns.last, turn.complete, turn.drawing == nil { speech.speak(turn.assistant) }
        }
    }
}
