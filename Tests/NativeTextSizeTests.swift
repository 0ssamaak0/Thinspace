import AppKit
import XCTest
@testable import Thinspace

@MainActor
final class NativeTextSizeTests: XCTestCase {
    private func fixture() throws -> (AppCoordinator, UserDefaults) {
        let suite = "Thinspace.Tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        defaults.set(ChatMode.native.rawValue, forKey: ChatMode.key)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let catalog = AgentCatalog(workspace: NativeWorkspace(root: directory)) { _, _, _, _ in
            AgentInfo(availability: .missing)
        }
        let composer = NativeComposer(catalog: catalog, store: NativeHistory(directory: directory), defaults: defaults)
        return (AppCoordinator(defaults: defaults, native: composer), defaults)
    }

    func testNativeMenuZoomIsSavedIndependentlyAndClamped() throws {
        let (coordinator, defaults) = try fixture()
        defaults.set(1.5, forKey: UserDefaultsKeys.pageZoom.rawValue)
        let key = NativeTextSize.key
        XCTAssertNil(defaults.object(forKey: key))
        coordinator.zoomIn()
        XCTAssertEqual(defaults.integer(forKey: key), 18)
        for _ in 0..<20 { coordinator.zoomIn() }
        XCTAssertEqual(defaults.integer(forKey: key), 22)
        for _ in 0..<20 { coordinator.zoomOut() }
        XCTAssertEqual(defaults.integer(forKey: key), 13)
        coordinator.resetZoom()
        XCTAssertEqual(defaults.integer(forKey: key), 17)
        XCTAssertEqual(defaults.double(forKey: UserDefaultsKeys.pageZoom.rawValue), 1.5)
        XCTAssertNil(coordinator.webSession)
        XCTAssertEqual(NativeTextSize.clamped(.min), 13)
        XCTAssertEqual(NativeTextSize.clamped(.max), 22)
    }

    private func key(_ character: String, _ flags: NSEvent.ModifierFlags = .command,
                     window: NSWindow? = nil) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window?.windowNumber ?? 0, context: nil,
                                      characters: character, charactersIgnoringModifiers: character,
                                      isARepeat: false, keyCode: 0))
    }

    func testShortcutAliasesAndUnrelatedKeys() throws {
        XCTAssertEqual(try NativeTextSize.shortcut(key("=")), .larger)
        XCTAssertEqual(try NativeTextSize.shortcut(key("+", [.command, .shift])), .larger)
        XCTAssertEqual(try NativeTextSize.shortcut(key("+", [.command, .numericPad])), .larger)
        XCTAssertEqual(try NativeTextSize.shortcut(key("-")), .smaller)
        XCTAssertEqual(try NativeTextSize.shortcut(key("0")), .reset)
        XCTAssertNil(try NativeTextSize.shortcut(key("+", [])))
        XCTAssertNil(try NativeTextSize.shortcut(key("=", [.command, .control])))
        XCTAssertNil(try NativeTextSize.shortcut(key("-", [.command, .option])))
        XCTAssertNil(try NativeTextSize.shortcut(key("1")))
    }

    func testEditorFocusRoutesZoomOnlyInChatWindow() throws {
        let (coordinator, defaults) = try fixture()
        let frame = NSRect(x: 0, y: 0, width: 720, height: 480)
        let main = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let other = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        other.isReleasedWhenClosed = false
        defer { main.close(); other.close() }
        coordinator.attachMainToolbar(to: main)
        let editor = SplitDraftEditor.Editor(frame: frame)
        main.contentView = editor
        editor.string = "Keep this draft"
        XCTAssertTrue(main.makeFirstResponder(editor))
        XCTAssertFalse(try coordinator.handleNativeZoom(key("=", window: other)))
        XCTAssertTrue(try coordinator.handleNativeZoom(key("=", window: main)))
        XCTAssertEqual(defaults.integer(forKey: NativeTextSize.key), 18)
        XCTAssertEqual(editor.string, "Keep this draft")
        XCTAssertTrue(main.firstResponder === editor)
    }
}
