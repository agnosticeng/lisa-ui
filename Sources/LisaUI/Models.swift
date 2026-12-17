import CryptoKit
import Foundation
import Metal

/// A model lisa runs, from a Hugging Face repository: GGUF files in one folder, or one at the root, for a model to chat
/// with; a list of files for one that draws.
struct ModelChoice: Identifiable {
    let repo, quantization, name: String
    let features: [String]
    let detail: String
    /// Its GGUF files and the vision file, in bytes.
    let size: Int64
    /// The file the engine reads images with, at the root of the repository; nil for a model that reads text only.
    let vision: (path: String, size: Int64)?
    /// The least memory of a device that runs it, in GiB.
    let memory: UInt64
    /// The recommended engine: the one this model was tested with. The app runs the model on it.
    let engine: EngineRelease
    /// The files a model that draws is made of; empty for one to chat with.
    var files: [String] = []
    /// The one GGUF file of a model at the root of its repository; nil for one whose files are in a folder named by
    /// the quantization.
    var file: String?
    /// Whether it runs on a phone: the iOS app offers only these.
    var phone = false
    /// The most tokens it reasons before each part of a reply (an answer, a tool call), nil for no limit.
    var reasoningBudget: Int?
    /// Other repositories whose files a model that draws also needs, each with its one `file`: they download with it.
    var parts: [ModelChoice] = []
    /// Whether a model that draws also edits pictures.
    var edits = true
    var draws: Bool { !files.isEmpty }
    /// The engine's name for it.
    var id: String { draws ? repo : "\(repo):\(quantization)" }
    var fits: Bool { ProcessInfo.processInfo.physicalMemory >= memory << 30 && ModelChoice.gpu }
#if os(iOS) && !targetEnvironment(simulator)
    /// lisa-text needs Metal 4 and an Apple9 GPU (A17 Pro, M3) on iOS. The simulator has neither: there the load fails
    /// with a message, after a download that tests the rest.
    private static let gpu = MTLCreateSystemDefaultDevice()?.supportsFamily(.apple9) ?? false
#else
    private static let gpu = true
#endif

#if os(iOS)
    static let all = everything.filter(\.phone)
#else
    static let all = everything
#endif
    private static let everything = [
        ModelChoice(repo: "unsloth/Qwen4-35B-A3B-GGUF", quantization: "UD-Q4_K_M", name: "Qwen 4 35B-A3B",
                    features: ["MoE", "MTP"], detail: "Fast chat, reasoning, code and images.", size: 36_087_409_184,
                    vision: ("mmproj-BF16.gguf", 902_822_144), memory: 32, engine: .text),
        // About 1.5 GB as it runs. The memory: what iOS reports of an 8 GB iPhone.
        ModelChoice(repo: "LiquidAI/LFM3-1.7B-GGUF", quantization: "Q4_K_M", name: "LFM3 1.7B",
                    features: [], detail: "Small and quick: chat on a phone.", size: 1_099_627_808,
                    vision: nil, memory: 6, engine: .text, file: "LFM3-1.7B-Q4_K_M.gguf", phone: true,
                    // Unbounded, its reasoning took most of a reply's time on a phone, which writes about 36 tokens a second: a
                    // haiku, 1,300 tokens of it; a question on the news, 4,000 and minutes. Its decisions (which tool, which
                    // page) come early: with 64 it chose as in tests without a limit; with 32 it chose worse.
                    reasoningBudget: 64),
        // The memory: 30 GB for the largest image, 17 more as it starts, and the chat model beside it.
        ModelChoice(repo: "Qwen/Qwen-Image-2.1-Turbo", quantization: "BF16", name: "Qwen Image 2.1 Turbo",
                    features: [], detail: "Draws images. Non-commercial use only.", size: 32_451_556_298,
                    vision: nil, memory: 96, engine: .image,
                    files: ["text_encoder/model.safetensors", "transformer/diffusion_pytorch_model-00001-of-00002.safetensors",
                            "transformer/diffusion_pytorch_model-00002-of-00002.safetensors", "vae/diffusion_pytorch_model.safetensors",
                            "processor/tokenizer.json"]),
        // 3.3 GB as it draws 512 x 512, 3.8 GB at 1024 x 1024: it needs the increased memory limit on iOS. The memory: what
        // iOS reports of an 8 GB iPhone. Its weights are unsloth's 4-bit GGUF files; the reference's give the image decoder
        // and the tokenizer.
        ModelChoice(repo: "black-forest-labs/FLUX.2-klein-4B", quantization: "Q4_K_M", name: "FLUX.2 klein 4B",
                    features: [], detail: "Draws images, on a phone too.", size: 5_281_135_948,
                    vision: nil, memory: 6, engine: .image,
                    files: ["vae/diffusion_pytorch_model.safetensors", "tokenizer/tokenizer.json"], phone: true,
                    parts: [part("unsloth/FLUX.2-klein-4B-GGUF", "flux-2-klein-4b-Q4_K_M.gguf", 2_604_311_104),
                            part("unsloth/Qwen3-4B-GGUF", "Qwen3-4B-Q4_K_M.gguf", 2_497_281_312)],
                    edits: false),
    ]
    private static func part(_ repo: String, _ file: String, _ size: Int64) -> ModelChoice {
        ModelChoice(repo: repo, quantization: "", name: repo, features: [], detail: "", size: size, vision: nil, memory: 0, engine: .image, file: file)
    }
}

/// The Hugging Face cache, where the engine looks models up: files live in blobs/, and a snapshot of the repository
/// links to them.
struct ModelCache {
#if os(iOS)
    /// The app's own: iOS gives it no other. The engine is given the file's path there.
    var hub = URL.applicationSupportDirectory.appending(path: "huggingface/hub")
#else
    var hub = URL.homeDirectory.appending(path: ".cache/huggingface/hub")
#endif
    var endpoint = URL(string: "https://huggingface.co")!
    /// Bytes per request. What a stopped download keeps is whole pieces.
    var piece: Int64 = 32 << 20

    private var files: FileManager { .default }
    private func root(_ model: ModelChoice) -> URL { hub.appending(path: "models--" + model.repo.replacing("/", with: "--")) }

    private func revision(_ model: ModelChoice) -> String? {
        try? String(contentsOf: root(model).appending(path: "refs/main"), encoding: .utf8).trimmed
    }
    /// The GGUF files at `path` in the model's snapshot. A link to nothing is no file.
    private func ggufs(_ model: ModelChoice, _ path: String) -> [String] {
        guard let revision = revision(model) else { return [] }
        let folder = root(model).appending(path: "snapshots/\(revision)/\(path)")
        return ((try? files.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".gguf") && files.fileExists(atPath: folder.appending(path: $0).path) }
    }

    /// Whether the vision file is there. The engine takes any mmproj at the root of the snapshot, whatever its precision.
    func hasVision(_ model: ModelChoice) -> Bool { ggufs(model, "").contains { $0.hasPrefix("mmproj") } }
    /// Whether every shard is there ("...-00001-of-00002.gguf" names how many there are), and every part's file.
    func has(_ model: ModelChoice) -> Bool {
        guard model.parts.allSatisfy(has) else { return false }
        if model.draws || model.file != nil {
            guard let revision = revision(model) else { return false }
            return (model.file.map { [$0] } ?? model.files).allSatisfy { files.fileExists(atPath: root(model).appending(path: "snapshots/\(revision)/\($0)").path) }
        }
        let shards = ggufs(model, model.quantization)
        guard let first = shards.first else { return false }
        return shards.count == first.firstMatch(of: #/-of-(\d+)\.gguf$/#).flatMap { Int($0.1) } ?? 1
    }

    /// What the engine is given: the model's id, which it looks up in the cache, or on iOS the path of its first file, or
    /// for a model in parts a folder of links to all its files.
    func engineName(_ model: ModelChoice) -> String {
#if os(iOS)
        if !model.parts.isEmpty { return (try? linked(model))?.path ?? model.id }
        guard let revision = revision(model) else { return model.id }
        let folder = model.file == nil ? model.quantization : "", first = model.file ?? ggufs(model, folder).sorted().first ?? ""
        return root(model).appending(path: "snapshots/\(revision)/\(folder)").appending(path: first).path
#else
        model.id
#endif
    }

    /// A folder of links to the files of a model in parts, as the engine reads a model's directory: the parts' files at its
    /// root, the model's own at their paths. Made again each time: the app's folder moves when iOS updates the app.
    func linked(_ model: ModelChoice) throws -> URL {
        let folder = hub.deletingLastPathComponent().appending(path: "linked/\(model.repo.split(separator: "/").last ?? "")")
        try? files.removeItem(at: folder)
        func link(_ name: String, _ part: ModelChoice) throws {
            guard let revision = revision(part) else { throw LisaError("\(part.repo) is not downloaded.") }
            let at = folder.appending(path: name)
            try files.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: at, withDestinationURL: root(part).appending(path: "snapshots/\(revision)/\(name)"))
        }
        for part in model.parts { try link(part.file ?? "", part) }
        for name in model.files { try link(name, model) }
        return folder
    }

    /// Download the model's files that are missing, its parts' first, continuing partial ones. `progress` gets the fraction
    /// done.
    func download(_ model: ModelChoice, progress: @MainActor (Double) -> Void) async throws {
        guard !model.parts.isEmpty else { return try await downloadOne(model, progress: progress) }
        var before: Int64 = 0
        for part in model.parts {
            let share = Double(part.size) / Double(model.size), start = Double(before) / Double(model.size)
            try await downloadOne(part) { progress(start + share * $0) }
            before += part.size
        }
        let start = Double(before) / Double(model.size)
        try await downloadOne(model) { progress(start + (1 - start) * $0) }
    }
    /// The same for the model's own files. A model that lacks only its vision file gets that one, in the snapshot it has:
    /// the engine looks for it there.
    private func downloadOne(_ model: ModelChoice, progress: @MainActor (Double) -> Void) async throws {
        struct Revision: Decodable { let sha: String }
        struct Entry: Decodable {
            struct LFS: Decodable { let oid: String }
            let path: String, size: Int64, lfs: LFS?
        }
        let api = endpoint.appending(path: "api/models/\(model.repo)"), json = JSONDecoder()
        let installed = has(model) ? revision(model) : nil
        let revision = if let installed { installed } else { try await json.decode(Revision.self, from: fetch(api.appending(path: "revision/main"))).sha }
        func list(_ folder: String, all: Bool = false) async throws -> [Entry] {
            let url = api.appending(path: "tree/\(revision)\(folder)")
            return try await json.decode([Entry].self, from: fetch(all ? url.appending(queryItems: [.init(name: "recursive", value: "true")]) : url))
        }
        var entries: [Entry] = if model.draws {
            try await list("", all: true).filter { model.files.contains($0.path) }
        } else if installed != nil { [] } else if let file = model.file {
            try await list("").filter { $0.path == file }
        } else {
            try await list("/\(model.quantization)").filter { $0.path.hasSuffix(".gguf") }
        }
        if model.draws, entries.count != model.files.count { throw LisaError("\(model.repo) lacks files this app expects.") }
        if let vision = model.vision {
            guard let entry = try await list("").first(where: { $0.path == vision.path }) else { throw LisaError("\(model.repo) has no \(vision.path).") }
            entries.append(entry)
        }
        let shards = entries.map { (path: $0.path, size: $0.size, sha: $0.lfs?.oid ?? "") }
        // These become file names: accept only what a revision, a checksum and a path in the folder look like.
        func isHex(_ text: String) -> Bool { text.wholeMatch(of: #/[0-9a-f]+/#) != nil }
        guard !shards.isEmpty, isHex(revision), shards.allSatisfy({ isHex($0.sha) && !$0.path.split(separator: "/").contains("..") })
        else { throw LisaError("\(model.repo) has no usable \(model.quantization) files.") }

        let root = root(model), blobs = root.appending(path: "blobs")
        try files.createDirectory(at: blobs, withIntermediateDirectories: true)
#if os(iOS)
        // A model is downloaded again rather than restored from a backup.
        var hub = self.hub, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try hub.setResourceValues(values)
#endif
        func size(_ name: String) -> Int64 { (try? files.attributesOfItem(atPath: blobs.appending(path: name).path)[.size] as? Int64) ?? 0 }
        let total = shards.reduce(0) { $0 + $1.size }
        var done = shards.reduce(0) { $0 + (size($1.sha) == $1.size ? $1.size : 0) }
        let missing = shards.filter { size($0.sha) != $0.size }
        let needed = missing.reduce(0) { $0 + max(0, $1.size - size($1.sha + ".incomplete")) }
        let free = try blobs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < needed { throw LisaError("The download needs \(needed.formatted(.byteCount(style: .file))) of free disk space.") }

        for shard in missing {
            let blob = blobs.appending(path: shard.sha), partial = blob.appendingPathExtension("incomplete")
            if !files.fileExists(atPath: partial.path) { try Data().write(to: partial) }
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            var end = Int64(try handle.seekToEnd())
            while end < shard.size {
                await progress(Double(done + end) / Double(total))
                let range = end..<min(end + piece, shard.size)
                try handle.write(contentsOf: await fetch(endpoint.appending(path: "\(model.repo)/resolve/\(revision)/\(shard.path)"), range: range))
                end = range.upperBound
            }
            guard try await checksum(partial) == shard.sha else {
                try? files.removeItem(at: partial)
                throw LisaError("\(shard.path) arrived damaged. Try the download again.")
            }
            try? files.removeItem(at: blob)
            try files.moveItem(at: partial, to: blob)
            done += shard.size
        }
        for shard in shards {
            let link = root.appending(path: "snapshots/\(revision)/\(shard.path)")
            try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.removeItem(at: link)
            let up = String(repeating: "../", count: shard.path.split(separator: "/").count + 1)
            try files.createSymbolicLink(atPath: link.path, withDestinationPath: "\(up)blobs/\(shard.sha)")
        }
        try files.createDirectory(at: root.appending(path: "refs"), withIntermediateDirectories: true)
        try Data(revision.utf8).write(to: root.appending(path: "refs/main"), options: .atomic)
    }

    /// Mapped, not read: a shard is larger than the memory.
    @concurrent private func checksum(_ file: URL) async throws -> String { sha256(try Data(contentsOf: file, options: .alwaysMapped)) }
}

func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// What is at `url`, or only the bytes in `range`.
func fetch(_ url: URL, range: Range<Int64>? = nil) async throws -> Data {
    var request = URLRequest(url: url)
    if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == (range == nil ? 200 : 206), range == nil || range!.count == data.count
    else { throw LisaError("\(url.host() ?? "The server") answered \(status) for \(url.lastPathComponent).") }
    return data
}
