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
                        AgentModel(id: "second", name: "Second", efforts: ["low", "high"], defaultEffort: "low")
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
        composer.text = "test"
        composer.send()
        try await wait { !composer.generating }
        let history = NativeHistory(directory: directory.appendingPathComponent("Saved"))
        let persisted = await history.load()
        XCTAssertEqual(composer.chat.messages.last?.text, "Hello there")
        XCTAssertEqual(composer.chat.session, "mock-session")
        XCTAssertEqual(persisted, [composer.chat])
        composer.toggleTemporary()
        composer.text = "temporary test"
        composer.send()
        try await wait { !composer.generating }
        XCTAssertEqual(composer.chat.messages.last?.text, "Hello there")
        XCTAssertNil(composer.chat.session)
        XCTAssertEqual(composer.conversations, persisted)
        let stored = await history.load()
        XCTAssertEqual(stored, persisted)
        composer.toggleTemporary()
        XCTAssertEqual(composer.chat, persisted.first)
    }

    func testStopCancelsWaitingProcessWithoutRecordingEmptyReply() async throws {
        let executable = try localProcess("read -r line\nexec /bin/sleep 15\n")
        let (composer, _, _) = try fixture(executable: executable)
        composer.activate(selecting: .claude)
        try await wait { composer.info.availability == .ready }
        composer.text = "cancel me"
        composer.send()
        try await Task.sleep(for: .milliseconds(130))
        XCTAssertTrue(composer.generating)
        composer.switchProvider(.gemini)
        XCTAssertEqual(composer.provider, .claude)
        composer.stop()
        try await wait { !composer.generating }
        XCTAssertEqual(composer.text, "cancel me")
        XCTAssertTrue(composer.conversations.isEmpty)
        XCTAssertTrue(composer.chat.messages.isEmpty)
        XCTAssertEqual(composer.error, "Response stopped.")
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

    func testPastedImageIsRemovedWhenDiscardedAndTemporaryFilesExpire() throws {
        let (composer, _, _) = try fixture()
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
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
