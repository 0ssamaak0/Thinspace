import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Thinspace

@MainActor
final class SplitComposerTests: XCTestCase {
    private func fixture(ready: Bool = true, executable: URL? = nil) throws -> (NativeComposer, UserDefaults, URL) {
        let id = UUID().uuidString
        let suite = "Thinspace.Tests." + id
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let workspace = NativeWorkspace(root: directory)
        let catalog = AgentCatalog(workspace: workspace) { _, _, _, _ in
            AgentInfo(executable: executable ?? URL(fileURLWithPath: "/usr/bin/false"),
                      availability: ready ? .ready : .signedOut, models: [
                        AgentModel(id: "first", name: "First", isDefault: true),
                        AgentModel(id: "second", name: "Second", efforts: ["low", "high"], defaultEffort: "low"),
                        AgentModel(id: "variable", name: "Variable", efforts: ["none", "low", "high", "xhigh"],
                                   defaultEffort: "high"),
                        AgentModel(id: "fixed", name: "Fixed", efforts: ["auto"], defaultEffort: "unsupported")
                      ])
        }
        let store = NativeHistory(directory: directory.appendingPathComponent("Saved"))
        let composer = NativeComposer(catalog: catalog, store: store, defaults: defaults)
        return (composer, defaults, directory)
    }

    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw URLError(.timedOut)
    }

    func testFreshInstallRequiresChoiceAndRemembersNativeProvider() async throws {
        let (composer, defaults, _) = try fixture()
        let coordinator = AppCoordinator(defaults: defaults, native: composer)
        XCTAssertNil(coordinator.mode)
        XCTAssertTrue(coordinator.capabilities.isEmpty)
        XCTAssertNil(coordinator.webSession)
        coordinator.selectMode(.native, nativeProvider: .gemini)
        try await wait { composer.info.availability == .ready }
        XCTAssertEqual(defaults.string(forKey: ChatMode.key), "native")
        XCTAssertEqual(defaults.string(forKey: NativeComposer.providerKey), "gemini")
        XCTAssertEqual(coordinator.activeProvider, .gemini)
        XCTAssertFalse(coordinator.capabilities.contains(.projects))
        XCTAssertNil(coordinator.webSession)
        let reopened = AppCoordinator(defaults: defaults, native: NativeComposer(catalog: composer.catalog, defaults: defaults))
        XCTAssertEqual(reopened.mode, .native)
        XCTAssertEqual(reopened.activeProvider, .gemini)
    }

    func testModelAndEffortAreRememberedSeparatelyPerProvider() async throws {
        let (composer, defaults, _) = try fixture()
        composer.activate()
        try await wait { composer.info.availability == .ready }
        XCTAssertEqual(composer.model?.id, "first")
        composer.chooseModel("second")
        composer.chooseEffort("high")
        composer.chooseEffort("nonexistent")
        composer.chooseModel("nonexistent")
        XCTAssertEqual(composer.model?.id, "second")
        XCTAssertEqual(composer.effort, "high")
        composer.switchProvider(.claude)
        try await wait { composer.info.availability == .ready }
        XCTAssertEqual(composer.model?.id, "first")
        XCTAssertNil(composer.effort)
        composer.switchProvider(.chatgpt)
        try await wait { composer.info.availability == .ready }
        let reboot = NativeComposer(catalog: composer.catalog, defaults: defaults)
        XCTAssertEqual(reboot.model?.id, "second")
        XCTAssertEqual(reboot.effort, "high")
    }

    func testEffortStepsFollowOnlyTheSelectedModelsChoices() async throws {
        let (composer, _, _) = try fixture()
        composer.refresh()
        try await wait { composer.info.availability == .ready }

        composer.chooseModel("variable")
        XCTAssertEqual(composer.effort, "high")
        for step in ["none", "low", "high", "xhigh"] {
            composer.chooseEffort(step)
            XCTAssertEqual(composer.effort, step)
        }
        composer.chooseEffort("medium")
        XCTAssertEqual(composer.effort, "xhigh")

        composer.chooseModel("fixed")
        XCTAssertEqual(composer.effort, "auto")
        composer.chooseEffort("xhigh")
        XCTAssertEqual(composer.effort, "auto")
        composer.chooseModel("first")
        composer.chooseEffort("auto")
        XCTAssertNil(composer.effort)
    }

    func testOverlappingEffortChoicesAreRememberedPerModel() async throws {
        let (composer, defaults, _) = try fixture()
        composer.refresh()
        try await wait { composer.info.availability == .ready }

        composer.chooseModel("second")
        composer.chooseEffort("high")
        composer.chooseModel("variable")
        composer.chooseEffort("low")
        composer.chooseModel("fixed")
        composer.chooseModel("first")

        let reopened = NativeComposer(catalog: composer.catalog, defaults: defaults)
        XCTAssertNil(reopened.effort)
        reopened.chooseModel("second")
        XCTAssertEqual(reopened.effort, "high")
        reopened.chooseModel("variable")
        XCTAssertEqual(reopened.effort, "low")
    }

    func testModelPickerPreservesDraftAndCaretThroughRefreshAndDismissal() async throws {
        let (composer, _, directory) = try fixture()
        let file = directory.appendingPathComponent("note.txt").standardizedFileURL
        try Data("note".utf8).write(to: file)
        composer.text = "A🌙 draft"
        composer.replaceQuote("quoted")
        composer.addFiles([file])
        let caret = NSRange(location: "A🌙".utf16.count, length: 0)
        composer.selection = caret
        let revision = composer.draftRevision

        composer.setPickerOpen(true)
        composer.refresh()
        try await wait { composer.info.availability == .ready }
        composer.chooseModel("variable")
        composer.chooseEffort("xhigh")
        XCTAssertTrue(composer.pickerOpen)
        composer.setPickerOpen(false)
        composer.requestFocus()

        XCTAssertFalse(composer.pickerOpen)
        XCTAssertEqual(composer.effort, "xhigh")
        XCTAssertEqual(composer.draftRevision, revision)
        XCTAssertEqual(composer.text, "A🌙 draft")
        XCTAssertEqual(composer.selection, caret)
        XCTAssertEqual(composer.quote, "quoted")
        XCTAssertEqual(composer.files, [file])
    }

    func testDraftIsolationAndTemporaryChatRestore() throws {
        let (composer, _, _) = try fixture()
        composer.text = "unsent"
        composer.selection = NSRange(location: 2, length: 1)
        composer.replaceQuote("quoted")
        let key = composer.chat.id
        composer.toggleTemporary()
        XCTAssertTrue(composer.isTemporary)
        XCTAssertFalse(composer.hasDraft)
        XCTAssertNotEqual(composer.chat.id, key)
        composer.text = "private"
        composer.toggleTemporary()
        XCTAssertEqual(composer.text, "unsent")
        XCTAssertEqual(composer.quote, "quoted")
        XCTAssertEqual(composer.selection.location, 2)
        XCTAssertEqual(composer.chat.id, key)
        composer.switchProvider(.gemini)
        XCTAssertFalse(composer.hasDraft)
        composer.text = "second chat"
        composer.switchProvider(.chatgpt)
        XCTAssertEqual(composer.text, "unsent")
        composer.switchProvider(.gemini)
        XCTAssertEqual(composer.text, "second chat")
    }

    func testUnavailableProviderKeepsUnsentText() async throws {
        let (composer, _, _) = try fixture(ready: false)
        composer.activate()
        try await wait { composer.info.availability == .signedOut }
        composer.text = "still here"
        XCTAssertFalse(composer.canSend)
        composer.send()
        XCTAssertTrue(composer.chat.messages.isEmpty)
        XCTAssertEqual(composer.text, "still here")
    }

    func testBrowsingHistoryDoesNotLoseANewDraft() throws {
        let (composer, _, _) = try fixture()
        let id = composer.chat.id
        composer.text = "preserve this"
        composer.open(NativeChat(provider: composer.provider, messages: [ChatMessage(role: .user, text: "past")]))
        XCTAssertTrue(composer.hasConversation)
        XCTAssertFalse(composer.hasDraft)
        composer.newChat()
        XCTAssertEqual(composer.text, "preserve this")
        XCTAssertEqual(composer.chat.id, id)
    }

    func testChatBarExpandButtonFollowsTheCurrentConversation() throws {
        let (composer, _, _) = try fixture()
        let bar = ChatBarSession.native(composer)
        XCTAssertFalse(bar.showsExpandButton)
        composer.text = "A draft is not a conversation"
        XCTAssertFalse(bar.showsExpandButton)
        composer.open(NativeChat(provider: composer.provider, messages: [ChatMessage(role: .user, text: "History")]))
        XCTAssertTrue(bar.showsExpandButton)
        composer.toggleTemporary()
        XCTAssertFalse(bar.showsExpandButton)
        composer.toggleTemporary()
        XCTAssertTrue(bar.showsExpandButton)
        composer.newChat()
        XCTAssertFalse(bar.showsExpandButton)
        XCTAssertTrue(ChatBarSession.web(WebViewModel(preload: false)).showsExpandButton)
    }

    private func loadHistory(_ chats: [NativeChat], into composer: NativeComposer,
                             directory: URL) async throws -> NativeHistory {
        let history = NativeHistory(directory: directory.appendingPathComponent("Saved"))
        for chat in chats { try await history.save(chat) }
        composer.activate(selecting: .claude)
        try await wait { composer.info.availability == .ready && composer.conversations.count == chats.count }
        return history
    }

    func testUnifiedHistoryRestoresChatDraftsAndProviderPreferences() async throws {
        let (composer, defaults, directory) = try fixture()
        let first = NativeChat(provider: .claude, updated: Date(timeIntervalSince1970: 1),
                               messages: [ChatMessage(role: .user, text: "First")])
        let second = NativeChat(provider: .gemini, updated: Date(timeIntervalSince1970: 2),
                                messages: [ChatMessage(role: .user, text: "Second")])
        let third = NativeChat(provider: .claude, updated: Date(timeIntervalSince1970: 3),
                               messages: [ChatMessage(role: .user, text: "Third")])
        _ = try await loadHistory([first, second, third], into: composer, directory: directory)
        XCTAssertEqual(composer.conversations, [third, second, first])
        composer.chooseModel("second")
        composer.chooseEffort("high")
        composer.open(first)
        composer.text = "first draft"
        composer.open(second)
        try await wait { composer.info.availability == .ready }
        XCTAssertEqual(composer.chat, second)
        XCTAssertEqual(defaults.string(forKey: NativeComposer.providerKey), "gemini")
        XCTAssertEqual(composer.model?.id, "first")
        XCTAssertFalse(composer.hasDraft)
        composer.text = "second draft"
        composer.open(third)
        try await wait { composer.info.availability == .ready }
        XCTAssertEqual(composer.chat, third)
        XCTAssertEqual(composer.model?.id, "second")
        XCTAssertEqual(composer.effort, "high")
        XCTAssertFalse(composer.hasDraft)
        composer.open(first)
        XCTAssertEqual(composer.text, "first draft")
        composer.open(second)
        XCTAssertEqual(composer.text, "second draft")
    }

    func testForgettingAnotherProvidersLastChatPreventsItsReturn() async throws {
        let (composer, _, directory) = try fixture()
        let saved = NativeChat(provider: .claude, messages: [ChatMessage(role: .user, text: "Saved")])
        _ = try await loadHistory([saved], into: composer, directory: directory)
        composer.open(saved)
        composer.text = "discard this"
        composer.switchProvider(.gemini)
        let active = composer.chat
        composer.forget(saved)
        XCTAssertEqual(composer.chat, active)
        XCTAssertTrue(composer.conversations.isEmpty)
        composer.switchProvider(.claude)
        XCTAssertEqual(composer.provider, .claude)
        XCTAssertNotEqual(composer.chat.id, saved.id)
        XCTAssertFalse(composer.hasConversation)
        XCTAssertFalse(composer.hasDraft)
    }

    func testTemporaryChatCannotOpenOrForgetSavedHistory() async throws {
        let (composer, _, directory) = try fixture()
        let saved = NativeChat(provider: .claude, messages: [ChatMessage(role: .user, text: "Saved")])
        let history = try await loadHistory([saved], into: composer, directory: directory)
        composer.toggleTemporary()
        let temporary = composer.chat
        composer.text = "private draft"
        composer.open(saved)
        composer.forget(saved)
        XCTAssertTrue(composer.isTemporary)
        XCTAssertEqual(composer.chat, temporary)
        XCTAssertEqual(composer.text, "private draft")
        XCTAssertEqual(composer.conversations, [saved])
        composer.toggleTemporary()
        let stored = await history.load()
        XCTAssertEqual(stored, [saved])
    }

    func testCancelEditingRestoresDraftWithoutChangingMessages() throws {
        let (composer, _, directory) = try fixture()
        let note = directory.appendingPathComponent("Original.txt")
        let draft = directory.appendingPathComponent("Draft.txt")
        for file in [note, draft] { try Data("sample".utf8).write(to: file) }
        let prompt = ChatMessage(role: .user, text: "Original", attachments: [note])
        let reply = ChatMessage(role: .assistant, text: "Reply")
        let original = NativeChat(provider: composer.provider, messages: [prompt, reply])
        composer.open(original)
        composer.text = "unsent"
        composer.addFiles([draft])
        composer.replaceQuote("quoted")
        composer.selection = NSRange(location: 1, length: 3)
        composer.beginEditing(reply.id)
        XCTAssertNil(composer.editingMessageID)
        composer.beginEditing(prompt.id)
        XCTAssertEqual(composer.editingMessageID, prompt.id)
        XCTAssertEqual(composer.text, prompt.text)
        XCTAssertEqual(composer.files, [note])
        XCTAssertNil(composer.quote)
        composer.text = "revised"
        composer.removeFile(note)
        XCTAssertEqual(composer.chat, original)
        composer.cancelEditing()
        XCTAssertNil(composer.editingMessageID)
        XCTAssertEqual(composer.chat, original)
        XCTAssertEqual(composer.text, "unsent")
        XCTAssertEqual(composer.files, [draft])
        XCTAssertEqual(composer.quote, "quoted")
        XCTAssertEqual(composer.selection, NSRange(location: 1, length: 3))
    }

    private func editProcess() throws -> URL {
        try localProcess(#"""
        read -r line
        printf '%s' "$line" > last-request.json
        for arg in "$@"; do
            if [ "$arg" = "--resume" ]; then exit 1; fi
        done
        printf '%s\n' '{"type":"result","subtype":"success","result":"New reply","session_id":"new-session"}'
        """#)
    }

    func testSendingEditForksAtUserMessageWithFreshSession() async throws {
        let (composer, _, directory) = try fixture(executable: editProcess())
        let prompt = ChatMessage(role: .user, text: "Old")
        let original = NativeChat(provider: .claude, updated: Date(timeIntervalSince1970: 1), session: "prior-session", messages: [
            ChatMessage(role: .user, text: "Context"), ChatMessage(role: .assistant, text: "Answer"),
            prompt, ChatMessage(role: .assistant, text: "Old reply"),
            ChatMessage(role: .user, text: "Later"), ChatMessage(role: .assistant, text: "Later reply")
        ])
        let history = try await loadHistory([original], into: composer, directory: directory)
        composer.open(original)
        composer.beginEditing(prompt.id)
        composer.text = "Revised"
        XCTAssertEqual(composer.chat, original)
        XCTAssertEqual(composer.conversations, [original])
        composer.send()
        XCTAssertNil(composer.editingMessageID)
        XCTAssertNotEqual(composer.chat.id, original.id)
        XCTAssertNil(composer.chat.session)
        try await wait { !composer.generating }
        XCTAssertEqual(composer.chat.session, "new-session")
        XCTAssertEqual(composer.chat.messages.map(\.text), ["Context", "Answer", "Revised", "New reply"])
        let request = try String(contentsOf: directory.appendingPathComponent("last-request.json"), encoding: .utf8)
        XCTAssertTrue(request.contains("Context"))
        XCTAssertTrue(request.contains("Answer"))
        XCTAssertTrue(request.contains("Revised"))
        XCTAssertFalse(request.contains("Old"))
        XCTAssertFalse(request.contains("Later"))
        XCTAssertEqual(composer.conversations, [composer.chat, original])
        let stored = await history.load()
        XCTAssertEqual(stored, [composer.chat, original])
    }

    func testSendingTemporaryEditReplacesLaterTurnsWithoutSaving() async throws {
        let (composer, _, directory) = try fixture(executable: editProcess())
        composer.activate(selecting: .claude)
        try await wait { composer.info.availability == .ready }
        composer.toggleTemporary()
        for text in ["Old", "Later"] {
            composer.text = text
            composer.send()
            try await wait { !composer.generating }
        }
        let original = composer.chat
        XCTAssertEqual(original.messages.count, 4)
        composer.beginEditing(try XCTUnwrap(original.messages.first).id)
        composer.text = "Revised"
        XCTAssertEqual(composer.chat, original)
        composer.send()
        try await wait { !composer.generating }
        XCTAssertNil(composer.editingMessageID)
        XCTAssertTrue(composer.isTemporary)
        XCTAssertNil(composer.chat.session)
        XCTAssertEqual(composer.chat.messages.map(\.text), ["Revised", "New reply"])
        let request = try String(contentsOf: directory.appendingPathComponent("last-request.json"), encoding: .utf8)
        XCTAssertTrue(request.contains("Revised"))
        XCTAssertFalse(request.contains("Old"))
        XCTAssertFalse(request.contains("Later"))
        XCTAssertTrue(composer.conversations.isEmpty)
        composer.toggleTemporary()
        let stored = await NativeHistory(directory: directory.appendingPathComponent("Saved")).load()
        XCTAssertTrue(stored.isEmpty)
    }

    func testFailedTemporaryEditRestoresBothDraftsAndTheOriginalReply() async throws {
        let executable = try localProcess(#"""
        read -r line
        case "$line" in *break-this-turn*) exit 7;; esac
        printf '%s\n' '{"type":"result","subtype":"success","result":"Original answer"}'
        """#)
        let (composer, _, _) = try fixture(executable: executable)
        composer.activate(selecting: .claude)
        try await wait { composer.info.availability == .ready }
        composer.showingHistory = true
        composer.toggleTemporary()
        var signals: [NativeReplyEvent] = []
        composer.onReplyActivity = { signals.append($0) }
        composer.text = "Original prompt"
        composer.send()
        XCTAssertEqual(composer.status, "Responding…")
        try await wait { !composer.generating }
        let original = composer.chat
        let first = try XCTUnwrap(original.messages.first)
        composer.text = "Unsent follow-up"
        composer.beginEditing(first.id)
        composer.text = "break-this-turn"
        composer.send()
        try await wait { !composer.generating }
        XCTAssertEqual(composer.chat, original)
        XCTAssertEqual(composer.text, "break-this-turn")
        XCTAssertNotNil(composer.error)
        XCTAssertEqual(composer.editingMessageID, first.id)
        composer.cancelEditing()
        XCTAssertEqual(composer.text, "Unsent follow-up")
        XCTAssertEqual(signals.map(\.phase), [.loading, .ready, .loading, .failed])
        XCTAssertEqual(Set(signals.map(\.chatID)), [original.id])
        XCTAssertEqual(signals.map(\.provider), Array(repeating: .claude, count: 4))
        XCTAssertEqual(signals[0].turnID, signals[1].turnID)
        XCTAssertNotEqual(signals[0].turnID, signals[2].turnID)
        XCTAssertEqual(signals[2].turnID, signals[3].turnID)
        var discarded: UUID?
        composer.onDiscardChat = { discarded = $0 }
        composer.toggleTemporary()
        XCTAssertEqual(discarded, original.id)
        XCTAssertTrue(composer.showingHistory)
        XCTAssertTrue(composer.conversations.isEmpty)
    }

    func testEditingSurvivesHistorySwitchAndKeepsTheOriginalDraft() async throws {
        let (composer, _, directory) = try fixture()
        let prompt = ChatMessage(role: .user, text: "First prompt")
        let first = NativeChat(provider: .claude, messages: [prompt])
        let second = NativeChat(provider: .chatgpt, messages: [ChatMessage(role: .user, text: "Other chat")])
        _ = try await loadHistory([first, second], into: composer, directory: directory)
        composer.open(first)
        composer.text = "My original draft"
        composer.beginEditing(prompt.id)
        composer.text = "Revised prompt"
        composer.open(second)
        XCTAssertNil(composer.editingMessageID)
        XCTAssertTrue(composer.text.isEmpty)
        composer.open(first)
        XCTAssertEqual(composer.editingMessageID, prompt.id)
        XCTAssertEqual(composer.text, "Revised prompt")
        composer.cancelEditing()
        XCTAssertEqual(composer.text, "My original draft")
        XCTAssertEqual(composer.chat, first)
    }

    private func localProcess(_ program: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Thinspace-" + UUID().uuidString)
        try ("#!/bin/sh\n" + program).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testNativeSendPersistsRegularChatButNotTemporaryChat() async throws {
        let executable = try localProcess(#"""
        read -r line
        printf '%s\n' '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"Hello"}}}'
        printf '%s\n' '{"type":"result","subtype":"success","result":"Hello there","session_id":"mock-session"}'
        """#)
        let (composer, _, directory) = try fixture(executable: executable)
        composer.activate(selecting: .claude)
        try await wait { composer.info.availability == .ready }
        let note = directory.appendingPathComponent("Note.txt")
        try Data("sample".utf8).write(to: note)
        composer.addFiles([note])
        composer.text = "test"
        let bar = ChatBarSession.native(composer)
        XCTAssertFalse(bar.showsExpandButton)
        composer.send()
        XCTAssertTrue(bar.showsExpandButton)
        try await wait { !composer.generating }
        XCTAssertTrue(bar.showsExpandButton)
        let history = NativeHistory(directory: directory.appendingPathComponent("Saved"))
        let persisted = await history.load()
        XCTAssertEqual(composer.chat.messages.last?.text, "Hello there")
        XCTAssertEqual(composer.chat.session, "mock-session")
        XCTAssertEqual(persisted.first?.messages.first?.documents, [try AgentDocument(url: note)])
        XCTAssertEqual(persisted, [composer.chat])
        composer.toggleTemporary()
        composer.text = "temporary test"
        XCTAssertFalse(bar.showsExpandButton)
        composer.send()
        XCTAssertTrue(bar.showsExpandButton)
        try await wait { !composer.generating }
        XCTAssertTrue(bar.showsExpandButton)
        XCTAssertEqual(composer.chat.messages.last?.text, "Hello there")
        XCTAssertNil(composer.chat.session)
        XCTAssertEqual(composer.conversations, persisted)
        let stored = await history.load()
        XCTAssertEqual(stored, persisted)
        composer.toggleTemporary()
        XCTAssertEqual(composer.chat, persisted.first)
    }

    func testFailedPartialReplyDoesNotRenewItsAttachmentGrant() async throws {
        let executable = try localProcess(#"""
        read -r line
        printf '%s\n' '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"Partial reply"}}}'
        printf '%s\n' '{"type":"result","subtype":"error","is_error":true,"result":"Stopped"}'
        """#)
        let (composer, _, directory) = try fixture(executable: executable)
        composer.activate(selecting: .claude)
        try await wait { composer.info.availability == .ready }
        let note = directory.appendingPathComponent("Unsent note.txt")
        try Data("sample".utf8).write(to: note)
        composer.addFiles([note])
        composer.send()
        try await wait { !composer.generating }
        let history = NativeHistory(directory: directory.appendingPathComponent("Saved"))
        let persisted = await history.load()
        let messages = try XCTUnwrap(persisted.first?.messages)
        XCTAssertEqual(messages.first?.attachments, [note])
        XCTAssertNil(messages.first?.documents)
        XCTAssertTrue(messages.last?.text.hasPrefix("Partial reply") == true)
        XCTAssertEqual(messages.last?.isError, true)
        let followUp = AgentRequest(provider: .claude, model: nil, effort: nil, session: nil,
                                    temporary: false, text: "Try again", files: [], history: messages)
        XCTAssertNil(try AgentInput(followUp).reader)
    }

    func testStopRevokesAccessAndRestoresDraftWithoutRecordingEmptyReply() async throws {
        let executable = try localProcess(#"""
        read -r line
        while [ "$#" -gt 1 ]; do
            if [ "$1" = "--mcp-config" ]; then
                printf '%s' "$2" > reader.pending
                /bin/mv reader.pending reader.json
                break
            fi
            shift
        done
        exec /bin/sleep 15
        """#)
        let (composer, _, directory) = try fixture(executable: executable)
        composer.activate(selecting: .claude)
        try await wait { composer.info.availability == .ready }
        let note = directory.appendingPathComponent("Note.txt")
        try Data("sample".utf8).write(to: note)
        composer.addFiles([note])
        composer.text = "cancel me"
        var activity: [ReplyPhase] = []
        composer.onReplyActivity = { activity.append($0.phase) }
        composer.send()
        let config = directory.appendingPathComponent("reader.json")
        try await wait { FileManager.default.fileExists(atPath: config.path) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? AgentJSON)
        let servers = try XCTUnwrap(json["mcpServers"] as? [String: AgentJSON])
        let arguments = try XCTUnwrap(servers["thinspace"]?["args"] as? [String])
        let manifest = URL(fileURLWithPath: try XCTUnwrap(arguments.last))
        XCTAssertEqual(AgentAttachmentTool.loadManifest(manifest), [try AgentDocument(url: note)])
        XCTAssertTrue(composer.generating)
        composer.switchProvider(.gemini)
        XCTAssertEqual(composer.provider, .claude)
        composer.stop()
        try await wait { !composer.generating }
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifest.path))
        XCTAssertEqual(composer.files, [note])
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
        XCTAssertEqual(composer.text, "cancel me")
        XCTAssertTrue(composer.conversations.isEmpty)
        XCTAssertTrue(composer.chat.messages.isEmpty)
        XCTAssertEqual(composer.error, "Response stopped.")
        XCTAssertEqual(activity, [.loading, .stopped])
    }

    func testSaveACopyKeepsOriginalBytes() throws {
        let (_, _, root) = try fixture()
        let source = root.appendingPathComponent("result.csv")
        let target = root.appendingPathComponent("export.csv")
        let data = Data("a,b\n1,2".utf8)
        try data.write(to: source)
        try NativeArtifacts.export(source, to: target)
        XCTAssertEqual(try Data(contentsOf: source), data)
        XCTAssertEqual(try Data(contentsOf: target), data)
        XCTAssertThrowsError(try NativeArtifacts.export(source, to: URL(string: "https://example.com/")!))
    }

    func testCLIExitRestoresPendingTurnAndAttachments() async throws {
        let (composer, _, directory) = try fixture()
        composer.activate()
        try await wait { composer.info.availability == .ready }
        let file = directory.appendingPathComponent("sample.txt")
        try Data("read me".utf8).write(to: file)
        composer.addFiles([file])
        composer.text = "try again"
        composer.send()
        try await wait { !composer.generating }
        XCTAssertEqual(composer.text, "try again")
        XCTAssertEqual(composer.files, [file])
        XCTAssertTrue(composer.chat.messages.isEmpty)
        XCTAssertNotNil(composer.error)
    }

    func testDropFromFileURLsInsideEditorPreservesOrderAndRejectsLateDrops() throws {
        let (composer, _, directory) = try fixture()
        let files = ["file 💬 #1.txt", "عربي.txt"].map { directory.appendingPathComponent($0) }
        for file in files { try Data("sample".utf8).write(to: file) }
        let editor = SplitDraftEditor.Editor(frame: NSRect(x: 0, y: 0, width: 400, height: 32))
        editor.composer = composer
        editor.presented = true
        editor.isEditable = true
        editor.isRichText = false
        editor.delegate = editor
        editor.apply(text: composer.text, selection: composer.selection, revision: composer.draftRevision)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects(files.map { $0 as NSURL }))
        let drag = FileDrag(board)
        XCTAssertEqual(editor.draggingEntered(drag), .copy)
        XCTAssertTrue(composer.isDropTargeted)
        XCTAssertTrue(editor.prepareForDragOperation(drag))
        XCTAssertTrue(editor.performDragOperation(drag))
        XCTAssertEqual(composer.files, files)
        XCTAssertFalse(composer.isDropTargeted)
        XCTAssertTrue(composer.text.isEmpty)
        composer.addFiles(files)
        XCTAssertEqual(composer.files.count, 2)
        XCTAssertEqual(editor.draggingEntered(drag), .copy)
        editor.draggingExited(drag)
        XCTAssertFalse(composer.isDropTargeted)
        drag.draggingSourceOperationMask = .move
        XCTAssertTrue(editor.draggingEntered(drag).isEmpty)
        drag.draggingSourceOperationMask = .copy
        XCTAssertEqual(editor.draggingEntered(drag), .copy)
        composer.toggleTemporary()
        XCTAssertFalse(editor.performDragOperation(drag))
        XCTAssertTrue(composer.files.isEmpty)
        composer.toggleTemporary()
        XCTAssertEqual(composer.files, files)
    }

    private func findEditor(in view: NSView) -> SplitDraftEditor.Editor? {
        if let editor = view as? SplitDraftEditor.Editor { return editor }
        for child in view.subviews {
            if let editor = findEditor(in: child) { return editor }
        }
        return nil
    }

    func testLensFitsThePanelAndRevealsTextOnlyOverGlass() {
        XCTAssertLessThan(ChatBarLens.closeDuration, ChatBarLens.openDuration)
        for width in [372.0, 388, 476, 668, 680] {
            for height in [58.0, 99, 185, 266] {
                let bounds = CGRect(x: 0, y: 0, width: width, height: height + 52)
                for selector in [156.0, 276, width - 24] {
                    var previousEdge = width / 2
                    for i in 0...120 {
                        let lens = ChatBarLens(CGFloat(i) / 120)
                        let frame = lens.surfaces(in: bounds.size, modelWidth: selector)
                        for rect in [frame.draft, frame.plus, frame.model] where !rect.isEmpty {
                            XCTAssertTrue(bounds.insetBy(dx: -0.001, dy: -0.001).contains(rect))
                        }
                        XCTAssertGreaterThanOrEqual(frame.draft.maxX + 0.001, previousEdge)
                        previousEdge = frame.draft.maxX
                        if lens.draftOpacity > 0 {
                            // Include the complete editor and the trailing Send button.
                            XCTAssertLessThanOrEqual(frame.draft.minX, 67)
                            XCTAssertLessThanOrEqual(frame.draft.minY, 52)
                            XCTAssertGreaterThanOrEqual(frame.draft.maxX, width - 10)
                            XCTAssertEqual(frame.draft.maxY, bounds.maxY)
                        }
                        if lens.modelOpacity > 0 {
                            XCTAssertEqual(frame.model.minY, 0)
                            XCTAssertGreaterThan(frame.draft.minY - frame.model.maxY, ChatBarLens.mergeDistance)
                        }
                    }
                    let end = ChatBarLens(1).surfaces(in: bounds.size, modelWidth: selector)
                    XCTAssertEqual(end.draft, CGRect(x: 67, y: 52, width: width - 67, height: height))
                    XCTAssertEqual(end.plus, CGRect(x: 0, y: height - 6, width: 58, height: 58))
                    XCTAssertEqual(end.model, CGRect(x: (width - selector) / 2, y: 0, width: selector, height: 42))
                }
            }
        }
    }

    func testLensSeparatesFromOneBeadAndSettlesWithoutResidualEffects() {
        let size = CGSize(width: 476, height: 110)
        let hidden = ChatBarLens(0)
        let start = hidden.surfaces(in: size, modelWidth: 295)
        XCTAssertEqual(hidden.glassOpacity, 0)
        XCTAssertTrue(start.plus.isEmpty && start.model.isEmpty)
        XCTAssertEqual(start.draft.width, start.draft.height)
        XCTAssertEqual(start.draft.midX, size.width / 2)
        let joined = ChatBarLens(0.55).surfaces(in: size, modelWidth: 295)
        XCTAssertTrue(joined.draft.intersects(joined.model))
        XCTAssertTrue(joined.draft.intersects(joined.plus))
        let settled = ChatBarLens(1)
        XCTAssertEqual(settled.highlight, 0)
        XCTAssertEqual(settled.glassOpacity, 1)
        XCTAssertEqual(settled.draftOpacity, 1)
        XCTAssertEqual(settled.modelOpacity, 1)
        XCTAssertEqual(settled.plusOpacity, 1)
        XCTAssertEqual(settled.rimOpacity, 1)
    }

    func testLensReversesFromTheLastDisplayedFrameWithoutCoasting() throws {
        var phase = LensTiming.Progress<CGFloat>()
        let open = ChatBarLens.openDuration
        let close = ChatBarLens.closeDuration
        let half = open / 2
        XCTAssertEqual(try XCTUnwrap(phase.sample(to: 1, at: half, duration: open)), 0.5, accuracy: 0.0001)
        phase.redirect(at: half)
        XCTAssertEqual(try XCTUnwrap(phase.sample(to: 0, at: half, duration: close)), 0.5, accuracy: 0.0001)

        let reopen = half + close / 4
        XCTAssertEqual(try XCTUnwrap(phase.sample(to: 0, at: reopen, duration: close)), 0.25, accuracy: 0.0001)
        phase.redirect(at: reopen)
        let next = try XCTUnwrap(phase.sample(to: 1, at: reopen + 1.0 / 120, duration: open))
        XCTAssertGreaterThan(next, 0.25)
        XCTAssertLessThan(next, 0.29)
        XCTAssertNil(phase.sample(to: 1, at: reopen + 0.75 * open, duration: open))
    }

    func testLensKeepsTheMountedEditorAndStableLayout() throws {
        let (composer, _, directory) = try fixture()
        composer.text = "A draft that should never shift\nWith a second line"
        composer.selection = NSRange(location: 2, length: 5)
        let attachment = directory.appendingPathComponent("Lens.txt")
        try Data("sample".utf8).write(to: attachment)
        composer.addFiles([attachment])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 476, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let host = NSHostingView(rootView: SplitComposer(composer: composer, compact: true))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(findEditor(in: host))
        let rect = editor.convert(editor.bounds, to: host)
        let size = host.fittingSize
        for visible in [true, false, true, false] {
            composer.presented = visible
            host.rootView = SplitComposer(composer: composer, compact: true)
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(editor === findEditor(in: host))
            XCTAssertEqual(editor.convert(editor.bounds, to: host), rect)
            XCTAssertEqual(editor.string, composer.text)
            XCTAssertEqual(editor.selectedRange(), composer.selection)
            XCTAssertEqual(composer.files, [attachment])
            XCTAssertEqual(host.fittingSize, size)
        }
    }

    func testTemporaryComposerInvertsTheEditorAndRestoresTheProviderDraft() throws {
        let (composer, _, _) = try fixture()
        composer.presented = true
        composer.text = "Saved draft"
        let savedSelection = NSRange(location: 1, length: 3)
        composer.selection = savedSelection
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 190),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            if composer.isTemporary { composer.toggleTemporary() }
        }

        for compact in [true, false] {
            func surface(_ scheme: ColorScheme) -> some View {
                SplitComposer(composer: composer, compact: compact).environment(\.colorScheme, scheme)
            }
            let host = NSHostingView(rootView: surface(.dark))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let editor = try XCTUnwrap(findEditor(in: host))
            let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]
            XCTAssertEqual(editor.effectiveAppearance.bestMatch(from: appearances), .darkAqua)
            composer.toggleTemporary()
            composer.text = "Private draft"
            let temporaryCursor = NSRange(location: 8, length: 0)
            composer.selection = temporaryCursor
            for scheme in [ColorScheme.dark, .light, .dark] {
                host.rootView = surface(scheme)
                host.layoutSubtreeIfNeeded()
                XCTAssertTrue(editor === findEditor(in: host))
                XCTAssertEqual(editor.string, "Private draft")
                XCTAssertEqual(editor.selectedRange(), temporaryCursor)
                let expected: NSAppearance.Name = scheme == .dark ? .aqua : .darkAqua
                XCTAssertEqual(editor.effectiveAppearance.bestMatch(from: appearances), expected)
                editor.effectiveAppearance.performAsCurrentDrawingAppearance {
                    for color in [editor.insertionPointColor, editor.textColor] {
                        let value = color?.usingColorSpace(.sRGB)?.redComponent ?? 0.5
                        XCTAssertTrue(scheme == .dark ? value < 0.15 : value > 0.85)
                    }
                }
            }
            composer.toggleTemporary()
            host.rootView = surface(.dark)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(editor.effectiveAppearance.bestMatch(from: appearances), .darkAqua)
            XCTAssertEqual(editor.string, "Saved draft")
            XCTAssertEqual(editor.selectedRange(), savedSelection)
        }
    }

    func testChatBarMovesFromModelRowWithoutTriggeringItsButtons() async throws {
        let (composer, _, _) = try fixture()
        composer.activate()
        try await wait { composer.info.availability == .ready }
        composer.presented = true
        composer.text = "Keep this draft"
        let selection = NSRange(location: 5, length: 4)
        composer.selection = selection
        let session = ChatBarSession.native(composer)
        var expansions = 0
        let host = NSHostingView(rootView: ChatBarView(
            session: session, onExpandToMain: { expansions += 1 }, onComposerLayout: { _ in }
        ))
        let panel = ChatBarPanel(contentView: host, session: session, onRequestDismiss: {})
        defer { panel.close() }
        panel.prepareForPresentation()
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.layoutIfNeeded()
        let editor = try XCTUnwrap(findEditor(in: host))
        let field = editor.convert(editor.bounds, to: nil)
        let rowOffset = (ChatBarLens.button + ChatBarLens.selectorHeight) / 2 + ChatBarLens.rowSpacing
        let row = NSPoint(x: panel.frame.width / 2, y: field.midY + rowOffset)
        let side = NSPoint(x: 32, y: row.y)
        XCTAssertTrue(editor.presented)
        let center = NSPoint(x: field.midX, y: field.midY)
        let container = try XCTUnwrap(host.superview)
        XCTAssertTrue(host.hitTest(container.convert(center, from: nil)) === editor)

        func send(_ type: NSEvent.EventType, at point: NSPoint, clicks: Int = 1) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1
            ))
            NSApp.sendEvent(event)
        }

        for start in [row, side] {
            let origin = panel.frame.origin
            try send(.leftMouseDown, at: start)
            for distance in [18.0, 40.0] {
                // Keep the pointer in screen coordinates as the panel moves.
                let screen = NSPoint(x: origin.x + start.x + distance, y: origin.y + start.y - distance)
                try send(.leftMouseDragged, at: panel.convertPoint(fromScreen: screen))
                XCTAssertEqual(panel.frame.origin, NSPoint(x: origin.x + distance, y: origin.y - distance))
            }
            try send(.leftMouseUp, at: start)
            XCTAssertFalse(composer.pickerOpen)
            XCTAssertFalse(composer.isTemporary)
            XCTAssertEqual(composer.text, "Keep this draft")
            XCTAssertEqual(editor.selectedRange(), selection)
        }

        for count in 1...2 {
            try send(.leftMouseDown, at: side, clicks: count)
            try send(.leftMouseUp, at: side, clicks: count)
        }
        XCTAssertEqual(expansions, 1)
        try send(.leftMouseDown, at: row)
        try send(.leftMouseDragged, at: NSPoint(x: row.x + 1, y: row.y))
        try send(.leftMouseUp, at: row)
        XCTAssertTrue(composer.pickerOpen)
        composer.setPickerOpen(false)
    }

    func testFloatingChatBarReceivesFileDropsThroughGlass() async throws {
        let (composer, _, directory) = try fixture()
        composer.presented = true
        let session = ChatBarSession.native(composer)
        let host = NSHostingView(rootView: ChatBarView(
            session: session, onExpandToMain: {}, onComposerLayout: { _ in }
        ))
        let panel = ChatBarPanel(contentView: host, session: session, onRequestDismiss: {})
        defer { panel.close() }
        panel.prepareForPresentation()
        panel.center()
        panel.orderFrontRegardless()
        panel.layoutIfNeeded()

        let editor = try XCTUnwrap(findEditor(in: host))
        let field = editor.convert(editor.bounds, to: nil)
        let point = panel.convertPoint(toScreen: NSPoint(x: field.midX, y: field.midY))
        // NSView.hitTest alone can succeed when a transparent pixel lets
        // the window underneath receive the entire drag session.
        try await wait {
            NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber
        }

        let file = directory.appendingPathComponent("note.txt")
        try Data("sample".utf8).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([file as NSURL]))
        let drag = FileDrag(board)
        XCTAssertEqual(editor.draggingEntered(drag), .copy)
        XCTAssertTrue(editor.prepareForDragOperation(drag))
        XCTAssertTrue(editor.performDragOperation(drag))
        XCTAssertEqual(composer.files, [file])
        XCTAssertTrue(composer.text.isEmpty)
    }

    func testDropsOverPaddingAcceptFilesAndPlainTextButIgnoreStaleResults() throws {
        let (composer, _, directory) = try fixture()
        let file = directory.appendingPathComponent("note.txt")
        try Data("sample".utf8).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([file as NSURL, "Draft" as NSString]))
        let drag = FileDrag(board)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = NSHostingView(rootView: NativeChatSurface(composer: composer))
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        var candidate = root.hitTest(NSPoint(x: root.frame.midX, y: 70))
        while let view = candidate, !view.registeredDraggedTypes.contains(.fileURL) {
            candidate = view.superview
        }
        let receiver = try XCTUnwrap(candidate)
        XCTAssertFalse(receiver is NSTextView)
        XCTAssertEqual(receiver.draggingEntered(drag), .copy)
        XCTAssertTrue(receiver.prepareForDragOperation(drag))
        XCTAssertTrue(receiver.performDragOperation(drag))
        XCTAssertEqual(composer.files, [file])
        XCTAssertEqual(composer.text, "Draft")
        XCTAssertEqual(receiver.draggingEntered(drag), .copy)
        composer.toggleTemporary()
        XCTAssertFalse(receiver.performDragOperation(drag))
        XCTAssertFalse(composer.hasDraft)
        composer.toggleTemporary()
    }

    func testPastePDFPrefersOriginalBytesOverPreviewAndCleansUp() throws {
        let (composer, _, directory) = try fixture()
        let source = directory.appendingPathComponent("Sample.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(source as CFURL, mediaBox: &box, nil))
        for _ in 1...17 {
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 10, y: 10, width: 30, height: 30))
            context.endPDFPage()
        }
        context.closePDF()
        let bytes = try Data(contentsOf: source)
        let item = NSPasteboardItem()
        item.setData(bytes, forType: .pdf)
        item.setData(try samplePNG(), forType: .png)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([item]))
        let editor = SplitDraftEditor.Editor(frame: NSRect(x: 0, y: 0, width: 400, height: 32))
        editor.composer = composer
        editor.presented = true
        editor.isEditable = true
        editor.apply(text: composer.text, selection: composer.selection, revision: composer.draftRevision)
        XCTAssertTrue(editor.readSelection(from: board, type: .pdf))
        let staged = try XCTUnwrap(composer.files.first)
        XCTAssertEqual(staged.pathExtension, "pdf")
        XCTAssertEqual(try Data(contentsOf: staged), bytes)
        composer.removeFile(staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        composer.toggleTemporary()
        XCTAssertTrue(SplitDropPart.insert(from: board, to: composer))
        let temporary = try XCTUnwrap(composer.files.first)
        composer.toggleTemporary()
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testLargeImageDropKeepsOriginalFileAndCanAlsoBePasted() throws {
        let (composer, _, directory) = try fixture()
        let file = directory.appendingPathComponent("Large image.png")
        var data = try samplePNG()
        // Pad after the PNG end marker so this exercises byte limits without
        // encoding a multi-megapixel fixture on every test run.
        data.append(Data(count: 21 * 1024 * 1024))
        try data.write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([file as NSURL]))
        XCTAssertTrue(SplitDropPart.insert(from: board, to: composer))
        XCTAssertEqual(composer.files, [file])
        XCTAssertNil(composer.error)

        composer.pasteImage(data)
        XCTAssertEqual(composer.files.count, 2)
        XCTAssertNil(composer.error)
        let pasted = try XCTUnwrap(composer.files.last)
        XCTAssertNotEqual(pasted, file)
        composer.removeFile(pasted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testMixedDropKeepsFileAndImageOrderAndPreservesRejections() throws {
        let (composer, _, directory) = try fixture()
        let file = directory.appendingPathComponent("Local note.txt")
        try Data("note".utf8).write(to: file)
        let png = try samplePNG()
        let local = NSPasteboardItem()
        local.setString(file.absoluteString, forType: .fileURL)
        local.setData(png, forType: .png)
        let image = NSPasteboardItem()
        image.setString("https://example.com/image.png", forType: .URL)
        image.setData(png, forType: .png)
        let bad = NSPasteboardItem()
        bad.setData(Data("Invalid".utf8), forType: .pdf)
        bad.setString("preview", forType: .string)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([local, bad, image]))
        XCTAssertTrue(SplitDropPart.insert(from: board, to: composer))
        XCTAssertEqual(composer.files.count, 2)
        XCTAssertEqual(composer.files.first, file)
        XCTAssertEqual(composer.files.last?.pathExtension, "png")
        XCTAssertTrue(composer.text.isEmpty)
        XCTAssertNotNil(composer.error)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([directory as NSURL]))
        XCTAssertFalse(SplitDropPart.insert(from: board, to: composer))
        XCTAssertEqual(composer.files.count, 2)
    }

    func testDroppedTextAccountsForSelectionQuoteAndSeparators() throws {
        let (composer, _, _) = try fixture()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        composer.replaceQuote("Q")
        composer.text = String(repeating: "x", count: AgentInput.maxText - 5)
        composer.selection = NSRange(location: composer.text.utf16.count, length: 0)
        XCTAssertTrue(board.writeObjects(["A" as NSString, "B" as NSString]))
        XCTAssertTrue(SplitDropPart.insert(from: board, to: composer))
        // The extra newline before B would exceed the limit.
        XCTAssertTrue(composer.text.hasSuffix("A"))
        XCTAssertNotNil(composer.error)
        XCTAssertEqual(composer.message.count, AgentInput.maxText - 1)
        board.clearContents()
        XCTAssertTrue(board.writeObjects(["CD" as NSString]))
        XCTAssertFalse(SplitDropPart.insert(from: board, to: composer))
        composer.selection = NSRange(location: 0, length: 1)
        XCTAssertTrue(SplitDropPart.insert(from: board, to: composer))
        XCTAssertTrue(composer.text.hasPrefix("CD"))
        XCTAssertEqual(composer.message.count, AgentInput.maxText)
    }

    private func samplePNG() throws -> Data {
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(image.representation(using: .png, properties: [:]))
    }

    func testPastedImageIsRemovedWhenDiscardedAndTemporaryFilesExpire() throws {
        let (composer, _, _) = try fixture()
        let data = try samplePNG()
        composer.pasteImage(data)
        let normal = try XCTUnwrap(composer.files.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: normal.path))
        composer.removeFile(normal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: normal.path))
        composer.toggleTemporary()
        composer.pasteImage(data)
        let temporary = try XCTUnwrap(composer.files.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
        composer.toggleTemporary()
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testLateArtifactCannotRecreateTemporaryChatAfterCleanup() throws {
        let (composer, _, _) = try fixture()
        composer.toggleTemporary()
        let workspace = composer.fileWorkspace
        let id = composer.chat.id
        _ = try workspace.save(Data("sample".utf8), named: "sample.txt", in: id)
        composer.toggleTemporary()
        XCTAssertThrowsError(try workspace.save(Data("late".utf8), named: "late.txt", in: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.root.path))
    }

    func testPastingRejectsRedirectedStagingDirectory() throws {
        let (composer, _, directory) = try fixture()
        let (_, _, elsewhere) = try fixture()
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("Pastes"),
                                                   withDestinationURL: elsewhere)
        composer.pasteImage(try samplePNG())
        XCTAssertTrue(composer.files.isEmpty)
        XCTAssertNotNil(composer.error)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    func testArtifactsAreExplicitUniqueAndStayInsideWorkspace() throws {
        let (_, _, root) = try fixture()
        let workspace = NativeWorkspace(root: root)
        let id = UUID()
        let content = """
        Here is the result.
        ```artifact ../report.csv
        code,value
        Δ,2
        ```
        ```artifact ../report.csv
        other
        ```
        ```swift
        print(42)
        ```
        ```artifact run.command
        wrong extension
        ```
        ```artifact unfinished.txt
        """
        let answer = try NativeArtifacts.render(ChatMessage(role: .assistant, text: content), workspace: workspace, chatID: id)
        XCTAssertEqual(answer.attachments.count, 2)
        XCTAssertEqual(Set(answer.attachments).count, 2)
        XCTAssertTrue(answer.attachments.allSatisfy(workspace.contains))
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(answer.attachments.first), encoding: .utf8), "code,value\nΔ,2")
        XCTAssertTrue(answer.text.contains("print(42)"))
        XCTAssertTrue(answer.text.contains("wrong extension"))
        XCTAssertTrue(answer.text.contains("unfinished.txt"))
        XCTAssertFalse(answer.text.contains("report.csv"))
    }

    func testArtifactsCannotFollowDirectorySymlinks() throws {
        let (_, _, root) = try fixture()
        let workspace = NativeWorkspace(root: root.appendingPathComponent("Work"))
        try workspace.prepare()
        let other = root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: workspace.root.appendingPathComponent("Artifacts"),
                                                  withDestinationURL: other)
        XCTAssertThrowsError(try workspace.save(Data("sample".utf8), named: "test.txt", in: UUID()))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.path), [])
    }

    func testSavedHistoryFiltersRemoteAttachmentsAndLoadsMostRecentFirst() async throws {
        let (_, _, root) = try fixture()
        let history = NativeHistory(directory: root)
        let first = NativeChat(provider: .claude, updated: Date(timeIntervalSince1970: 12),
                               messages: [ChatMessage(role: .user, text: "earlier")])
        let second = NativeChat(provider: .gemini, updated: Date(timeIntervalSince1970: 13), session: "prior",
            messages: [ChatMessage(role: .user, text: "recent", attachments: [URL(string: "https://example.com/image.jpg")!])])
        try await history.save(second)
        try await history.save(first)
        try await history.save(NativeChat(provider: .chatgpt))
        try Data("invalid".utf8).write(to: root.appendingPathComponent(UUID().uuidString + ".json"))
        let chats = await history.load()
        XCTAssertEqual(chats.map(\.id), [second.id, first.id])
        XCTAssertTrue(try XCTUnwrap(chats.first?.messages.first).attachments.isEmpty)
        XCTAssertEqual(chats.first?.session, "prior")
        try await history.forget(second.id)
        let remaining = await history.load()
        XCTAssertEqual(remaining, [first])
    }
}

@MainActor
private final class FileDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ board: NSPasteboard) { draggingPasteboard = board }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 42 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 2
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
        classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
