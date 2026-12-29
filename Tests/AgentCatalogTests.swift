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
