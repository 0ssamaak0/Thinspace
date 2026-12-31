import AppKit
import CoreText
import XCTest
@testable import Thinspace

/// Exercise the clients with local protocol transcripts. No tests here require
/// a provider login, a network connection or a user conversation.
final class AgentProtocolTests: XCTestCase {
    private let workspace = NativeWorkspace(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: workspace.root.path) {
            try FileManager.default.removeItem(at: workspace.root)
        }
    }

    private func request(_ provider: LLMProvider, temporary: Bool = false, session: String? = nil) -> AgentRequest {
        AgentRequest(provider: provider,
                     model: AgentModel(id: "example", name: "Example", efforts: ["low", "high"],
                                       variants: ["high": "example-high"]),
                     effort: "high", session: session, temporary: temporary,
                     text: "Sample prompt", files: [])
    }

    private func makeNote(_ name: String = "Sample note.txt", contents: String = "NOTECODE") throws -> URL {
        try FileManager.default.createDirectory(at: workspace.root, withIntermediateDirectories: true)
        let url = workspace.root.appendingPathComponent(name).standardizedFileURL
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func read(_ reader: AgentAttachmentTool, path: String, tool: String = "read_attachment") throws -> AgentJSON {
        let params: AgentJSON = ["name": tool, "arguments": ["path": path]]
        let rpc = AgentProtocol.rpc(1, "tools/call", params)
        let response = try XCTUnwrap(AgentAttachmentTool.response(to: rpc, files: reader.files))
        return try XCTUnwrap(response["result"] as? AgentJSON)
    }

    private func checkReader(_ config: AgentJSON?, in client: Conversation) throws {
        let server = try XCTUnwrap(config)
        let reader = try XCTUnwrap(client.turn.input.reader)
        XCTAssertEqual(server["command"] as? String, reader.command)
        XCTAssertEqual(server["args"] as? [String], reader.arguments)
    }

    private final class Conversation {
        var requests: [AgentJSON] = []
        var text = ""
        var sessions: [String] = []
        var images: [Data] = []
        var activities: [String] = []
        var turn: AgentTurn!

        init(_ request: AgentRequest, _ workspace: NativeWorkspace) throws {
            turn = AgentTurn(request, input: try AgentInput(request), workspace: workspace) { [weak self] event in
                switch event {
                case .documents: break
                case .activity(let label): self?.activities.append(label)
                case .delta(let piece): self?.text += piece
                case .replace(let value): self?.text = value
                case .session(let id): self?.sessions.append(id)
                case .image(let bytes): self?.images.append(bytes)
                }
            }
        }

        func feed(_ event: AgentJSON) throws {
            _ = try turn.receive(JSONSerialization.data(withJSONObject: event)) { self.requests.append($0) }
        }
        var method: String? { requests.last?["method"] as? String }
        var params: AgentJSON { requests.last?["params"] as? AgentJSON ?? [:] }
    }

    func testCodexInitializeUsesAppVersion() throws {
        let version = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let params = try XCTUnwrap(AgentProtocol.codexInitialize["params"] as? AgentJSON)
        let client = try XCTUnwrap(params["clientInfo"] as? [String: String])
        XCTAssertEqual(client, ["name": "thinspace", "version": version])
    }

    func testCodexNewTurnAndResumeSendModelEffortAndReadOnlyPolicy() throws {
        for session in [nil, "past"] as [String?] {
            let client = try Conversation(request(.chatgpt, session: session), workspace)
            try client.feed(["id": 1, "result": AgentJSON()])
            XCTAssertEqual(client.method, session == nil ? "thread/start" : "thread/resume")
            XCTAssertEqual(client.params["threadId"] as? String, session)
            XCTAssertEqual(client.params["cwd"] as? String, workspace.root.path)
            XCTAssertEqual(client.params["sandbox"] as? String, "read-only")
            XCTAssertEqual(client.params["approvalPolicy"] as? String, "never")
            XCTAssertNil((client.params["config"] as? AgentJSON)?["mcp_servers"])
            try client.feed(["id": 2, "result": ["thread": ["id": "test"]]])
            XCTAssertEqual(client.method, "turn/start")
            XCTAssertEqual(client.params["model"] as? String, "example")
            XCTAssertEqual(client.params["effort"] as? String, "high")
            try client.feed(["method": "item/agentMessage/delta", "params": ["threadId": "other", "delta": "wrong"]])
            try client.feed(["method": "item/agentMessage/delta", "params": ["threadId": "test", "delta": "draft"]])
            XCTAssertEqual(client.text, "draft")
            try client.feed(["method": "item/started", "params": ["item": ["type": "webSearch"]]])
            XCTAssertEqual(client.activities.count, 1)
            try client.feed(["method": "item/completed", "params": ["item": [
                "type": "agentMessage", "phase": "final_answer", "text": "finished"]]])
            try client.feed(["method": "turn/completed", "params": ["turn": ["status": "completed"]]])
            XCTAssertEqual(client.text, "finished")
            XCTAssertEqual(client.sessions, ["test"])
            XCTAssertTrue(client.turn.completed)
        }
    }

    func testAgyMapsEffortAndSkipsReplayWhenLoadingHistory() throws {
        let client = try Conversation(request(.gemini, session: "prior"), workspace)
        XCTAssertTrue(client.turn.arguments.contains("--sandbox"))
        try client.feed(["id": 1, "result": ["protocolVersion": 1]])
        XCTAssertEqual(client.method, "session/load")
        XCTAssertEqual(client.params["sessionId"] as? String, "prior")
        XCTAssertEqual((client.params["mcpServers"] as? [AgentJSON])?.count, 0)
        let event: AgentJSON = ["method": "session/update", "params": [
            "sessionId": "prior", "update": ["sessionUpdate": "agent_message_chunk",
                                              "content": ["type": "text", "text": "reply"]] as AgentJSON] as AgentJSON]
        try client.feed(event)
        XCTAssertEqual(client.text, "")
        try client.feed(["id": 2, "result": AgentJSON()])
        XCTAssertEqual(client.method, "session/set_model")
        XCTAssertEqual(client.params["modelId"] as? String, "example-high")
        try client.feed(["id": 3, "result": AgentJSON()])
        XCTAssertEqual(client.method, "session/prompt")
        try client.feed(event)
        try client.feed(["id": 4, "result": ["stopReason": "end_turn"]])
        XCTAssertEqual(client.text, "reply")
        XCTAssertEqual(client.sessions, ["prior"])
    }

    func testClaudeStreamsAndReconcilesFinalResultWithoutDuplicatingText() throws {
        let session = UUID().uuidString
        let client = try Conversation(request(.claude, session: session), workspace)
        let args = client.turn.arguments
        XCTAssertTrue(args.contains("--restricted"))
        XCTAssertTrue(args.contains(session))
        XCTAssertTrue(args.contains("example"))
        XCTAssertTrue(args.contains("high"))
        XCTAssertFalse(args.contains("Sample prompt"))
        XCTAssertTrue(args.contains("WebSearch"))
        XCTAssertFalse(args.contains("Bash"))
        XCTAssertFalse(args.contains("--mcp-config"))
        try client.feed(["type": "stream_event", "event": ["delta": ["type": "text_delta", "text": "first"]]])
        XCTAssertEqual(client.text, "first")
        try client.feed(["type": "result", "subtype": "success", "session_id": session,
                         "result": "first second", "is_error": false])
        XCTAssertEqual(client.text, "first second")
        XCTAssertEqual(client.sessions, [session])
        XCTAssertTrue(client.turn.completed)
    }

    func testUnrelatedPermissionPromptsAreDenied() throws {
        let codex = try Conversation(request(.chatgpt), workspace)
        for method in ["item/commandExecution/requestApproval", "item/fileChange/requestApproval"] {
            try codex.feed(["method": method, "id": 87])
            XCTAssertEqual((codex.requests.last?["result"] as? AgentJSON)?["decision"] as? String, "decline")
        }
        let agy = try Conversation(request(.gemini), workspace)
        try agy.feed(["method": "session/request_permission", "id": "request"])
        let result = agy.requests.last?["result"] as? AgentJSON
        XCTAssertEqual((result?["outcome"] as? AgentJSON)?["outcome"] as? String, "cancelled")
        try agy.feed(["method": "fs/read_text_file", "id": 26])
        XCTAssertNotNil(agy.requests.last?["error"])
    }

    func testForkReplaysEarlierTurnsOnlyWhenStartingANewSession() throws {
        var settings = request(.chatgpt)
        settings.history = [
            ChatMessage(role: .user, text: "Earlier question"),
            ChatMessage(role: .assistant, text: "Earlier answer"),
            ChatMessage(role: .assistant, text: "Failed reply", isError: true)
        ]
        let expected = "user: Earlier question\n\nassistant: Earlier answer\n\nCurrent message:\nSample prompt"
        let codex = try Conversation(settings, workspace)
        try codex.feed(["id": 1])
        XCTAssertEqual(codex.method, "thread/start")
        XCTAssertNil(codex.params["threadId"])
        try codex.feed(["id": 2, "result": ["thread": ["id": "fork"]]])
        let input = try XCTUnwrap(codex.params["input"] as? [AgentJSON])
        XCTAssertTrue(try XCTUnwrap(input.first?["text"] as? String).hasSuffix(expected))

        settings.provider = .claude
        let claude = try Conversation(settings, workspace)
        XCTAssertFalse(claude.turn.arguments.contains("--resume"))
        XCTAssertFalse(claude.turn.arguments.contains("--no-session-persistence"))
        let message = try XCTUnwrap(claude.turn.initialMessage["message"] as? AgentJSON)
        let blocks = try XCTUnwrap(message["content"] as? [AgentJSON])
        XCTAssertTrue(try XCTUnwrap(blocks.last?["text"] as? String).hasSuffix(expected))

        settings.provider = .gemini
        let agy = try Conversation(settings, workspace)
        try agy.feed(["id": 1])
        XCTAssertEqual(agy.method, "session/new")
        XCTAssertNil(agy.params["sessionId"])
        try agy.feed(["id": 2, "result": ["sessionId": "fork"]])
        try agy.feed(["id": 3])
        let prompt = try XCTUnwrap(agy.params["prompt"] as? [AgentJSON])
        let text = try XCTUnwrap(prompt.first?["text"] as? String)
        XCTAssertTrue(text.contains(NativeWorkspace.replyFormat))
        XCTAssertTrue(text.hasSuffix(expected))

        settings.session = "fork"
        XCTAssertFalse(try AgentInput(settings).text.contains("Earlier question"))
    }

    func testReplayIsBoundedSeparatelyFromCurrentMessageAndDocumentGrants() throws {
        let note = try makeNote()
        let document = try AgentDocument(url: note)
        var settings = request(.chatgpt)
        settings.history = [ChatMessage(role: .user, text: "Oldest", attachments: [note], documents: [document])]
        settings.history += (1...19).map { ChatMessage(role: .user, text: "Question \($0)") }
        settings.history.append(ChatMessage(role: .assistant, text: String(repeating: "界", count: 60_000)))
        settings.text = String(repeating: "é", count: AgentInput.maxText)
        let input = try AgentInput(settings)
        XCTAssertFalse(input.text.contains("Oldest"))
        XCTAssertTrue(input.text.contains("assistant: 界"))
        XCTAssertLessThanOrEqual(input.text.filter { $0 == "界" }.count, 50_000)
        XCTAssertTrue(input.text.contains(settings.text))
        XCTAssertEqual(input.reader?.files, [document])
        settings.temporary = true
        XCTAssertNil(try AgentInput(settings).reader)
        settings.text += "!"
        XCTAssertThrowsError(try AgentInput(settings))
    }

    func testTemporaryTurnsDoNotResumeOrEmitSavedSessionIDs() throws {
        let sample = "some earlier message"
        var settings = request(.chatgpt, temporary: true, session: "unrelated")
        settings.history = [ChatMessage(role: .user, text: sample)]
        let codex = try Conversation(settings, workspace)
        try codex.feed(["id": 1])
        XCTAssertEqual(codex.method, "thread/start")
        XCTAssertEqual(codex.params["ephemeral"] as? Bool, true)
        XCTAssertTrue(codex.turn.input.text.contains(sample))
        settings.provider = .claude
        let claude = try Conversation(settings, workspace)
        XCTAssertFalse(claude.turn.arguments.contains("--resume"))
        XCTAssertTrue(claude.turn.arguments.contains("--no-session-persistence"))
        try claude.feed(["type": "result", "subtype": "success", "result": "ok", "session_id": "token"])
        XCTAssertTrue(claude.sessions.isEmpty)
        settings.provider = .gemini
        let agy = try Conversation(settings, workspace)
        try agy.feed(["id": 1])
        XCTAssertEqual(agy.method, "session/new")
    }

    func testFailureAndEmptyResultsAreNotSuccessfulMessages() throws {
        let client = try Conversation(request(.claude), workspace)
        XCTAssertThrowsError(try client.feed(["type": "result", "subtype": "success", "result": ""]))
        XCTAssertThrowsError(try client.feed(["type": "result", "subtype": "error", "is_error": true, "result": "unauthorized"]))
        XCTAssertThrowsError(try client.feed(["error": ["message": "unknown error"]]))
        XCTAssertFalse(client.turn.completed)
    }

    func testClaudeUsesInlineImagesAndReadsOnlySelectedDocumentPaths() throws {
        try workspace.prepare()
        var settings = request(.claude)
        let image = workspace.root.appendingPathComponent("test.png")
        try makeImage().write(to: image)
        let note = try makeNote()
        settings.files = [image, note]
        let client = try Conversation(settings, workspace)
        XCTAssertFalse(client.turn.input.text.contains("NOTECODE"))
        XCTAssertTrue(client.turn.input.text.contains(note.path))
        XCTAssertFalse(client.turn.arguments.joined().contains(note.path))
        XCTAssertTrue(client.turn.arguments.contains("--strict-mcp-config"))
        let options = client.turn.arguments.drop(while: { $0 != "--mcp-config" })
        let config = try XCTUnwrap(options.dropFirst().first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(config.utf8)) as? AgentJSON)
        let servers = try XCTUnwrap(json["mcpServers"] as? [String: AgentJSON])
        XCTAssertEqual(servers.count, 1)
        try checkReader(servers["thinspace"], in: client)
        XCTAssertTrue(client.turn.arguments.contains("mcp__thinspace__read_attachment"))
        XCTAssertEqual(client.turn.input.images.count, 1)
        let message = try XCTUnwrap(client.turn.initialMessage["message"] as? AgentJSON)
        let blocks = try XCTUnwrap(message["content"] as? [AgentJSON])
        XCTAssertEqual(blocks.first?["type"] as? String, "image")
        XCTAssertEqual(blocks.last?["type"] as? String, "text")
        settings.model?.supportsImages = false
        XCTAssertThrowsError(try AgentInput(settings))
    }

    func testCodexPassesImagePathAndScopedReaderOnNewAndResumedTurns() throws {
        let note = try makeNote("Plan \"東京\"\n2026.txt")
        let image = workspace.root.appendingPathComponent("Sample image.png")
        try makeImage().write(to: image)
        for session in [nil, "past"] as [String?] {
            var settings = request(.chatgpt, session: session)
            settings.files = [image, note]
            let client = try Conversation(settings, workspace)
            try client.feed(["id": 1])
            let config = try XCTUnwrap(client.params["config"] as? AgentJSON)
            XCTAssertEqual(config["features.shell_tool"] as? Bool, false)
            let servers = try XCTUnwrap(config["mcp_servers"] as? [String: AgentJSON])
            XCTAssertEqual(servers.count, 1)
            try checkReader(servers["thinspace"], in: client)
            XCTAssertEqual(servers["thinspace"]?["required"] as? Bool, true)
            XCTAssertEqual(client.turn.input.reader?.files.map(\.path), [note.path])

            try client.feed(["id": 2, "result": ["thread": ["id": "test"]]])
            let parts = try XCTUnwrap(client.params["input"] as? [AgentJSON])
            XCTAssertEqual(parts.compactMap { $0["type"] as? String }, ["text", "localImage"])
            XCTAssertEqual(parts.last?["path"] as? String, image.path)
            let prompt = try XCTUnwrap(parts.first?["text"] as? String)
            XCTAssertFalse(prompt.contains("NOTECODE"))
            let line = try XCTUnwrap(prompt.split(separator: "\n").last)
            let paths = try JSONDecoder().decode([String: [String]].self, from: Data(line.utf8))
            XCTAssertEqual(paths["attached"], [note.path])
        }
    }

    func testLargeImagesUsePathsInOrderEvenAlongsideConvertedFormats() throws {
        try workspace.prepare()
        let first = workspace.root.appendingPathComponent("Large.png")
        let second = workspace.root.appendingPathComponent("Convert.tiff")
        let last = workspace.root.appendingPathComponent("Last.PNG")
        let png = try makeImage()
        try png.write(to: first)
        // Extend the file past 20 MiB without allocating a large bitmap.
        let handle = try FileHandle(forWritingTo: first)
        try handle.truncate(atOffset: 21 * 1024 * 1024)
        try handle.close()
        try XCTUnwrap(NSBitmapImageRep(data: png)?.tiffRepresentation).write(to: second)
        try png.write(to: last)

        var settings = request(.chatgpt)
        settings.files = [first, second, last]
        let client = try Conversation(settings, workspace)
        try client.feed(["id": 1])
        try client.feed(["id": 2, "result": ["thread": ["id": "test"]]])
        let parts = try XCTUnwrap(client.params["input"] as? [AgentJSON])
        XCTAssertEqual(parts.compactMap { $0["type"] as? String }, ["text", "localImage", "image", "localImage"])
        XCTAssertEqual(parts.compactMap { $0["path"] as? String }, [first.path, last.path])
        XCTAssertEqual(parts.compactMap { $0["url"] as? String }.count, 1)

        for provider in [LLMProvider.claude, .gemini] {
            settings.provider = provider
            let input = try AgentInput(settings)
            XCTAssertEqual(input.images.count, 3)
            XCTAssertTrue(input.localImages.isEmpty)
        }
    }

    func testAgyGrantsOnlyOneReadOfAnExactAttachmentInTheActiveSession() throws {
        let note = try makeNote()
        var settings = request(.gemini, session: "prior")
        settings.files = [note]
        let client = try Conversation(settings, workspace)
        try client.feed(["id": 1])
        let servers = try XCTUnwrap(client.params["mcpServers"] as? [AgentJSON])
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers.first?["name"] as? String, "thinspace")
        try checkReader(servers.first, in: client)

        func permission(session: String = "prior", id: String? = "file-read", action: String = "call_mcp_tool",
                        server: String = "thinspace", tool: String = "read_attachment", path: String? = nil,
                        offerOnce: Bool = true) throws -> [String: String] {
            let raw: AgentJSON = ["ServerName": server, "ToolName": tool, "Arguments": ["path": path ?? note.path]]
            var call: AgentJSON = ["name": action, "rawInput": raw]
            if let id { call["toolCallId"] = id }
            var options = [["kind": "allow_always", "optionId": "every-time"]]
            if offerOnce { options.append(["kind": "allow_once", "optionId": "only-now"]) }
            let params: AgentJSON = ["sessionId": session, "toolCall": call, "options": options]
            try client.feed(AgentProtocol.rpc(44, "session/request_permission", params))
            let result = try XCTUnwrap(client.requests.last?["result"] as? AgentJSON)
            return try XCTUnwrap(result["outcome"] as? [String: String])
        }

        let denied = ["outcome": "cancelled"]
        XCTAssertEqual(try permission(), denied) // Replaying history, before the prompt.
        try client.feed(["id": 2])
        try client.feed(["id": 3])
        XCTAssertEqual(try permission(session: "other"), denied)
        XCTAssertEqual(try permission(id: nil), denied)
        XCTAssertEqual(try permission(id: ""), denied)
        XCTAssertEqual(try permission(action: "run_command"), denied)
        XCTAssertEqual(try permission(server: "another-server"), denied)
        XCTAssertEqual(try permission(tool: "write_attachment"), denied)
        XCTAssertEqual(try permission(path: note.path + ".bak"), denied)
        XCTAssertEqual(try permission(offerOnce: false), denied)
        XCTAssertTrue(client.activities.isEmpty)
        XCTAssertEqual(try permission(), ["outcome": "selected", "optionId": "only-now"])
        XCTAssertEqual(client.activities, ["Reading attachment…"])

        // A rendered PDF page belongs to the prompt, so it must stay out of generated media.
        let page: AgentJSON = ["type": "image", "mimeType": "image/png", "data": try makeImage().base64EncodedString()]
        let update: AgentJSON = ["sessionUpdate": "tool_call_update", "toolCallId": "file-read",
                                 "content": [["type": "content", "content": page] as AgentJSON]]
        try client.feed(["method": "session/update", "params": ["sessionId": "prior", "update": update] as AgentJSON])
        XCTAssertTrue(client.images.isEmpty)
    }

    func testReaderRejectsNeighborsOtherToolsAndSymlinkSubstitution() throws {
        let note = try makeNote()
        let neighbor = try makeNote("Neighbor.txt", contents: "PRIVATE")
        var settings = request(.chatgpt)
        settings.files = [note]
        let reader = try XCTUnwrap(AgentInput(settings).reader)
        let result = try read(reader, path: note.path)
        XCTAssertEqual((result["content"] as? [AgentJSON])?.first?["text"] as? String, "NOTECODE")
        XCTAssertEqual(try read(reader, path: neighbor.path)["isError"] as? Bool, true)
        XCTAssertEqual(try read(reader, path: note.path, tool: "write_attachment")["isError"] as? Bool, true)

        // Even a symlink pointing to the same inode must never bypass the path check.
        let moved = workspace.root.appendingPathComponent("Moved.txt")
        try FileManager.default.moveItem(at: note, to: moved)
        XCTAssertEqual(try read(reader, path: note.path)["isError"] as? Bool, true)
        try FileManager.default.createSymbolicLink(at: note, withDestinationURL: moved)
        XCTAssertEqual(try read(reader, path: note.path)["isError"] as? Bool, true)
        XCTAssertThrowsError(try AgentInput(settings))
    }

    func testOnlyUserSelectedDocumentsWithMatchingHistoryMetadataCanBeReopened() throws {
        let note = try makeNote()
        let other = try makeNote("Other.txt")
        let document = try AgentDocument(url: note)
        let invalid = [
            ChatMessage(role: .user, text: note.path, attachments: [note]), // Pre-reader history.
            ChatMessage(role: .user, text: "", attachments: [note], documents: [document], isError: true),
            ChatMessage(role: .user, text: "", attachments: [other], documents: [document]),
            ChatMessage(role: .assistant, text: "", attachments: [note], documents: [document])
        ]
        var followUp = request(.chatgpt)
        followUp.text = "Read \(note.path)"
        followUp.history = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(invalid))
        XCTAssertNil(try AgentInput(followUp).reader)
        followUp.session = "prior"
        XCTAssertNil(try AgentInput(followUp).reader)

        followUp.history.append(ChatMessage(role: .user, text: "", attachments: [note], documents: [document]))
        for temporary in [false, true] {
            followUp.temporary = temporary
            let input = try AgentInput(followUp)
            XCTAssertTrue(input.documents.isEmpty)
            XCTAssertEqual(input.reader?.files, [document])
        }

        // Replacing a file with another of the same size requires a fresh selection.
        try Data("REPLACED".utf8).write(to: note, options: .atomic)
        let stale = try XCTUnwrap(AgentInput(followUp).reader)
        XCTAssertEqual(try read(stale, path: note.path)["isError"] as? Bool, true)
        followUp.files = [note]
        let refreshed = try XCTUnwrap(AgentInput(followUp).reader)
        XCTAssertEqual(refreshed.files.count, 1)
        let result = try read(refreshed, path: note.path)
        XCTAssertEqual((result["content"] as? [AgentJSON])?.first?["text"] as? String, "REPLACED")
    }

    func testReaderManifestIsPrivateContainsOnlyReferencesAndExpiresWithTurn() throws {
        let note = try makeNote()
        var settings = request(.claude, temporary: true)
        settings.files = [note]
        let folder = try autoreleasepool {
            let input = try AgentInput(settings)
            let reader = try XCTUnwrap(input.reader)
            let folder = reader.manifest.deletingLastPathComponent()
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            let data = try Data(contentsOf: reader.manifest)
            XCTAssertEqual(try JSONDecoder().decode([AgentDocument].self, from: data), input.documents)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("NOTECODE"))
            return folder
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "NOTECODE")
    }

    func testPDFReadsSelectedTextOrScannedPagesOnDemandBeyondPageTwelve() throws {
        try workspace.prepare()
        let url = workspace.root.appendingPathComponent("notes.pdf")
        var rectangle = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &rectangle, nil))
        for page in 1...35 {
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 20, y: 20, width: 80, height: 40))
            if page != 4 {
                let label = NSAttributedString(string: "Secret-\(page)", attributes: [.font: NSFont.systemFont(ofSize: 16)])
                context.textPosition = CGPoint(x: 20, y: 250)
                CTLineDraw(CTLineCreateWithAttributedString(label), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        var settings = request(.chatgpt)
        settings.files = [url]
        let input = try AgentInput(settings)
        XCTAssertTrue(input.images.isEmpty && input.localImages.isEmpty)
        XCTAssertTrue(input.text.contains(url.path))
        XCTAssertFalse(input.text.contains("Secret"))
        let file = try XCTUnwrap(input.reader?.files.first)
        let range = try file.read(["page": 34, "end_page": 35])
        let text = try XCTUnwrap(range.first?["text"] as? String)
        XCTAssertTrue(text.contains("35 pages"))
        XCTAssertTrue(text.contains("Secret-34"))
        XCTAssertTrue(text.contains("Secret-35"))
        XCTAssertFalse(text.contains("Secret-33"))
        XCTAssertEqual(range.count, 1)
        for args: AgentJSON in [["page": 4], ["page": 35, "as_image": true]] {
            let result = try file.read(args)
            XCTAssertEqual(result.last?["type"] as? String, "image")
            XCTAssertFalse(try XCTUnwrap(result.last?["data"] as? String).isEmpty)
        }
        XCTAssertThrowsError(try file.read(["page": 36]))
        XCTAssertThrowsError(try file.read(["page": 0]))
        XCTAssertThrowsError(try file.read(["page": 10, "end_page": 2]))
    }

    func testGeneratedImageEventValidatesBytesAndRejectsOutsideFile() throws {
        let client = try Conversation(request(.chatgpt), workspace)
        try client.feed(["id": 2, "result": ["thread": ["id": "test"]]])
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: outside) }
        let image = try makeImage()
        try image.write(to: outside)
        for item in [["type": "imageGeneration", "savedPath": outside.path],
                     ["type": "imageGeneration", "result": Data("no image".utf8).base64EncodedString()]] {
            try client.feed(["method": "item/completed", "params": ["item": item]])
        }
        XCTAssertEqual(client.images.count, 0)
        try client.feed(["method": "item/completed", "params": ["item": [
            "type": "imageGeneration", "result": image.base64EncodedString()]]])
        XCTAssertEqual(client.images, [image])
        try client.feed(["method": "turn/completed", "params": ["turn": ["status": "completed"]]])
        XCTAssertTrue(client.turn.completed)
    }

    func testAgyImageToolAndMessageEventsProduceOnePreview() throws {
        let client = try Conversation(request(.gemini), workspace)
        try client.feed(["id": 2, "result": ["sessionId": "active"]])
        try client.feed(["id": 3, "result": AgentJSON()])
        let png = try makeImage()
        let media: AgentJSON = ["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()]
        let tool: AgentJSON = ["sessionUpdate": "tool_call_update",
                               "content": [["type": "content", "content": media] as AgentJSON]]
        let answer: AgentJSON = ["sessionUpdate": "agent_message_chunk", "content": media]
        for update in [tool, answer] {
            try client.feed(["method": "session/update", "params": ["sessionId": "active", "update": update] as AgentJSON])
        }
        try client.feed(["id": 4, "result": ["stopReason": "end_turn"]])
        XCTAssertEqual(client.images, [png])
        XCTAssertTrue(client.turn.completed)
    }

    private func makeImage() throws -> Data {
        let sample = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(sample.representation(using: .png, properties: [:]))
    }

    func testBinaryFolderAndOverlongTextCannotBeSent() throws {
        try workspace.prepare()
        let file = workspace.root.appendingPathComponent("sample.bin")
        try Data([0, 0, 1, 0, 4]).write(to: file)
        var settings = request(.gemini)
        for url in [file, workspace.root, URL(string: "https://example.com")!] {
            settings.files = [url]
            XCTAssertThrowsError(try AgentInput(settings))
        }
        settings.files = []
        settings.text = String(repeating: "Z", count: AgentInput.maxText + 1)
        XCTAssertThrowsError(try AgentInput(settings))
    }
}
