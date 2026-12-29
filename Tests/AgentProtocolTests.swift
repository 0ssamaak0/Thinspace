import AppKit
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

    func testCodexNewTurnAndResumeSendModelEffortAndReadOnlyPolicy() throws {
        for session in [nil, "past"] as [String?] {
            let client = try Conversation(request(.chatgpt, session: session), workspace)
            try client.feed(["id": 1, "result": AgentJSON()])
            XCTAssertEqual(client.method, session == nil ? "thread/start" : "thread/resume")
            XCTAssertEqual(client.params["threadId"] as? String, session)
            XCTAssertEqual(client.params["cwd"] as? String, workspace.root.path)
            XCTAssertEqual(client.params["sandbox"] as? String, "read-only")
            XCTAssertEqual(client.params["approvalPolicy"] as? String, "never")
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
        try client.feed(["type": "stream_event", "event": ["delta": ["type": "text_delta", "text": "first"]]])
        XCTAssertEqual(client.text, "first")
        try client.feed(["type": "result", "subtype": "success", "session_id": session,
                         "result": "first second", "is_error": false])
        XCTAssertEqual(client.text, "first second")
        XCTAssertEqual(client.sessions, [session])
        XCTAssertTrue(client.turn.completed)
    }

    func testNoPermissionPromptsAreApproved() throws {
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

    func testImageAndTextInputAreInlineWithoutOriginalPath() throws {
        try workspace.prepare()
        var settings = request(.claude)
        let image = workspace.root.appendingPathComponent("test.png")
        try makeImage().write(to: image)
        let note = workspace.root.appendingPathComponent("sample notes.txt")
        try Data("NOTECODE".utf8).write(to: note)
        settings.files = [image, note]
        let client = try Conversation(settings, workspace)
        XCTAssertTrue(client.turn.input.text.contains("NOTECODE"))
        XCTAssertFalse(client.turn.input.text.contains(workspace.root.path))
        XCTAssertEqual(client.turn.input.images.count, 1)
        let message = try XCTUnwrap(client.turn.initialMessage["message"] as? AgentJSON)
        let blocks = try XCTUnwrap(message["content"] as? [AgentJSON])
        XCTAssertEqual(blocks.first?["type"] as? String, "image")
        XCTAssertEqual(blocks.last?["type"] as? String, "text")
        settings.model?.supportsImages = false
        XCTAssertThrowsError(try AgentInput(settings))
    }

    func testPDFBecomesAnImagePerPage() throws {
        try workspace.prepare()
        let url = workspace.root.appendingPathComponent("notes.pdf")
        var rectangle = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &rectangle, nil))
        for _ in 1...2 {
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 20, y: 20, width: 80, height: 40))
            context.endPDFPage()
        }
        context.closePDF()
        var settings = request(.chatgpt)
        settings.files = [url]
        let input = try AgentInput(settings)
        XCTAssertEqual(input.images.count, 2)
        XCTAssertTrue(input.text.contains("page 2"))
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
