import AppKit
import WebKit
import XCTest
@testable import Thinspace

final class DownloadTests: XCTestCase {
    func testDestinationPreservesExistingFilesAndKeepsTheExtension() throws {
        try withDownloadDirectory { directory in
            let existing = directory.appendingPathComponent("report.pdf")
            let content = Data("Original report".utf8)
            try content.write(to: existing)
            try Data().write(to: directory.appendingPathComponent("report (1).pdf"))

            let destination = DownloadCenter.availableDestination(for: "report.pdf", in: directory)

            XCTAssertEqual(destination.lastPathComponent, "report (2).pdf")
            XCTAssertEqual(try Data(contentsOf: existing), content)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testDestinationAvoidsReservedNamesBeforeTheyExistOnDisk() throws {
        try withDownloadDirectory { directory in
            let reserved = [
                DownloadCenter.reservationKey("RÉSUMÉ.pdf"),
                DownloadCenter.reservationKey("résumé (1).pdf"),
                DownloadCenter.reservationKey("Notes")
            ]
            let accented = DownloadCenter.availableDestination(
                for: "re\u{301}sume\u{301}.pdf",
                in: directory,
                reservedFilenameKeys: Set(reserved)
            )
            let extensionless = DownloadCenter.availableDestination(
                for: "notes",
                in: directory,
                reservedFilenameKeys: Set(reserved)
            )

            XCTAssertEqual(accented.lastPathComponent, "résumé (2).pdf")
            XCTAssertEqual(extensionless.lastPathComponent, "notes (1)")
        }
    }

    func testDestinationStaysInsideTheDownloadsDirectory() throws {
        try withDownloadDirectory { directory in
            let destination = DownloadCenter.availableDestination(
                for: "../nested\\invoice.pdf",
                in: directory
            )
            XCTAssertEqual(destination, directory.appendingPathComponent("invoice.pdf"))

            for name in ["", ".", "..", "/"] {
                let fallback = DownloadCenter.availableDestination(for: name, in: directory)
                XCTAssertEqual(fallback, directory.appendingPathComponent("Download"))
            }
        }
    }

    @MainActor
    func testHistoryKeepsRecentTerminalEntriesAndAllActiveTransfers() {
        let terminal = (0..<23).map {
            DownloadCenter.Entry(id: UUID(), filename: "file-\($0)", status: .failed("Offline"))
        }
        let downloading = DownloadCenter.Entry(id: UUID(), filename: "active", status: .downloading(0.5))
        let cancelling = DownloadCenter.Entry(id: UUID(), filename: "cancelling", status: .cancelling)
        var entries = [downloading] + terminal + [cancelling]

        DownloadCenter.trimHistory(&entries)

        XCTAssertEqual(entries.map(\.id), [downloading.id] + terminal.prefix(20).map(\.id) + [cancelling.id])
    }

    @MainActor
    func testCancellingASheetCompletesOnceEvenIfAppKitFinishesLater() {
        let webView = WKWebView()
        let window = makeWindow()
        let sheet = makeWindow()
        var responses: [NSApplication.ModalResponse] = []
        let dialog = BrowserWebView.Delegate.Dialog(webView: webView, window: window, sheet: sheet) {
            responses.append($0)
        }

        dialog.cancel()
        dialog.finish(.OK)
        dialog.cancel()

        XCTAssertEqual(responses, [.cancel])
    }

    @MainActor
    func testCompletedSheetIgnoresLaterTeardown() {
        let webView = WKWebView()
        let window = makeWindow()
        let sheet = makeWindow()
        var responses: [NSApplication.ModalResponse] = []
        let dialog = BrowserWebView.Delegate.Dialog(webView: webView, window: window, sheet: sheet) {
            responses.append($0)
        }

        dialog.finish(.OK)
        dialog.cancel()

        XCTAssertEqual(responses, [.OK])
    }

    private func withDownloadDirectory(_ check: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        try check(directory)
    }

    @MainActor
    private func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
    }
}
