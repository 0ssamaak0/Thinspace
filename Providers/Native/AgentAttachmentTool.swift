import Foundation
import Darwin

/// A read-only MCP tool offered only to turns with document attachments.
/// The CLI starts the current executable in stdio mode. It never needs a shell,
/// access to an entire parent folder, a network listener or a global MCP setup.
final class AgentAttachmentTool: Sendable {
    static let server = "thinspace"
    static let name = "read_attachment"
    static let flag = "--thinspace-attachment-reader"
    private static let directoryPrefix = "Thinspace-read-"
    private static let maxManifestBytes = 1_048_576
    let files: [AgentDocument]
    let manifest: URL
    let command: String
    var arguments: [String] { [Self.flag, manifest.path] }

    init(files: [AgentDocument]) throws {
        guard let executable = Bundle.main.executableURL else { throw AgentFailure("Couldn’t locate the file reader.") }
        self.files = files
        command = executable.path
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(Self.directoryPrefix + UUID().uuidString)
        manifest = dir.appendingPathComponent("access.json")
        let data = try JSONEncoder().encode(files)
        guard !files.isEmpty, data.count <= Self.maxManifestBytes else { throw AgentFailure("Unable to prepare attachments.") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try data.write(to: manifest, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    deinit { revoke() }

    func revoke() {
        // Safe to call from cancellation, completion and deinit. Never remove
        // unrelated files that may have appeared inside the directory.
        unlink(manifest.path)
        rmdir(manifest.deletingLastPathComponent().path)
    }

    static func loadManifest(_ url: URL) -> [AgentDocument]? {
        let dir = url.deletingLastPathComponent()
        let name = dir.lastPathComponent
        let base = dir.deletingLastPathComponent().resolvingSymlinksInPath()
        var folder = stat(), file = stat()
        guard url.lastPathComponent == "access.json",
              name.hasPrefix(directoryPrefix),
              UUID(uuidString: String(name.dropFirst(directoryPrefix.count))) != nil,
              base.path == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path,
              lstat(dir.path, &folder) == 0, folder.st_uid == geteuid(),
              folder.st_mode & S_IFMT == S_IFDIR, folder.st_mode & 0o077 == 0 else { return nil }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(fd, &file) == 0, file.st_uid == geteuid(),
              file.st_mode & S_IFMT == S_IFREG, file.st_mode & 0o077 == 0,
              file.st_size > 0, file.st_size <= maxManifestBytes,
              let data = try? handle.read(upToCount: maxManifestBytes), data.count == file.st_size,
              let files = try? JSONDecoder().decode([AgentDocument].self, from: data),
              !files.isEmpty else { return nil }
        return files
    }

    var spec: AgentJSON { ["command": command, "args": arguments] }
    var claudeConfig: String {
        let config = ["mcpServers": [Self.server: spec]]
        return (try? String(decoding: JSONSerialization.data(withJSONObject: config), as: UTF8.self)) ?? "{}"
    }

    /// An agy request must name our server, tool and an exact attachment.
    /// The caller also checks the session and grants only an allow_once option.
    func permits(_ call: AgentJSON) -> Bool {
        guard call["name"] as? String == "call_mcp_tool",
              let raw = call["rawInput"] as? AgentJSON,
              raw["ServerName"] as? String == Self.server,
              raw["ToolName"] as? String == Self.name,
              let args = raw["Arguments"] as? AgentJSON,
              let path = args["path"] as? String else { return false }
        return files.contains { $0.path == path }
    }

    static func runIfRequested() -> Bool {
        let options = CommandLine.arguments
        guard options.dropFirst().first == flag else { return false }
        guard options.count == 3 else { return true }
        let manifest = URL(fileURLWithPath: options[2])
        guard let files = loadManifest(manifest) else { return true }
        while let line = readLine() {
            // A client that outlives its turn loses access when the app
            // removes its manifest, including on cancellation.
            guard FileManager.default.fileExists(atPath: manifest.path) else { break }
            autoreleasepool {
                guard let request = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? AgentJSON,
                      let response = response(to: request, files: files),
                      var data = try? JSONSerialization.data(withJSONObject: response, options: .withoutEscapingSlashes),
                      FileManager.default.fileExists(atPath: manifest.path) else { return }
                data.append(10)
                try? FileHandle.standardOutput.write(contentsOf: data)
            }
        }
        return true
    }

    private static var definition: AgentJSON {
        let fields: [String: AgentJSON] = [
            "path": ["type": "string", "description": "Exact absolute path listed in the chat."],
            "page": ["type": "integer", "minimum": 1, "description": "First PDF page, starting at 1."],
            "end_page": ["type": "integer", "minimum": 1, "description": "Last PDF page, inclusive. Defaults to page."],
            "as_image": ["type": "boolean", "description": "Render one PDF page to inspect figures or layout."],
            "offset": ["type": "integer", "minimum": 0, "description": "Use the continuation offset in the returned text."]
        ]
        return [
            "name": name,
            "description": "Read only a user attachment. Returns text or a PDF page range, default page 1. Scans are returned as images. Follow continuation hints for long results.",
            "inputSchema": ["type": "object", "properties": fields, "required": ["path"], "additionalProperties": false] as AgentJSON,
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]
        ]
    }

    static func response(to request: AgentJSON, files: [AgentDocument]) -> AgentJSON? {
        guard let id = request["id"], let method = request["method"] as? String else { return nil }
        let params = request["params"] as? AgentJSON ?? [:]
        let result: AgentJSON
        switch method {
        case "initialize":
            result = ["protocolVersion": params["protocolVersion"] as? String ?? "2025-03-26",
                      "capabilities": ["tools": AgentJSON()],
                      "serverInfo": ["name": server, "version": "1.0"]]
        case "ping": result = [:]
        case "tools/list": result = ["tools": [definition]]
        case "tools/call":
            do {
                guard params["name"] as? String == name, let args = params["arguments"] as? AgentJSON,
                      let path = args["path"] as? String,
                      let file = files.first(where: { $0.path == path }) else {
                    throw AgentFailure("Only files attached by the user in this chat can be read.")
                }
                result = ["content": try file.read(args)]
            } catch {
                let reason = (error as? AgentFailure)?.message ?? "Couldn’t read this attachment."
                result = ["content": [["type": "text", "text": reason]], "isError": true]
            }
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"] as AgentJSON]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }
}
