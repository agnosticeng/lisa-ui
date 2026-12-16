import AppKit
import CLisa
import Testing
@testable import LisaUI

@Test func markdownBlocks() {
    let blocks = MarkdownDocument("""
    ### Key Concepts:
    1. **Mass**: one
    2. Two
       - Nested

    ```swift
    let x = 1
    ```

    | Model | Size |
    | :--- | ---: |
    | Qwen | 35B |
    """).sections
    let flat = blocks.flatMap(\.blocks)
    #expect(flat.first?.kind == .header(level: 3))
    #expect(flat.compactMap(\.marker) == ["1.", "2.", "•"])
    #expect(blocks.last?.isTable == true && blocks.last?.blocks.count == 4)
    #expect(String(MarkdownDocument("1 one\n2 **two**\n3 three").sections[0].blocks[0].text.characters) == "1 one\n2 two\n3 three")
    // An open fence stays code while the reply streams.
    guard case .codeBlock = MarkdownDocument("```swift\nlet x").sections[0].blocks[0].kind else { Issue.record("not code"); return }
}

@Test func replyHidesReasoningAndSplitCharacters() {
    var reply = ReplyText(thinkClose: "</think>")
    reply.bytes += "hmm </thi".utf8
    #expect(reply.visible == nil)
    reply.bytes += "nk>\n\nCaf".utf8
    #expect(reply.visible == "Caf")
    reply.bytes.append(0xC3)
    #expect(reply.visible == "Caf")
    reply.bytes.append(0xA9)
    #expect(reply.visible == "Café" && reply.final == "Café")
    var open = ReplyText(thinkClose: "</think>")
    open.bytes += "only thoughts".utf8
    #expect(open.visible == nil && open.final == "only thoughts")
}

@Test func chatsRoundTrip() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try ChatFiles(directory: directory)
    let old = Conversation(system: "s", updated: .distantPast, turns: [Turn(user: "a", assistant: "b", complete: true)])
    let new = Conversation(system: "s", draft: "later")
    try files.save(old); try files.save(new)
    try Data("broken".utf8).write(to: directory.appending(path: "bad.json"))
    let loaded = try files.load()
    #expect(loaded.chats.map(\.id) == [new.id, old.id] && loaded.errors.count == 1)
    try files.delete(new.id)
    #expect(try files.load().chats.map(\.id) == [old.id])
}

/// A picture to tell apart from others: a disc of one color on another.
func picture(_ disc: NSColor, on ground: NSColor, side: Int = 256, as type: NSBitmapImageRep.FileType = .png) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let square = NSRect(x: 0, y: 0, width: side, height: side)
    ground.setFill(); square.fill()
    disc.setFill(); NSBezierPath(ovalIn: square.insetBy(dx: CGFloat(side) / 4, dy: CGFloat(side) / 4)).fill()
    return bitmap.representation(using: type, properties: [:])!
}

@Test @MainActor func chatsKeepTheirImages() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try ChatFiles(directory: directory), image = picture(.red, on: .white)
    var chat = Conversation(system: "s")
    #expect(!chat.hasContent)
    let sent = try files.add(image, to: chat.id), draft = try files.add(picture(.blue, on: .white, as: .jpeg), to: chat.id)
    #expect(sent.hasSuffix(".png") && draft.hasSuffix(".jpeg"))
    #expect(try files.add(image, to: chat.id) == sent)
    chat.draftImages = [draft]
    #expect(chat.hasContent && chat.title == "Image")
    chat.turns = [Turn(user: "", assistant: "b", complete: true, images: [sent])]
    try files.save(chat)
    let loaded = try files.load()
    #expect(loaded.errors.isEmpty && loaded.chats.count == 1 && loaded.chats[0].turns == chat.turns && loaded.chats[0].draftImages == [draft])
    #expect(try Data(contentsOf: files.images(chat.id).appending(path: sent)) == image)
    // Neither text nor PDF, which the engine's decoder would open.
    let page = NSView(frame: NSRect(x: 0, y: 0, width: 9, height: 9))
    for other in [Data("text".utf8), page.dataWithPDF(inside: page.bounds)] {
        #expect(throws: LisaError.self) { try files.add(other, to: chat.id) }
    }
    try files.remove(draft, from: chat.id)
    #expect(!FileManager.default.fileExists(atPath: files.images(chat.id).appending(path: draft).path))
    try files.delete(chat.id)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
}

@Test func chatsFromBeforeImagesOpen() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try ChatFiles(directory: directory)
    try Data(#"{"id":"old","system":"s","updated":0,"draft":"","turns":[{"user":"a","assistant":"b","complete":true}]}"#.utf8)
        .write(to: directory.appending(path: "old.json"))
    let loaded = try files.load()
    #expect(loaded.errors.isEmpty && loaded.chats.first?.turns == [Turn(user: "a", assistant: "b", complete: true)])
}

@Test func drawnImagesStayInTheirChat() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try ChatFiles(directory: directory)
    var chat = Conversation(system: "s"), drawing = Drawing(width: 1280, height: 736, seed: .max)
    drawing.image = try files.add(picture(.red, on: .white), to: chat.id)
    drawing.side = 1024
    chat.turns = [Turn(user: "A fox", complete: true, drawing: drawing), Turn(user: "Another", drawing: Drawing())]
    try files.save(chat)
    #expect(try files.load().chats.first?.turns == chat.turns)
    // The engine's limits, from lisa-image.h.
    for size in Drawing.sizes {
        #expect([size.width, size.height].allSatisfy { $0 % LISA_DRAW_MULTIPLE == 0 && $0 >= LISA_DRAW_SIDE_MIN && $0 <= LISA_DRAW_SIDE_MAX })
        #expect(size.width * size.height <= LISA_DRAW_AREA_MAX)
    }
}

@Test func newerEnginesAreRecognized() throws {
    let pinned = EngineRelease.text
    // Each package has its own releases, listed together: only the engine's own count, and the highest version wins.
    func answer(_ version: String, digest: String) -> Data {
        let releases = ["lisa-image-v0.0.12", "lisa-text-v0.0.9", "lisa-text-\(version)", "lisa-cli-v0.0.11", "v0.0.13"].map { tag in
            #"{"tag_name":"\#(tag)","assets":[{"name":"\#(tag)-macos-arm64.tar.gz","browser_download_url":"https://e.org/\#(tag)","size":5,"digest":"\#(digest)"}]}"#
        }
        return Data("[\(releases.joined(separator: ","))]".utf8)
    }
    let digest = String(repeating: "ab", count: 32), newer = try pinned.latest(in: answer("v0.0.10", digest: "sha256:" + digest))
    #expect(newer.version == "v0.0.10" && newer.url.lastPathComponent == "lisa-text-v0.0.10" && newer.sha256 == digest && newer.size == 5 && newer.isNewer(than: pinned) && !pinned.isNewer(than: newer) && !pinned.isNewer(than: pinned))
    #expect(throws: LisaError.self) { try pinned.latest(in: answer("v0.0.10", digest: "")) }
    #expect(try pinned.latest(in: answer("../x", digest: "sha256:" + digest)).version == "v0.0.9")
    #expect(try EngineRelease.image.latest(in: answer("v0.0.10", digest: "sha256:" + digest)).version == "v0.0.12")
    #expect(throws: LisaError.self) { try pinned.latest(in: Data("[]".utf8)) }
    #expect(!newer.isNewer(than: .image))
    // The one installed before this version of the app does not count as this one.
    let engines = EngineFiles(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), local: [:])
    defer { try? FileManager.default.removeItem(at: engines.directory) }
    let old = EngineRelease(name: "lisa-text", version: "v0.0.1", url: pinned.url, sha256: digest, size: 0)
    try FileManager.default.createDirectory(at: engines.library(old), withIntermediateDirectories: true)
    #expect(engines.has(old) && !engines.has(pinned))
}

@Test func engineInterfaceMayOnlyGrow() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/CLisa/lisa.h")
    let header = try String(contentsOf: root, encoding: .utf8), ours = EngineInterface(header: header)
    func fits(_ old: String, _ new: String) -> Bool {
        let changed = header.replacing(old, with: new)
        #expect(changed != header)
        return EngineInterface(header: changed).extends(ours)
    }
    #expect(ours.extends(ours) && !EngineInterface(header: "").extends(ours) && !ours.extends(EngineInterface(header: "")))
    #expect(fits("int lisa_ctx(void);", "int lisa_ctx(void); // changed; comment\nint lisa_new(int a);"))
    #expect(fits("} lisa_chat;", "    const char *video_open;\n} lisa_chat;"))
    #expect(!fits("int lisa_ctx(void);", "long lisa_ctx(void);"))
    #expect(!fits("} lisa_config;", "    int more;\n} lisa_config;"))
    #expect(!fits("    const char *name;            // model name", "    int more; const char *name; // model name"))
    #expect(!fits("LISA_STEP = 16", "LISA_STEP = 32"))
    // The header of the engine that draws, whose declarations are in an extern "C" block for C++.
    let drawing = try String(contentsOf: root.deletingLastPathComponent().appending(path: "lisa-image.h"), encoding: .utf8), draws = EngineInterface(header: drawing)
    #expect(draws.extends(draws) && !draws.extends(ours))
    #expect(EngineInterface(header: drawing.replacing("const char *lisa_draw_error(void);", with: "const char *lisa_draw_error(void); int lisa_draw_new(void);")).extends(draws))
    #expect(!EngineInterface(header: drawing.replacing("    void *ctx;\n", with: "    void *ctx; int more;\n")).extends(draws))
}

@Test func engineArchiveIsChecked() async throws {
    let engines = EngineFiles(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), local: [:])
    await #expect(throws: LisaError.self) { try await engines.install(.text, archive: Data("not it".utf8)) }
    #expect(!engines.has(.text) && !FileManager.default.fileExists(atPath: engines.directory.path))
    // An archive as lisa-c releases them: the static library beside the one the app loads stays in it.
    defer { try? FileManager.default.removeItem(at: engines.directory) }
    let folder = engines.directory.appending(path: "archive/lisa-text"), file = engines.directory.appending(path: "archive/engine.tar.gz")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for name in ["liblisa-text.dylib", "liblisa-text.a", "lisa.h", "LICENSE"] { try Data(name.utf8).write(to: folder.appending(path: name)) }
    let tar = try Process.run(URL(filePath: "/usr/bin/tar"), arguments: ["-czf", file.path, "-C", folder.deletingLastPathComponent().path, "lisa-text"])
    tar.waitUntilExit()
    let archive = try Data(contentsOf: file), release = EngineRelease(name: "lisa-text", version: "v0.0.9", url: file, sha256: sha256(archive), size: 0)
    try await engines.install(release, archive: archive)
    #expect(try Set(FileManager.default.contentsOfDirectory(atPath: engines.library(release).deletingLastPathComponent().path)) == ["liblisa-text.dylib", "lisa.h", "LICENSE"])
}

/// Against a local stand-in for the Hugging Face API (Tests/hub.py).
@Test(.enabled(if: ProcessInfo.processInfo.environment["LISA_HUB_TEST"] != nil))
func downloadResumesAndLinks() async throws {
    let hub = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: hub) }
    let cache = ModelCache(hub: hub, endpoint: URL(string: ProcessInfo.processInfo.environment["LISA_HUB_TEST"]!)!, piece: 700_000)
    let model = ModelChoice(repo: "org/m", quantization: "Q4", name: "", features: [], detail: "", size: 0, vision: ("mmproj-BF16.gguf", 0), memory: 0, engine: .text)
    #expect(!cache.has(model))
    // hub.py serves each shard as 3,000,000 repetitions of its digit; the first 1,000,000 bytes are already here.
    let blob = Data(repeating: UInt8(ascii: "1"), count: 3_000_000)
    let blobs = hub.appending(path: "models--org--m/blobs")
    try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
    try blob.prefix(1_000_000).write(to: blobs.appending(path: sha256(blob) + ".incomplete"))
    try await cache.download(model) { _ in }
    #expect(cache.has(model))
    let file = hub.appending(path: "models--org--m/snapshots/abc123/Q4/m-00001-of-00002.gguf")
    #expect(try Data(contentsOf: file) == blob)
    // A model from before images lacks one file: it still counts as here, and only that file is fetched.
    let vision = hub.appending(path: "models--org--m/snapshots/abc123/mmproj-BF16.gguf"), bytes = try Data(contentsOf: vision)
    #expect(cache.hasVision(model) && bytes == Data(repeating: UInt8(ascii: "v"), count: 1_000_000))
    for path in [vision, vision.resolvingSymlinksInPath()] { try FileManager.default.removeItem(at: path) }
    #expect(cache.has(model) && !cache.hasVision(model))
    var fractions: [Double] = []
    try await cache.download(model) { fractions.append($0) }
    #expect(cache.has(model) && fractions == [0, 0.7])
    #expect(try Data(contentsOf: vision) == bytes)
    // A model made of listed files, in several folders.
    try FileManager.default.removeItem(at: hub)
    var painter = ModelChoice(repo: "org/p", quantization: "", name: "", features: [], detail: "", size: 0, vision: nil, memory: 0, engine: .image,
                              files: ["Q4/m-00002-of-00002.gguf", "mmproj-BF16.gguf"])
    #expect(!cache.has(painter))
    try await cache.download(painter) { _ in }
    #expect(cache.has(painter) && painter.id == "org/p")
    #expect(try FileManager.default.contentsOfDirectory(atPath: hub.appending(path: "models--org--p/blobs").path).count == 2)
    painter.files.append("missing")
    #expect(!cache.has(painter))
    await #expect(throws: LisaError.self) { try await cache.download(painter) { _ in } }
}

/// One conversation with the real model.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LISA_MODEL_TEST"] != nil))
func conversation() async throws {
    let engine = Engine(), model = ModelChoice.all[0]
    // The published engine, downloaded as the app does.
    let engines = EngineFiles(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: engines.directory) }
    if !engines.has(model.engine) { try await engines.download(model.engine) }
    #expect(try await engine.load(model.id, library: engines.library(model.engine)).contains("off"))
    let files = try ChatFiles(directory: engines.directory.appending(path: "chats"))
    func ask(_ chat: String, _ history: [Turn], _ message: String, images: [String] = [], effort: String) async throws -> (text: String, logs: [String]) {
        var text = "", logs: [String] = []
        let request = Engine.Request(chat: chat, system: "Answer briefly.", effort: effort, history: history,
                                     message: Turn(user: message, images: images), images: files.images("images"))
        for try await event in engine.reply(to: request) {
            if case .text(let t) = event { text = t }
            if case .log(let l) = event { logs.append(l); print(l) }
        }
        print("> \(message)\n\(text)")
        return (text, logs)
    }
    let first = try await ask("a", [], "My name is Zoé. Say hello to me by name.", effort: "off")
    #expect(first.text.contains("Zo") && !first.text.contains("think>"))
    let history = [Turn(user: "My name is Zoé. Say hello to me by name.", assistant: first.text, complete: true)]
    // Continues the session, then the same from the stored text in a rebuilt one.
    for chat in ["a", "b"] {
        let next = try await ask(chat, history, "What is my name?", effort: "off")
        #expect(next.text.contains("Zo"))
    }
    let reasoned = try await ask("c", [], "What is 17 * 23?", effort: "low")
    #expect(reasoned.text.contains("391") && !reasoned.text.contains("think>"))
    // Cancelling the reader stops the reply, and the engine answers again.
    let stopped = Task {
        var last = ""
        for try await event in engine.reply(to: .init(chat: "d", system: "", effort: "off", history: [], message: Turn(user: "Count from 1 to 500."))) {
            if case .text(let text) = event { last = text; withUnsafeCurrentTask { $0?.cancel() } }
        }
        return last
    }
    #expect(try await !stopped.value.contains("500"))
    #expect(try await ask("d", [], "Say OK.", effort: "off").text.contains("OK"))

    // Two images and a follow-up, continuing the session and in a rebuilt one, which sends them again.
    let images = [try files.add(picture(.red, on: .white), to: "images"), try files.add(picture(.blue, on: .yellow, side: 900, as: .jpeg), to: "images")]
    let question = "What color is the disc in the first image, and in the second?"
    let seen = try await ask("e", [], question, images: images, effort: "off")
    #expect(seen.text.lowercased().contains("red") && seen.text.lowercased().contains("blue"))
    let looked = [Turn(user: question, assistant: seen.text, complete: true, images: images)]
    for chat in ["e", "f"] {
        let next = try await ask(chat, looked, "And what color is the background of the second image?", effort: "off")
        #expect(next.text.lowercased().contains("yellow"))
        // 64 tokens of the first image and 784 of the second: only a rebuilt prompt holds them.
        let read = try #require(next.logs.last?.firstMatch(of: #/Read (\d+) tokens/#).flatMap { Int($0.1) })
        #expect((read > 64 + 784) == (chat == "f"))
    }
    // An image that cannot be read fails its message alone.
    try Data("broken".utf8).write(to: files.images("images").appending(path: "bad.png"))
    await #expect(throws: LisaError.self) { try await ask("g", [], "What is this?", images: ["bad.png"], effort: "off") }
    #expect(try await ask("f", looked, "What color is the first disc?", effort: "off").text.lowercased().contains("red"))
}

/// An image drawn by the real model, and one stopped, with the published engine.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LISA_MODEL_TEST"] != nil))
func drawsAndStops() async throws {
    let painter = Painter(), model = try #require(ModelChoice.all.first { $0.draws })
    let engines = EngineFiles(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: engines.directory) }
    try await engines.download(model.engine)
    await #expect(throws: LisaError.self) { try await painter.load("no/such-model", library: engines.library(model.engine)) }
    try await painter.load(model.id, library: engines.library(model.engine))
    func draw(_ drawing: Drawing) async throws -> (image: Data?, steps: [Double]) {
        var image: Data?, steps: [Double] = []
        for try await event in painter.draw("A plain solid red circle on a white background", drawing) {
            switch event { case .image(let data): image = data; case .progress(let done): steps.append(done); case .size: break }
        }
        return (image, steps)
    }
    let small = Drawing(width: 512, height: 256, seed: 1), first = try await draw(small)
    let bitmap = try #require(first.image.flatMap(NSBitmapImageRep.init(data:)))
    #expect(bitmap.pixelsWide == 512 && bitmap.pixelsHigh == 256 && first.steps.count == 9 && first.steps == first.steps.sorted())
    let middle = try #require(bitmap.colorAt(x: 256, y: 128)?.usingColorSpace(.sRGB))
    #expect(middle.redComponent > 0.6 && middle.greenComponent < 0.4)
    // Stopped at its first step, the engine draws again, and the same request gives the same image.
    let stopped = Task {
        var steps = 0
        for try await event in painter.draw("A fox", Drawing()) {
            if case .image = event { Issue.record("not stopped") }
            steps += 1
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return steps
    }
    _ = try? await stopped.value
    #expect(try await draw(small).image == first.image)
    await #expect(throws: LisaError.self) { try await draw(Drawing(width: 500, height: 500)) }

    // Editing, with an engine that does it (LISA_IMAGE_ENGINE for a local build): the shape is the image's own.
    let file = engines.directory.appending(path: "wide.png")
    try #require(first.image).write(to: file)
    func edit(_ prompt: String, _ files: [URL], _ drawing: Drawing) async throws -> NSBitmapImageRep? {
        var image: Data?, size = (0, 0)
        for try await event in painter.draw(prompt, drawing, images: files) {
            switch event { case .image(let data): image = data; case .size(let w, let h): size = (w, h); case .progress: break }
        }
        let bitmap = image.flatMap(NSBitmapImageRep.init(data:))
        #expect(drawing.side == nil || bitmap.map { ($0.pixelsWide, $0.pixelsHigh) == size } == true)
        return bitmap
    }
    guard Painter.edits(engines.library(model.engine)) else {
        await #expect(throws: LisaError.self) { try await edit("Make the circle blue", [file], small) }
        return
    }
    let blue = try #require(try await edit("Make the red circle blue. Keep everything else.", [file], Drawing(seed: 1, side: 512)))
    #expect(blue.pixelsWide > blue.pixelsHigh)
    let center = try #require(blue.colorAt(x: blue.pixelsWide / 2, y: blue.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    #expect(center.blueComponent > 0.5 && center.redComponent < 0.5)
    let broken = engines.directory.appending(path: "broken.png")
    try Data("broken".utf8).write(to: broken)
    await #expect(throws: LisaError.self) { try await edit("Combine them", [file, broken], small) }
    #expect(try await draw(small).image == first.image)
}

@Test func highlightColorsCodeAndKeepsItsText() {
    func tokens(_ code: String, _ language: String) -> [String] {
        let colored = Highlight.color(code, language: language)
        #expect(String(colored.characters) == code)
        return colored.runs.compactMap { run in
            let token = Highlight.Token.allCases.first { Highlight.color(of: $0) == run.foregroundColor }
            return token.map { "\($0):\(String(colored[run.range].characters))" }
        }
    }
    #expect(tokens("let n = 42 // if é 👩‍💻\nx.default = URL(\"a // b\")", "swift")
        == ["keyword:let", "number:42", "comment:// if é 👩‍💻", "call:URL", "string:\"a // b\""])
    #expect(tokens("def f(x): # no\n  return 'a#b'", "python") == ["keyword:def", "call:f", "comment:# no", "keyword:return", "string:'a#b'"])
    #expect(tokens("SELECT a FROM t -- all", "sql") == ["keyword:SELECT", "keyword:FROM", "comment:-- all"])
    #expect(tokens("<a href=\"x\">it's</a>", "html") == ["keyword:<a", "string:\"x\"", "keyword:</a"])
    #expect(tokens("fn f<'a>(x: &'a str, y: &'a str)", "rust") == ["keyword:fn"])
    #expect(tokens("if 1", "text").isEmpty)
    // Still streaming.
    #expect(tokens("/* open\nlet", "c") == ["comment:/* open\nlet"])
    let long = String(repeating: "let value = call(\"text\", 12) // note\n", count: 750)
    let time = ContinuousClock().measure { _ = Highlight.color(long, language: "swift") }
    print("highlight \(long.utf16.count) characters: \(time)")
}
