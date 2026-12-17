import CLisa
import Foundation
import LisaWeb

struct LisaError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The lisa engine. It holds one model at a time and one session: the conversation on screen.
actor Engine {
    enum Event: Sendable {
        /// What the reply is doing before its first visible word.
        case status(String)
        /// The whole reply so far, without its reasoning.
        case text(String)
        case log(String)
    }
    struct Request: Sendable {
        var chat, system: String
        /// One of the model's reasoning efforts; empty for its default.
        var effort: String
        /// The finished turns before this message.
        var history: [Turn]
        var message: Turn
        /// The folder of the turns' images.
        var images = URL(filePath: "/")
        /// Whether the model may use the web for this reply.
        var web = false
        /// The most tokens the model reasons before each part of the reply, nil for no limit.
        var reasoningBudget: Int?
    }
    /// What the session holds. A request that continues it only adds its message.
    private struct Held: Equatable { var chat, system, effort: String; var turns: Int; var web = false }

    /// Engine calls block, so they run on a queue of their own instead of Swift's shared threads.
    private let queue = DispatchSerialQueue(label: "lisa.engine", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var api = lisa_api()
    private var format: ChatFormat?
    private var session: Int32 = -1
    private var held: Held?
    /// The tokens of the images the engine keeps, by name: those of the conversation in the session.
    private var images: [String: [Int32]] = [:]
    private let web: Web
    /// The pages the conversation in the session knows by number.
    private var visit = WebVisit()
    init(web: Web = .live) { self.web = web }

    private var failure: LisaError { LisaError(api.error().map { String(cString: $0) } ?? "The engine failed.") }

    /// Load a model, by path or Hugging Face cache id, with the engine in `library`. Returns the efforts the model
    /// offers, the default first.
    func load(_ model: String, library: URL) throws -> [String] {
        if let problem = lisa_open(library.path, &api) { throw LisaError("The engine does not fit this app: \(String(cString: problem))") }
        let status = model.withCString { name in
            var config = lisa_config()
            config.model = name
            config.sessions = 1
            return api.load(&config)
        }
        guard status == 0, let info = api.info()?.pointee else { throw failure }
        let format = ChatFormat(info: info, api: api)
        self.format = format
        return format.efforts
    }

    /// The model gone and its memory given back, for another load. The session and the images' tokens go with it.
    func unload() throws {
        guard let unload = api.unload else { throw LisaError("This version of the engine keeps its model until Lisa quits. Update it in Models, or quit and reopen Lisa.") }
        unload()
        format = nil; session = -1; held = nil; images = [:]; visit = WebVisit()
    }

    /// The stream ends when the reply is complete. Cancelling the task that reads it stops the reply.
    nonisolated func reply(to request: Request) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { stream in
            let task = Task {
                do { try await run(request) { stream.yield($0) }; stream.finish() } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    /// A user's message as tokens, its images before its text.
    private func user(_ turn: Turn, _ request: Request, _ format: ChatFormat) throws -> [Int32] {
        var pictures: [[Int32]] = []
        for name in turn.images {
            try Task.checkCancellation()
            if images[name] == nil { images[name] = try image(request.images.appending(path: name)) }
            pictures.append(images[name]!)
        }
        return format.user(turn.user, images: pictures)
    }
    /// The engine keeps the image until image_free. These tokens have no text: never pass them to lisa_piece.
    private func image(_ file: URL) throws -> [Int32] {
        guard api.info()?.pointee.image_open != nil else { throw LisaError("This model reads text only.") }
        let data = try Data(contentsOf: file)
        var tokens = [Int32](repeating: 0, count: LISA_IMAGE_ROWS)
        let count = data.withUnsafeBytes { api.image($0.baseAddress, $0.count, &tokens) }
        guard count >= 0 else { throw failure }
        return Array(tokens.prefix(Int(count)))
    }

    private func run(_ request: Request, emit: (Event) -> Void) async throws {
        guard let format else { throw LisaError("No model is loaded.") }
        let thinkClose = request.effort == "off" ? nil : format.thinkClose
        let wanted = Held(chat: request.chat, system: request.system, effort: request.effort, turns: request.history.count, web: request.web)
        var visit = held == wanted ? self.visit : WebVisit(), message = request.message
        if request.web {
            guard format.callsTools else { throw LisaError("This model cannot use the web.") }
            message.user += visit.start(message.user)
        }
        let question = try user(message, request, format) + format.reply(request.effort)
        let context = Int(api.ctx())
        let room = min(8192, context / 4) // kept free for the reply

        // The session keeps the reasoning of its own replies. A rebuilt one has only their visible text.
        var prompt = format.closeReply + question
        let continues = held == wanted && Int(api.len(session)) + prompt.count + room <= context
        held = nil // until the reply is complete: a stopped one leaves half a turn in the session
        if !continues {
            if session >= 0 { api.free(session) }
            session = api.session()
            guard session >= 0 else { throw failure }
            var sampler = format.info.sampler
            api.sample(session, &sampler)
            let head = format.system(request.system, effort: request.effort, web: request.web)
            var turns: [[Int32]] = [], used = head.count + question.count + room, names = Set(request.message.images)
            guard used <= context else { throw LisaError("The message is too long: it takes \(question.count) tokens of a context of \(context).") }
            for turn in request.history.reversed() {
                let tokens = try user(turn, request, format) + format.finished(turn.assistant)
                used += tokens.count
                guard used <= context else { break }
                turns.append(tokens)
                names.formUnion(turn.images)
            }
            for (name, tokens) in images where !names.contains(name) {
                api.image_free(tokens)
                images[name] = nil
            }
            if turns.count < request.history.count {
                emit(.log("The conversation is longer than the context: its first \(request.history.count - turns.count) turns are left out"))
            }
            prompt = head + turns.reversed().joined() + question
        }

        // Each pass ends with the reply, or with calls whose results start the next one.
        for pass in 0... {
            let text = try write(after: prompt, format, thinkClose, web: request.web, budget: request.reasoningBudget, emit: emit)
            let calls = request.web ? format.calls(in: text) : []
            guard !calls.isEmpty else {
                emit(.text(visit.signed(text)))
                break
            }
            // The first refusal tells the model to answer; one that goes on calling has nothing to say.
            guard pass < WebVisit.most + 2 else { throw LisaError("Lisa found no answer on the web. Try a more specific question.") }
            prompt = format.closeReply
            emit(.text(""))
            for (i, call) in calls.enumerated() {
                let result = try await visit.run(call.name, { call.arguments[$0] }, on: web) { emit(.status($0)) }
                // Another reply may have started meanwhile, if this one was stopped.
                try Task.checkCancellation()
                emit(.log("Web: \(call.name) \(call.arguments.values.sorted().joined(separator: ", ")): \(result.count) characters"))
                let left = context - Int(api.len(session)) - prompt.count - room - 64 * (calls.count - i)
                prompt += format.result(result, most: max(left, 64))
            }
            prompt += format.reply(request.effort)
            guard Int(api.len(session)) + prompt.count < context else { throw LisaError("This conversation is too long to go on. Start a new chat.") }
        }
        self.visit = visit
        held = wanted
        held?.turns += 1
    }

    /// Runs the prompt and what the model writes after it, up to the end of its turn. Returns that without its reasoning.
    private func write(after prompt: [Int32], _ format: ChatFormat, _ thinkClose: String?, web: Bool, budget: Int?, emit: (Event) -> Void) throws -> String {
        let clock = ContinuousClock(), start = clock.now
        // In the engine's own pieces, so that a long prompt can be stopped and shows its progress.
        for from in stride(from: 0, to: prompt.count, by: LISA_PROMPT_ROWS) {
            try Task.checkCancellation()
            if from > 0 { emit(.status("Reading… \(from * 100 / prompt.count)%")) }
            let piece = Array(prompt[from...].prefix(LISA_PROMPT_ROWS))
            guard api.append(session, piece, Int32(piece.count)) == 0 else { throw failure }
        }
        if thinkClose != nil { emit(.status("Thinking…")) }

        var reply = ReplyText(thinkClose: thinkClose, toolOpen: web ? format.toolOpen : nil)
        var reasoned = 0
        var tokens = [Int32](repeating: 0, count: LISA_STEP)
        var first: ContinuousClock.Instant?, shown = start
        var total = 0, timed = 0, ended = false
        while !ended {
            try Task.checkCancellation()
            var gained: Int32 = 0
            guard api.decode(1, &session, nil, &tokens, &gained) == 0 else { throw failure }
            for token in tokens.prefix(Int(gained)) {
                ended = api.eog(token) != 0
                if ended { break }
                reply.bytes += format.bytes(of: token)
                total += 1
                if reply.reasoning { reasoned += 1 }
            }
            // The reasoning ends with its budget: the model then writes what it reasoned toward. lisa_decode has put its
            // tokens in the session, and the next one follows what is appended.
            if let thinkClose, let budget, reasoned >= budget, reply.reasoning {
                let close = format.tokens(thinkClose + "\n", special: true)
                guard api.append(session, close, Int32(close.count)) == 0 else { throw failure }
                reply.bytes += Array((thinkClose + "\n").utf8)
                emit(.log("Reasoning stopped after \(reasoned) tokens"))
            }
            if first == nil { first = clock.now } else { timed += Int(gained) }
            if clock.now - shown > .milliseconds(50), let text = reply.visible {
                emit(.text(text))
                shown = clock.now
            }
        }
        let reading = ((first ?? start) - start) / .seconds(1), writing = (clock.now - (first ?? start)) / .seconds(1)
        emit(.log(String(format: "Read %d tokens, first token after %.2f s; wrote %d tokens at %.0f tokens/s",
                         prompt.count, reading, total, Double(timed) / max(writing, 0.001))))
        return reply.final
    }
}

/// The reply's bytes as they arrive. Tokens may split a UTF-8 character.
struct ReplyText {
    var bytes: [UInt8] = []
    private let close: [UInt8]
    private let toolOpen: String?
    /// With toolOpen, the calls of tools stay out of the visible text.
    init(thinkClose: String?, toolOpen: String? = nil) { close = Array((thinkClose ?? "").utf8); self.toolOpen = toolOpen }

    /// The text to show so far; nil while the model reasons.
    var visible: String? {
        guard let start = close.isEmpty ? 0 : bytes.firstRange(of: close)?.upperBound else { return nil }
        // A character whose last bytes are still to come decodes as U+FFFD: hold it back.
        var text = Self.text(bytes[start...]).replacing(#/\u{FFFD}+$/#, with: "")
        if let toolOpen {
            if let call = text.range(of: toolOpen) { text = String(text[..<call.lowerBound]).trimmed }
            // Its first characters may be all that arrived.
            else if let part = (1..<toolOpen.count).reversed().first(where: { text.hasSuffix(toolOpen.prefix($0)) }) { text.removeLast(part) }
        }
        return text.isEmpty ? nil : text
    }
    /// Whether the model is still reasoning: its reasoning's close has not come.
    var reasoning: Bool { !close.isEmpty && bytes.firstRange(of: close) == nil }
    /// The finished reply. One that never left its reasoning shows that.
    var final: String { Self.text(bytes[(bytes.firstRange(of: close)?.upperBound ?? 0)...]) }

    private static func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes.drop { " \r\n".utf8.contains($0) }, as: UTF8.self) }
}

/// The model's conversation format as tokens. Message text never matches control tokens.
private struct ChatFormat {
    let info: lisa_chat
    let api: lisa_api

    var thinkClose: String? { info.think_open == nil ? nil : info.think_close.map { String(cString: $0) } }
    var efforts: [String] {
        guard let list = info.efforts else { return [] }
        return (0...).lazy.map { list[$0] }.prefix { $0 != nil }.map { String(cString: $0!) }
    }
    /// Follows the turn-ending token the model wrote.
    var closeReply: [Int32] { template(info.close.2) }

    /// The models this app knows how to give tools.
    var callsTools: Bool { info.tool_style == Int32(LISA_TOOLS_XML) && info.tools_intro != nil && info.tools_outro != nil && info.tool_open != nil }
    var toolOpen: String? { info.tool_open.map { String(cString: $0) } }
    private var schemas: String {
        WebVisit.schemas.map { (info.tools_bare != 0 ? $0 : "{\"type\": \"function\", \"function\": \($0)}") + "\n" }.joined()
    }
    func calls(in text: String) -> [(name: String, arguments: [String: String])] {
        var bytes = Array(text.utf8CString), calls = [lisa_call](repeating: lisa_call(), count: 8)
        return bytes.withUnsafeMutableBufferPointer { text in
            // The names and values point into the text.
            (0..<Int(api.calls_for(text.baseAddress, &calls, 8, schemas))).map { i in
                var arguments: [String: String] = [:]
                for name in ["source", "query", "language", "number", "place", "from", "to", "amount", "country", "year"] { arguments[name] = lisa_argument(&calls[i], name).map { String(cString: $0) } }
                return (String(cString: calls[i].name), arguments)
            }
        }
    }
    /// What a tool returned, at most `most` tokens of it. It is plain text: no markup in it reaches the model as such.
    func result(_ text: String, most: Int) -> [Int32] { template(info.open.3) + tokens(text).prefix(most) + template(info.close.3) }

    func system(_ text: String, effort: String, web: Bool = false) -> [Int32] {
        let effort = effort.isEmpty ? efforts.first : effort
        let line = info.effort.flatMap { format in effort.map { String(cString: format).replacing("%s", with: $0) } } ?? ""
        let start = template(info.start)
        if line.isEmpty, text.isEmpty, !web { return start }
        var body = tokens(line, special: true) + tokens(text)
        if web {
            body += tokens((text.isEmpty ? "" : "\n\n") + WebVisit.policy())
            body += template(info.tools_intro) + tokens(schemas) + template(info.tools_outro)
        }
        return start + template(info.open.0) + body + template(info.close.0)
    }
    func user(_ text: String, images: [[Int32]]) -> [Int32] {
        template(info.open.1) + images.flatMap { template(info.image_open) + $0 + template(info.image_close) } + tokens(text) + template(info.close.1)
    }
    /// The start of a reply, for the model to continue.
    func reply(_ effort: String) -> [Int32] { template(api.reply(effort == "off" ? 1 : 0)) }
    /// An earlier reply, its reasoning left out. It closes as a user message does: the turn-ending token, then a newline.
    func finished(_ text: String) -> [Int32] { reply("off") + tokens(text) + template(info.close.1) }

    func bytes(of token: Int32) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 512)
        let count = api.piece(token, &buffer, 512)
        return buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }
    }
    private func template(_ text: UnsafePointer<CChar>?) -> [Int32] { text.map { tokens(String(cString: $0), special: true) } ?? [] }
    func tokens(_ text: String, special: Bool = false) -> [Int32] {
        let length = text.utf8.count
        func fill(_ capacity: Int) -> (count: Int, tokens: [Int32]) {
            var out = [Int32](repeating: 0, count: capacity)
            let count = Int(api.tokenize(text, Int32(length), special ? 1 : 0, &out, Int32(capacity)))
            return (count, Array(out.prefix(count)))
        }
        let (count, tokens) = fill(length + 16)
        return count > length + 16 ? fill(count).tokens : tokens
    }
}
