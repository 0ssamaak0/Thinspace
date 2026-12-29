import Foundation
import XCTest
@testable import Thinspace

final class AgentAttachmentTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func request(_ files: [URL]) -> AgentRequest {
        AgentRequest(provider: .chatgpt, model: nil, effort: nil, session: nil, temporary: false,
                     text: "Read a section", files: files)
    }

    func testTextContinuationPreservesSplitUnicodeScalars() throws {
        let url = directory.appendingPathComponent("Note.txt")
        for (encoding, count, offset) in [(String.Encoding.utf8, 32767, 32767), (.utf16, 16382, 32766)] {
            let prefix = String(repeating: "a", count: count)
            let tail = "🥝読書"
            try (prefix + tail).write(to: url, atomically: true, encoding: encoding)
            let file = try AgentDocument(url: url)
            let first = try XCTUnwrap(try file.read([:]).first?["text"] as? String)
            XCTAssertTrue(first.hasPrefix(prefix))
            XCTAssertTrue(first.hasSuffix("Continue at offset \(offset).]"))
            XCTAssertFalse(first.contains("\u{fffd}"))
            let next = try file.read(["offset": offset])
            XCTAssertEqual(next.first?["text"] as? String, tail)
            XCTAssertThrowsError(try file.read(["offset": file.size + 1]))
            XCTAssertThrowsError(try file.read(["offset": -1]))
            if encoding == .utf16 { XCTAssertThrowsError(try file.read(["offset": offset + 1])) }
        }
    }

    func testDocumentOverImageLimitIsReadInSectionsEvenWithTextOnlyModel() throws {
        let url = directory.appendingPathComponent("Long document.txt")
        try Data(repeating: 65, count: AgentInput.maxImageBytes + 1).write(to: url)
        var settings = request([url])
        settings.model = AgentModel(id: "text", name: "Text", supportsImages: false)
        let input = try AgentInput(settings)
        XCTAssertTrue(input.text.contains(url.path))
        XCTAssertLessThan(input.text.count, 1000)
        let file = try XCTUnwrap(input.reader?.files.first)
        let last = try file.read(["offset": file.size - 4])
        XCTAssertEqual(last.first?["text"] as? String, "AAAA")
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try file.read([:]))
    }

    func testInvalidPDFAndInvalidLocalImageAreReported() throws {
        let pdf = directory.appendingPathComponent("Damaged.pdf")
        let image = directory.appendingPathComponent("Damaged.png")
        try Data().write(to: pdf)
        try Data("bad image".utf8).write(to: image)
        XCTAssertThrowsError(try AgentDocument(url: pdf).read([:]))
        XCTAssertThrowsError(try AgentInput(request([image])))
    }

    func testTemporaryChatOnlyRenewsFilesInCurrentContext() throws {
        let old = directory.appendingPathComponent("Old.txt")
        let recent = directory.appendingPathComponent("Recent.txt")
        try Data("older".utf8).write(to: old)
        try Data("recent".utf8).write(to: recent)
        var settings = request([])
        settings.temporary = true
        settings.history = [ChatMessage(role: .user, text: "old attachment", attachments: [old],
                                        documents: [try AgentDocument(url: old)])]
        settings.history += (1...20).map { ChatMessage(role: .assistant, text: String($0)) }
        settings.history.append(ChatMessage(role: .user, text: "new attachment", attachments: [recent],
                                            documents: [try AgentDocument(url: recent)]))
        let input = try AgentInput(settings)
        XCTAssertFalse(input.text.contains("old attachment"))
        XCTAssertFalse(input.text.contains(old.path))
        XCTAssertTrue(input.text.contains(recent.path))
        XCTAssertEqual(input.reader?.files.map(\.path), [recent.path])
    }

    func testReaderRequiresPrivateManifestAndRevokesWhileStillRetained() throws {
        let url = directory.appendingPathComponent("Note.txt")
        try Data("approved".utf8).write(to: url)
        let reader = try XCTUnwrap(AgentInput(request([url])).reader)
        let path = reader.manifest
        XCTAssertEqual(AgentAttachmentTool.loadManifest(path), reader.files)
        let outsider = directory.appendingPathComponent("access.json")
        try FileManager.default.copyItem(at: path, to: outsider)
        XCTAssertNil(AgentAttachmentTool.loadManifest(outsider))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        XCTAssertNil(AgentAttachmentTool.loadManifest(path))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outsider)
        XCTAssertNil(AgentAttachmentTool.loadManifest(path))
        reader.revoke()
        reader.revoke()
        XCTAssertNil(AgentAttachmentTool.loadManifest(path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsider.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
