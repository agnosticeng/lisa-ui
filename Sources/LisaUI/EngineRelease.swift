import Foundation

/// A published engine: a .tar.gz with one folder holding a library, its interface and its licenses (since v0.0.8 also the
/// library as a .a, which the app leaves out: it loads the .dylib). Each model names the
/// one it runs on. lisa-text runs the models to chat with and has the interface of Sources/CLisa/lisa.h; lisa-image draws
/// and has that of lisa-image.h.
struct EngineRelease: Codable, Equatable, Sendable {
    let name, version: String
    let url: URL
    let sha256: String
    let size: Int64

    static let text = EngineRelease(
        name: "lisa-text", version: "v0.0.11",
        url: URL(string: "https://github.com/agnosticeng/lisa-c/releases/download/lisa-text-v0.0.11/lisa-text-v0.0.11-macos-arm64.tar.gz")!,
        sha256: "d5b24288314bf534ef1454793d0e5824572d1b5e025ef1c02da8ba4a776ccad5", size: 311_887)

    static let image = EngineRelease(
        name: "lisa-image", version: "v0.0.10",
        url: URL(string: "https://github.com/agnosticeng/lisa-c/releases/download/lisa-image-v0.0.10/lisa-image-v0.0.10-macos-arm64.tar.gz")!,
        sha256: "7fb65a626b0a67efa89fd1dcef569dba8990034a63e8287d4c6e2daface71a42", size: 163_102)

    var library: String { "lib\(name).dylib" }
    var header: String { name == "lisa-image" ? "lisa-image.h" : "lisa.h" }
    var label: String { "\(name) \(version)" }
    /// Names its folder: the checksum tells apart two builds of one version.
    var id: String { "\(name)-\(version)-\(sha256.prefix(12))" }

    func isNewer(than other: EngineRelease) -> Bool { name == other.name && version.compare(other.version, options: .numeric) == .orderedDescending }

    /// The latest release of the same engine, from the GitHub repository this one came from. That repository releases each
    /// engine on its own, on the tags <name>-v<version>.
    func latest() async throws -> EngineRelease {
        let repository = url.pathComponents.dropFirst().prefix(2).joined(separator: "/")
        return try latest(in: await fetch(URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=100")!))
    }
    func latest(in answer: Data) throws -> EngineRelease {
        struct Release: Decodable {
            struct Asset: Decodable { let name, browser_download_url: String, size: Int64, digest: String? }
            let tag_name: String, assets: [Asset]
        }
        let ours = try JSONDecoder().decode([Release].self, from: answer).compactMap { release -> (version: String, assets: [Release.Asset])? in
            guard release.tag_name.hasPrefix(name + "-") else { return nil }
            let version = String(release.tag_name.dropFirst(name.count + 1))
            // The version names a folder.
            return version.wholeMatch(of: #/v[0-9.]+/#) == nil ? nil : (version, release.assets)
        }
        guard let release = ours.max(by: { $0.version.compare($1.version, options: .numeric) == .orderedAscending }),
              let asset = release.assets.first(where: { $0.name == "\(name)-\(release.version)-macos-arm64.tar.gz" }),
              let digest = asset.digest?.wholeMatch(of: #/sha256:([0-9a-f]{64})/#)?.1, let url = URL(string: asset.browser_download_url)
        else { throw LisaError("The latest release of \(name) has no engine this app can check.") }
        return EngineRelease(name: name, version: release.version, url: url, sha256: String(digest), size: asset.size)
    }
}

/// What an engine's header declares, to tell whether a newer engine still fits an app built for an older one.
struct EngineInterface {
    private let declarations: [String]
    init(header: String) {
        var text = "", depth = 0, all: [String] = []
        for character in header.replacing(#/(?ms:^#ifdef __cplusplus.*?^#endif)/#, with: "").replacing(#/\/\/[^\n]*|(?m:^#[^\n]*)/#, with: "").replacing(#/\s+/#, with: " ") {
            if character == "{" { depth += 1 } else if character == "}" { depth -= 1 }
            if character == ";", depth == 0 { all.append(text.trimmed); text = "" } else { text.append(character) }
        }
        declarations = all
    }
    /// Everything declared there is here unchanged. Only lisa_chat may have grown, at its end: the engine makes it and
    /// the app reads it. A struct the app makes may not, since the engine would read past it.
    func extends(_ old: EngineInterface) -> Bool {
        let chat = "} lisa_chat"
        return !old.declarations.isEmpty && old.declarations.allSatisfy { declaration in
            declarations.contains(declaration) || declaration.hasSuffix(chat)
                && declarations.contains { $0.hasSuffix(chat) && $0.hasPrefix(declaration.dropLast(chat.count)) }
        }
    }
}

/// The engines on disk, in ~/Library/Application Support/LisaUI/engine.
struct EngineFiles {
    var directory = URL.applicationSupportDirectory.appending(path: "LisaUI/engine")
    /// LISA_ENGINE=path/to/liblisa-text.dylib runs a local build in place of every release of lisa-text, and
    /// LISA_IMAGE_ENGINE one of lisa-image.
    var local = ["lisa-text": "LISA_ENGINE", "lisa-image": "LISA_IMAGE_ENGINE"]
        .compactMapValues { ProcessInfo.processInfo.environment[$0].map { URL(filePath: $0) } }

    func library(_ release: EngineRelease) -> URL {
        local[release.name] ?? directory.appending(path: "\(release.id)/\(release.library)")
    }
#if os(iOS)
    /// iOS loads no library the app downloads: both engines are in the app, linked from LisaText.xcframework and
    /// LisaImage.xcframework.
    func has(_ release: EngineRelease) -> Bool { release == .text || release == .image }
    func download(_ release: EngineRelease, fitting old: EngineRelease? = nil) async throws {
        throw LisaError("\(release.name) is not in the iOS app.")
    }
#else
    func has(_ release: EngineRelease) -> Bool { FileManager.default.fileExists(atPath: library(release).path) }
    func download(_ release: EngineRelease, fitting old: EngineRelease? = nil) async throws {
        try await install(release, archive: fetch(release.url), fitting: old)
    }
    private func interface(_ release: EngineRelease, in folder: URL) throws -> EngineInterface {
        EngineInterface(header: try String(contentsOf: folder.appending(path: release.header), encoding: .utf8))
    }

    /// Check the archive, then unpack it. The folder appears only once it is complete. A release this app does not name
    /// must also have the interface of `old`, an installed one that it does.
    @concurrent func install(_ release: EngineRelease, archive: Data, fitting old: EngineRelease? = nil) async throws {
        guard sha256(archive) == release.sha256 else {
            throw LisaError("The engine \(release.label) is not the one this app expects: its checksum differs.")
        }
        let files = FileManager.default
        let partial = directory.appending(path: ".\(UUID().uuidString)"), file = partial.appending(path: "engine.tar.gz")
        try files.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: partial) }
        try archive.write(to: file)
        let tar = try Process.run(URL(filePath: "/usr/bin/tar"), arguments: ["-xzf", file.path, "-C", partial.path, "--strip-components", "1", "--exclude", "*.a"])
        tar.waitUntilExit()
        guard tar.terminationStatus == 0, files.fileExists(atPath: partial.appending(path: release.library).path) else {
            throw LisaError("The engine \(release.label) could not be unpacked.")
        }
        if let old, try !interface(release, in: partial).extends(interface(old, in: directory.appending(path: old.id))) {
            throw LisaError("The engine \(release.label) needs a newer version of this app.")
        }
        try files.removeItem(at: file)
        let folder = directory.appending(path: release.id)
        try? files.removeItem(at: folder)
        try files.moveItem(at: partial, to: folder)
    }
#endif
}
