import Foundation
import XCTest
@testable import Thinspace

final class AgentCatalogTests: XCTestCase {
    func testCodexUsesProviderIDsAndHidesUnavailableEntries() throws {
        let options: [AgentJSON] = [
            ["reasoningEffort": "low", "description": "Fast"],
            ["reasoningEffort": "high", "description": "Deep"]
        ]
        let models = AgentCatalog.codexModels([
            ["model": "unavailable", "hidden": true],
            ["displayName": "Missing ID"],
            ["model": "model-x", "displayName": "Model-X", "inputModalities": ["text"],
             "supportedReasoningEfforts": options, "defaultReasoningEffort": "high", "isDefault": true]
        ])
        XCTAssertEqual(models.count, 1)
        let model = try XCTUnwrap(models.first)
        XCTAssertEqual(model.name, "Model X")
        XCTAssertEqual(model.id, "model-x")
        XCTAssertTrue(model.isDefault)
        XCTAssertFalse(model.supportsImages)
        XCTAssertEqual(model.efforts, ["low", "high"])
        XCTAssertEqual(model.defaultEffort, "high")
    }

    func testClaudeAliasesResolveOnceWithSeparateEffortLevels() throws {
        let models = AgentCatalog.claudeModels([
            ["value": "default", "displayName": "Default", "resolvedModel": "claude-sonnet-5-6",
             "supportedEffortLevels": ["low", "medium", "high"]],
            ["value": "sonnet", "displayName": "Sonnet", "resolvedModel": "claude-sonnet-5-6"],
            ["value": "haiku", "displayName": "Haiku"]
        ])
        XCTAssertEqual(models.map(\.name), ["Sonnet 5.6", "Haiku"])
        XCTAssertEqual(models.map(\.id), ["claude-sonnet-5-6", "haiku"])
        XCTAssertEqual(models.first?.defaultEffort, "medium")
        XCTAssertEqual(models.last?.efforts, [])
        XCTAssertTrue(try XCTUnwrap(models.first).isDefault)
    }

    func testAgyGroupsOnlyVariantsThatExist() throws {
        let models = AgentCatalog.agyModels("""
        Unknown heading
        gemini-a-high\tGemini A (High)
        gemini-a-low\tGemini A (Low)
        gemini-b\tGemini B
        gemini-a-high\tGemini A (High)
        """)
        XCTAssertEqual(models.map(\.name), ["Gemini A", "Gemini B"])
        let model = try XCTUnwrap(models.first)
        XCTAssertEqual(model.efforts, ["low", "high"])
        XCTAssertEqual(model.defaultEffort, "high")
        XCTAssertEqual(model.requestID(effort: "low"), "gemini-a-low")
        XCTAssertEqual(models.last?.requestID(effort: nil), "gemini-b")
    }

    func testWorkspaceInstallsMissingInstructionsAndPreservesCustomInstructions() throws {
        let workspace = NativeWorkspace(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try workspace.prepare()
        let claude = workspace.root.appendingPathComponent("CLAUDE.md")
        let agents = workspace.root.appendingPathComponent("AGENTS.md")
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8), try String(contentsOf: agents, encoding: .utf8))
        try "My own instructions".write(to: claude, atomically: true, encoding: .utf8)
        try workspace.prepare()
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8), "My own instructions")
        XCTAssertTrue(try String(contentsOf: agents, encoding: .utf8).contains("search assistant"))
    }

    func testWorkspaceUpgradesOnlyUnmodifiedInstructionTemplates() throws {
        let workspace = NativeWorkspace(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try workspace.prepare()
        let agents = workspace.root.appendingPathComponent("AGENTS.md")
        let claude = workspace.root.appendingPathComponent("CLAUDE.md")
        let external = workspace.root.appendingPathComponent("template.md")
        let original = NativeWorkspace.previousInstructions + "\n"
        XCTAssertFalse(original.contains("read_attachment"))
        try original.write(to: agents, atomically: true, encoding: .utf8)
        try original.write(to: external, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: claude)
        try FileManager.default.createSymbolicLink(at: claude, withDestinationURL: external)

        try workspace.prepare()
        let instructions = try String(contentsOf: agents, encoding: .utf8)
        XCTAssertEqual(instructions, NativeWorkspace.instructions + "\n")
        XCTAssertTrue(instructions.contains("read_attachment"))
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8), original)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: claude.path), external.path)
    }

    func testDocumentTemplateUpgradePreservesEvenASingleEditedByte() throws {
        let workspace = NativeWorkspace(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try workspace.prepare()
        let agents = workspace.root.appendingPathComponent("AGENTS.md")
        let claude = workspace.root.appendingPathComponent("CLAUDE.md")
        let original = NativeWorkspace.documentInstructions + "\n"
        let edited = original.replacingOccurrences(of: "Mac chat app", with: "mac chat app")
        XCTAssertNotEqual(original, edited)
        try edited.write(to: agents, atomically: true, encoding: .utf8)
        try original.write(to: claude, atomically: true, encoding: .utf8)

        try workspace.prepare()
        XCTAssertEqual(try String(contentsOf: agents, encoding: .utf8), edited)
        XCTAssertEqual(try String(contentsOf: claude, encoding: .utf8), NativeWorkspace.instructions + "\n")
    }

    func testReplyFormatReachesAllThreeProvidersWithoutChangingTheUserMessage() throws {
        let message = "Build an interactive demo."
        func turn(_ provider: LLMProvider) throws -> AgentTurn {
            let request = AgentRequest(provider: provider, model: nil, effort: nil, session: nil, temporary: false,
                                       text: message, files: [])
            return AgentTurn(request, input: try AgentInput(request), workspace: .home) { _ in }
        }
        func params(_ turn: AgentTurn, after response: AgentJSON) throws -> AgentJSON {
            var sent: AgentJSON?
            _ = try turn.receive(JSONSerialization.data(withJSONObject: response)) { sent = $0["params"] as? AgentJSON }
            return try XCTUnwrap(sent)
        }

        let format = NativeWorkspace.replyFormat
        for marker in ["$...$", "$$...$$", "\\$10", "```artifact filename.html", "inline CSS and JavaScript"] {
            XCTAssertTrue(format.contains(marker), "Missing formatting guidance for \(marker)")
        }
        XCTAssertTrue(NativeWorkspace.instructions.contains(format))
        let codex = try turn(.chatgpt)
        let setup = try params(codex, after: ["id": 1])
        XCTAssertEqual(setup["developerInstructions"] as? String, NativeWorkspace.instructions)
        XCTAssertEqual(codex.input.text, message)
        let claude = try turn(.claude)
        let options = claude.arguments.drop(while: { $0 != "--append-system-prompt" })
        XCTAssertEqual(options.dropFirst().first, NativeWorkspace.instructions)
        XCTAssertEqual(claude.input.text, message)
        let agy = try turn(.gemini)
        let prompt = try params(agy, after: ["id": 2, "result": ["sessionId": "active"]])
        let parts = try XCTUnwrap(prompt["prompt"] as? [AgentJSON])
        let text = try XCTUnwrap(parts.first?["text"] as? String)
        XCTAssertTrue(text.contains(format))
        XCTAssertTrue(text.hasSuffix(message))
        XCTAssertEqual(agy.request.text, message)
    }

    func testAgyFormattingPreservesCharacterBudgetAndTemporaryContext() throws {
        var request = AgentRequest(provider: .gemini, model: nil, effort: nil, session: nil, temporary: true,
                                   text: String(repeating: "a", count: AgentInput.maxText), files: [])
        XCTAssertNoThrow(try AgentInput(request))
        request.text += "a"
        XCTAssertThrowsError(try AgentInput(request))
        request.text = "Follow-up"
        request.history = [ChatMessage(role: .user, text: "Earlier message")]
        let input = try AgentInput(request)
        XCTAssertTrue(input.text.contains(NativeWorkspace.replyFormat))
        XCTAssertTrue(input.text.contains("Earlier message"))
        XCTAssertTrue(input.text.hasSuffix("Follow-up"))
    }

    func testConcurrentFirstRunHasConsistentInstructions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = NativeWorkspace(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask { try workspace.prepare() } }
            try await group.waitForAll()
        }
        let text = try String(contentsOf: root.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        XCTAssertEqual(text, NativeWorkspace.instructions + "\n")
    }

    func testAgentErrorsAvoidShowingRawProviderOutput() {
        let privateText = "do not log this"
        for (detail, expected) in [("401", "claude auth login"), ("quota exceeded", "usage limit"),
                                   ("model not supported", "different option"), ("session lost", "resume"),
                                   ("something else", "connection")] {
            let error = AgentFailure.reported("\(detail) \(privateText)", provider: .claude)
            XCTAssertTrue(error.message.contains(expected))
            XCTAssertFalse(error.message.contains(privateText))
        }
    }

    @MainActor
    func testDelayedCheckDoesNotReplaceNewModelChoice() async throws {
        let catalog = AgentCatalog { _, _, _, models in
            if !models { Thread.sleep(forTimeInterval: 0.1) }
            return AgentInfo(executable: URL(fileURLWithPath: "/test"), version: models ? "new" : "old",
                             availability: .ready, models: models ? [AgentModel(id: "test", name: "Test")] : [])
        }
        catalog.refresh(.chatgpt)
        catalog.refresh(.chatgpt, includingModels: true)
        try await Task.sleep(for: .milliseconds(210))
        XCTAssertEqual(catalog[.chatgpt].version, "new")
        catalog.refresh(.chatgpt)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(catalog[.chatgpt].models.first?.id, "test")
    }
}
