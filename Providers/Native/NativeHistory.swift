import Foundation
import ImageIO

/// This index belongs to Thinspace. The app never enumerates the CLI's
/// unrelated chats or scans the workspace for files to show in a response.
actor NativeHistory {
    let directory: URL
    private let encoder = JSONEncoder()

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
         .appendingPathComponent("Thinspace/Chats", isDirectory: true)) {
        self.directory = directory
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    func save(_ chat: NativeChat) throws {
        guard !chat.messages.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try encoder.encode(chat).write(to: url(chat.id), options: .atomic)
    }

    func load() -> [NativeChat] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [])) ?? []
        let decoder = JSONDecoder()
        var chats = files.compactMap { file -> NativeChat? in
            guard file.pathExtension == "json",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file),
                  var chat = try? decoder.decode(NativeChat.self, from: data),
                  id == chat.id, !chat.messages.isEmpty else { return nil }
            for index in chat.messages.indices where !chat.messages[index].attachments.isEmpty {
                chat.messages[index].attachments.removeAll { !$0.isFileURL || $0.host?.isEmpty == false }
            }
            return chat
        }
        chats.sort { $0.updated > $1.updated }
        return chats
    }

    func forget(_ id: UUID) throws {
        let file = url(id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}

enum NativeArtifacts {
    private static let artifactRegex = Result {
        try NSRegularExpression(pattern: #"(?ms)^`{3}artifact[ \t]+([^`\r\n]{1,120})\r?\n(.+?)\r?\n`{3}[ \t]*(?:\r?\n|$)"#)
    }

    static func export(_ source: URL, to destination: URL) throws {
        guard source.isFileURL, destination.isFileURL,
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        guard source.standardizedFileURL != destination.standardizedFileURL else { return }
        let bytes = try Data(contentsOf: source, options: .mappedIfSafe)
        try bytes.write(to: destination, options: .atomic)
    }

    static func render(_ message: ChatMessage, workspace: NativeWorkspace, chatID: UUID) throws -> ChatMessage {
        var result = message
        // Only a complete, explicitly marked plain-text fence becomes a file.
        // Leave ordinary code samples and incomplete streams in the reply.
        let regex = try artifactRegex.get()
        let text = message.text
        var matches: [NSTextCheckingResult] = []
        regex.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            guard let match else { return }
            matches.append(match)
            if matches.count == 10 { stop.pointee = true }
        }
        for match in matches.reversed() {
            guard let filename = Range(match.range(at: 1), in: text),
                  let body = Range(match.range(at: 2), in: text),
                  let whole = Range(match.range, in: result.text) else { continue }
            let name = String(text[filename]).trimmingCharacters(in: .whitespaces)
            guard ["txt", "md", "html", "svg", "csv", "json"].contains((name as NSString).pathExtension.lowercased()) else { continue }
            let data = Data(text[body].utf8)
            let url = try workspace.save(data, named: name, in: chatID)
            result.attachments.insert(url, at: 0)
            result.text.removeSubrange(whole)
        }
        result.text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    static func saveImage(_ data: Data, workspace: NativeWorkspace, chatID: UUID) throws -> URL {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String? else {
            throw AgentFailure("Couldn’t open the generated image.")
        }
        let ext: String
        switch identifier {
        case "public.jpeg": ext = "jpg"
        case "org.webmproject.webp": ext = "webp"
        case "com.compuserve.gif": ext = "gif"
        case "public.png": ext = "png"
        default: throw AgentFailure("This generated image format isn’t supported.")
        }
        return try workspace.save(data, named: "Image." + ext, in: chatID)
    }
}
