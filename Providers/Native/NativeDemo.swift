import Foundation

/// A chat attachment must be a file created under this chat's artifact
/// directory. A path printed by a model never grants an HTML preview.
struct NativeDemo: Sendable {
    enum ID: Hashable, Sendable {
        case file(URL)
        case snippet(message: UUID, offset: Int)
    }

    let id: ID
    let name: String
    private let load: @Sendable () throws -> String

    init(html: String, message: UUID, offset: Int) {
        id = .snippet(message: message, offset: offset)
        name = "Demo.html"
        load = { html }
    }

    init(file: URL, workspace: NativeWorkspace, chatID: UUID) {
        id = .file(file)
        name = file.lastPathComponent
        load = { try Self.read(file, root: workspace.root, chatID: chatID) }
    }

    /// The preview limit never prevents saving the complete original.
    func export(to destination: URL) throws {
        switch id {
        case .file(let file):
            try NativeArtifacts.export(file, to: destination)
        case .snippet:
            try load().write(to: destination, atomically: true, encoding: .utf8)
        }
    }

    func source() throws -> String {
        let html = try load()
        guard !html.isEmpty, html.utf8.count <= NativeHTMLPreview.maximumBytes else {
            throw AgentFailure("Inline previews support nonempty HTML up to 8 MB. You can still save a copy.")
        }
        return html
    }

    private static func read(_ file: URL, root: URL, chatID: UUID) throws -> String {
        let location = file.deletingLastPathComponent()
        let folder = location.lastPathComponent
        let directories = ["Artifacts", chatID.uuidString, folder]
        let expected = directories.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
        let unavailable = AgentFailure("Cannot open this demo. Check that the generated HTML file is still available.")
        guard file.isFileURL, file.host?.isEmpty != false, file.pathExtension.lowercased() == "html",
              UUID(uuidString: folder) != nil, location.standardizedFileURL.path == expected.standardizedFileURL.path
        else { throw unavailable }

        // Open each child relative to its verified parent. This also protects
        // restored chats against swapped symlinks, pipes, or remote file URLs.
        var parent = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw unavailable }
        defer { close(parent) }
        for directory in directories {
            let next = openat(parent, directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw unavailable }
            close(parent)
            parent = next
        }
        let fd = openat(parent, file.lastPathComponent, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw unavailable }
        let limit = NativeHTMLPreview.maximumBytes
        guard info.st_size <= limit else {
            throw AgentFailure("This demo is larger than 8 MB. Save a copy to view the full file.")
        }
        try Task.checkCancellation()
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit else { throw unavailable }
        try Task.checkCancellation()
        guard let html = String(data: data, encoding: .utf8) else { throw unavailable }
        return html
    }
}
