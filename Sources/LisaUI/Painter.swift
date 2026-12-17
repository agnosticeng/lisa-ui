import CLisa
import Foundation

/// What to draw a message's prompt with. The same prompt, size and seed give the same image.
struct Drawing: Codable, Equatable, Sendable {
    var width = Drawing.sizes[0].width, height = Drawing.sizes[0].height
    var seed = UInt32.random(in: 0...UInt32.max)
    /// The image's name in the conversation's folder, once it is drawn.
    var image: String?
    /// Keep the proportions of the first image being edited, at about this side; the size above follows. nil: as above.
    var side: Int?

#if os(iOS)
    /// An iPhone or iPad draws 1024 x 1024 pixels at most (LISA_DRAW_AREA_MAX_IOS); 512 x 512 first, which an iPhone 15 Pro
    /// draws in about 40 s, and 1024 x 1024 in about three minutes.
    static let sizes: [(name: String, width: Int, height: Int)] = [
        ("Small square", 512, 512), ("Square", 1024, 1024), ("Landscape", 1216, 832), ("Portrait", 832, 1216),
    ]
    static let sides: [(name: String, side: Int)] = [("Same shape", 1024)]
#else
    static let sizes: [(name: String, width: Int, height: Int)] = [
        ("Square", 1024, 1024), ("Landscape", 1280, 736), ("Portrait", 736, 1280), ("Large square", 2048, 2048),
    ]
    /// For an edited image that keeps its proportions.
    static let sides: [(name: String, side: Int)] = [("Same shape", 1024), ("Same shape, large", 2048)]
#endif
}

/// The engine that draws images, lisa-image. It holds one model at a time and draws one image at a time.
actor Painter {
    /// The most images one request edits.
    static let most = Int(LISA_DRAW_IMAGES_MAX)
    enum Event: Sendable {
        /// The size it draws at, when that comes from an image.
        case size(width: Int, height: Int)
        /// The fraction done.
        case progress(Double)
        /// The finished image, a PNG file.
        case image(Data)
    }
    /// What the engine's callback needs while it draws.
    private final class Watch {
        let show: (Double) -> Void
        init(show: @escaping (Double) -> Void) { self.show = show }
    }

    /// Engine calls block, so they run on a queue of their own instead of Swift's shared threads.
    private let queue = DispatchSerialQueue(label: "lisa.painter", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var api = lisa_draw_api()
    private var loaded = false
    private var failure: LisaError { LisaError(api.error().map { String(cString: $0) } ?? "The image engine failed.") }

    /// Open a model with the engine in `library`: its id in the Hugging Face cache, or its folder.
    func load(_ model: String, library: URL) throws {
        if let problem = lisa_draw_open(library.path, &api) { throw LisaError("The image engine does not fit this app: \(String(cString: problem))") }
        guard api.load(model) == 0 else { throw failure }
        loaded = true
    }

    /// The model gone and its memory given back, for another load.
    func unload() throws {
        guard loaded else { return }
        guard let unload = api.unload else { throw LisaError("This version of the image engine keeps its model until Lisa quits. Update it in Models, or quit and reopen Lisa.") }
        unload()
        loaded = false
    }

    /// Whether the engine in `library` edits images: the first releases only draw.
    static func edits(_ library: URL) -> Bool {
        var api = lisa_draw_api()
        return lisa_draw_open(library.path, &api) == nil && api.edit != nil && api.fit != nil
    }

    /// Draw from a prompt, or edit `images` as it says. The stream ends with the image. Cancelling the task that reads it stops the engine after the step it is at.
    nonisolated func draw(_ prompt: String, _ drawing: Drawing, images: [URL] = []) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { stream in
            let task = Task {
                do { try await run(prompt, drawing, images) { stream.yield($0) }; stream.finish() } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ prompt: String, _ drawing: Drawing, _ images: [URL], emit: @escaping (Event) -> Void) throws {
        guard loaded else { throw LisaError("No image model is loaded.") }
        try Task.checkCancellation()
        var width = Int32(drawing.width), height = Int32(drawing.height)
        // NSData: its bytes stay where they are for the whole call.
        let files = try images.map { NSData(data: try Data(contentsOf: $0)) }
        let sources = files.map { lisa_draw_image(bytes: $0.bytes, size: $0.length) }
        if !sources.isEmpty {
            guard let fit = api.fit, api.edit != nil else { throw LisaError("This version of the image engine cannot edit images. Update it in Models.") }
            if let side = drawing.side {
                guard fit(sources, Int32(side), &width, &height) == 0 else { throw failure }
                emit(.size(width: Int(width), height: Int(height)))
            }
        }
        var pixels = [UInt8](repeating: 0, count: Int(width) * Int(height) * 4)
        let watch = Watch { emit(.progress($0)) }
        let status = prompt.withCString { text in
            var request = lisa_draw_request()
            request.prompt = text
            request.width = width; request.height = height
            request.seed = drawing.seed
            request.ctx = Unmanaged.passUnretained(watch).toOpaque()
            // Called on this thread, within this task. Reading the prompt and decoding the image count as a step each.
            request.progress = { context, step, steps in
                Unmanaged<Watch>.fromOpaque(context!).takeUnretainedValue().show(Double(step + 1) / Double(steps + 2))
                return Task.isCancelled ? 1 : 0
            }
            return withExtendedLifetime((watch, files)) {
                guard !sources.isEmpty else { return api.draw(&request, &pixels) }
                return sources.withUnsafeBufferPointer { list in
                    var edit = lisa_draw_edit_request(draw: request, images: list.baseAddress, count: Int32(list.count))
                    return api.edit(&edit, &pixels)
                }
            }
        }
        if status == 1 { throw CancellationError() }
        guard status == 0 else { throw failure }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        guard api.png(file.path, pixels, width, height) == 0 else { throw failure }
        emit(.image(try Data(contentsOf: file)))
    }
}
