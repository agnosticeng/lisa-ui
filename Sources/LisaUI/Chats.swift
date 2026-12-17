import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Turn: Codable, Equatable, Sendable {
    var user: String
    var assistant = ""
    /// Only complete turns go back into the model's context.
    var complete = false
    /// The names of its images, in the conversation's folder.
    var images: [String] = []
    /// The image drawn from the message, in place of a reply; nil for a message to the chat model.
    var drawing: Drawing?
}

extension Turn {
    /// Conversations saved before images have no list of them.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(user: try values.decode(String.self, forKey: .user), assistant: try values.decode(String.self, forKey: .assistant),
                  complete: try values.decode(Bool.self, forKey: .complete), images: try values.decodeIfPresent([String].self, forKey: .images) ?? [],
                  drawing: try values.decodeIfPresent(Drawing.self, forKey: .drawing))
    }
}

struct Conversation: Codable, Identifiable {
    var id = UUID().uuidString
    var system: String
    var updated = Date()
    var turns: [Turn] = []
    var draft = ""
    /// The images of the message being written; nil in a conversation that never had any.
    var draftImages: [String]?
    /// Whether the model may use the web; nil in a conversation that never could.
    var web: Bool?
    var hasContent: Bool { !turns.isEmpty || !draft.trimmed.isEmpty || draftImages?.isEmpty == false }
    var title: String {
        let line = (turns.first?.user ?? draft).trimmed.split(whereSeparator: \.isNewline).first
        return line.map { String($0.prefix(60)) } ?? (hasContent ? "Image" : "New chat")
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// One JSON file per conversation, and a folder of the same name for its images, readable by the user only.
struct ChatFiles {
    private let directory: URL
    init(directory: URL = .applicationSupportDirectory.appending(path: "LisaUI/chats")) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    /// The conversations, the latest first. Unreadable files stay untouched and are reported.
    func load() throws -> (chats: [Conversation], errors: [String]) {
        var chats: [Conversation] = [], errors: [String] = []
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            do { chats.append(try JSONDecoder().decode(Conversation.self, from: Data(contentsOf: file))) }
            catch { errors.append("\(file.lastPathComponent): \(error.localizedDescription)") }
        }
        return (chats.sorted { $0.updated > $1.updated }, errors)
    }
    func save(_ chat: Conversation) throws {
        let file = file(chat.id)
        try JSONEncoder().encode(chat).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func delete(_ id: String) throws {
        for file in [file(id), images(id)] where FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    /// The folder of a conversation's images.
    func images(_ id: String) -> URL { directory.appending(path: id) }
    /// Keep an image with a conversation, as it came. Returns its name, made of its checksum: the same image, the same name.
    func add(_ image: Data, to id: String) throws -> String {
        // ImageIO, with which the engine decodes, also opens PDF: that is no image here.
        guard let source = CGImageSourceCreateWithData(image as CFData, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .image)
        else { throw LisaError("This is not an image Lisa can read.") }
        let name = "\(sha256(image)).\(type.preferredFilenameExtension ?? "image")", file = images(id).appending(path: name)
        try FileManager.default.createDirectory(at: images(id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try image.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return name
    }
    func remove(_ image: String, from id: String) throws { try FileManager.default.removeItem(at: images(id).appending(path: image)) }
    private func file(_ id: String) -> URL { directory.appending(path: "\(id).json") }
}
