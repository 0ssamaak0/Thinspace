import SwiftUI
import Textual
import XCTest
@testable import Thinspace

final class NativeRenderingTests: XCTestCase {
    func testCodeReplacementPreservesExactUnicodeBytes() throws {
        // Both snippets compare equal as Unicode text and have the same byte
        // count, but copying code must return the actual replacement.
        let cache = NativeReplyCache()
        var reply = ChatMessage(role: .assistant, text: "~~~txt\née\u{301}\n~~~")
        let original = try XCTUnwrap(cache.blocks(for: reply, streaming: true).first)
        reply.text = "~~~txt\ne\u{301}é\n~~~"
        let updated = try XCTUnwrap(cache.blocks(for: reply, streaming: true).first)
        XCTAssertEqual(original.source, updated.source)
        XCTAssertFalse(original.source.utf8.elementsEqual(updated.source.utf8))
        XCTAssertNotEqual(original, updated)
        XCTAssertEqual(cache.blocks(for: reply, streaming: false), NativeReplyBlock.split(reply.text))
    }

    func testReplyRowsStayUniqueAcrossTurnsAndStreamUpdates() throws {
        let cache = NativeReplyCache()
        let first = ChatMessage(role: .assistant, text: "One")
        var followUp = ChatMessage(role: .assistant, text: "")
        let previous = [ChatMessage(role: .user, text: "A"), first,
                        ChatMessage(role: .user, text: "B")]
        let pending = cache.items(for: previous + [followUp], responding: true)
        XCTAssertEqual(pending.map(\.message.id), previous.map(\.id))
        followUp.text = "Two"
        let partial = cache.items(for: previous + [followUp], responding: true)
        XCTAssertEqual(partial.map(\.id).dropLast(), pending.map(\.id)[...])
        let firstBlock = try XCTUnwrap(partial.last)
        XCTAssertTrue(firstBlock.streaming)
        XCTAssertEqual(firstBlock.block?.id, partial[1].block?.id)
        XCTAssertNotEqual(firstBlock.id, partial[1].id)
        followUp.text += "\n\n```swift\nlet x = 1\n```"
        let complete = cache.items(for: previous + [followUp], responding: false)
        XCTAssertEqual(complete.count, 5)
        XCTAssertEqual(Set(complete.map(\.id)).count, complete.count)
        XCTAssertEqual(complete[3].id, firstBlock.id)
        XCTAssertTrue(complete[3].first && !complete[3].last)
        XCTAssertTrue(!complete[4].first && complete[4].last)
        XCTAssertFalse(complete.contains(where: \.streaming))
        followUp.text = ""
        followUp.attachments = [URL(fileURLWithPath: "/tmp/example.html")]
        let file = try XCTUnwrap(cache.items(for: previous + [followUp], responding: false).last)
        XCTAssertEqual(file.id.message, followUp.id)
        XCTAssertNil(file.block)
        XCTAssertTrue(file.first && file.last)
    }

    func testDemoSizeLimitAppliesToPreviewOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = NativeWorkspace(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = UUID()
        let overLimit = String(repeating: "a", count: NativeHTMLPreview.maximumBytes + 1)
        let file = try workspace.save(Data(overLimit.utf8), named: "large.html", in: chat)
        let demos = [NativeDemo(file: file, workspace: workspace, chatID: chat),
                     NativeDemo(html: overLimit, message: UUID(), offset: 0)]
        for (index, demo) in demos.enumerated() {
            XCTAssertThrowsError(try demo.source())
            let copy = root.appendingPathComponent("copy\(index).html")
            try demo.export(to: copy)
            XCTAssertTrue(FileManager.default.contentsEqual(atPath: file.path, andPath: copy.path))
        }
    }


    func testEveryStreamPrefixMatchesACompleteRescan() {
        let cases = [
            "# Sample\n\nA paragraph with [link][1].\n\n~~~swift\nlet x = 1\n\n~~~   \n\n[1]: https://example.com",
            "Start\r\n\r\n````artifact slider.html\r\n\r\n[abc]: ignored\r\n```\r\n````\r\nEnd",
            "```js\nx\n```x\n```\n\n> New quote\n\n1. item\n2. another\n\nAfter",
            "🙂\n\n## Heading\n\n$$\nx^2\n\n+y^2\n$$\n\n```swift\nlet π = 3.14\n```",
            "## First\n\n2. numbered\n\n   ```swift\n   var b\n   ```\n\n## Second\n\nStuff."
        ]
        for reply in cases {
            let cache = NativeReplyCache()
            var message = ChatMessage(role: .assistant, text: "")
            for scalar in reply.unicodeScalars {
                message.text.unicodeScalars.append(scalar)
                XCTAssertEqual(cache.blocks(for: message, streaming: true), NativeReplyBlock.split(message.text))
            }
        }
    }


    @MainActor
    func testMathFencesUseTheSameReadableFallbackAsDisplayMath() throws {
        let parser = NativeMarkdownParser()
        let input = "```math\n\\frac{1}{2}\n```"
        let block = try XCTUnwrap(NativeReplyBlock.split(input).first)
        let rendered = try parser.attributedString(for: block.displaySource)
        XCTAssertEqual(rendered.textual.attachment?.description, #"$$\frac{1}{2}$$"#)
        let unknown = "~~~math\n\\unknowncommand{1}\n~~~"
        let raw = try XCTUnwrap(NativeReplyBlock.split(unknown).first)
        let fallback = try parser.attributedString(for: raw.displaySource)
        XCTAssertEqual(String(fallback.characters), #"$$\unknowncommand{1}$$"#)
        let code = try XCTUnwrap(NativeReplyBlock.split("```tex\nx^2\n```").first)
        XCTAssertEqual(code.displaySource, code.source)
    }

    func testDemoReaderAcceptsOnlyAnArtifactFromThisChat() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = NativeWorkspace(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let chat = UUID()
        let html = "<!doctype html><button>Start</button>"
        let file = try workspace.save(Data(html.utf8), named: "demo.html", in: chat)
        let item = NativeDemo(file: file, workspace: workspace, chatID: chat)
        XCTAssertEqual(try item.source(), html)
        XCTAssertThrowsError(try NativeDemo(file: file, workspace: workspace, chatID: UUID()).source())
        let other = root.appendingPathComponent("outside.html")
        try Data(html.utf8).write(to: other)
        XCTAssertThrowsError(try NativeDemo(file: other, workspace: workspace, chatID: chat).source())
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        XCTAssertThrowsError(try item.source())
        let folder = file.deletingLastPathComponent()
        try FileManager.default.removeItem(at: folder)
        let fake = root.appendingPathComponent("Fake")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: false)
        try Data(html.utf8).write(to: fake.appendingPathComponent("demo.html"))
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: fake)
        XCTAssertThrowsError(try item.source())
    }

    @MainActor
    func testSourceIsInertAndReturningFromSourceReusesThePreview() async throws {
        let session = NativeDemoSession()
        defer { session.close() }
        let single = NativeDemo(html: "<input type=range>", message: UUID(), offset: 0)
        session.open(single, tab: .source)
        let deadline = ContinuousClock.now + .seconds(8)
        while session.source == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.source, "<input type=range>")
        XCTAssertNil(session.preview.webView)
        session.open(single, tab: .preview)
        while session.preview.state == .loading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let original = try XCTUnwrap(session.preview.webView)
        session.open(single, tab: .source)
        session.open(single, tab: .preview)
        XCTAssertTrue(session.preview.webView === original)
        session.open(NativeDemo(html: "Another demo", message: UUID(), offset: 0), tab: .preview)
        XCTAssertNil(session.preview.webView)
        session.close()
        await Task.yield()
        XCTAssertNil(session.preview.webView)
        XCTAssertNil(session.source)
        XCTAssertNil(session.activeID)
    }

    @MainActor
    func testPartialDisplayMathAndTableDoNotLeakControlSyntax() throws {
        let partial = NativeReplyBlock.split("Equation\n\n$$\\frac").last
        XCTAssertEqual(partial?.source, #"$$\frac"#)
        let parser = NativeMarkdownParser()
        let placeholder = try parser.attributedString(for: XCTUnwrap(partial?.streamingSource))
        XCTAssertNotNil(placeholder.textual.attachment)
        let table = try XCTUnwrap(NativeReplyBlock.split("| Index | Value |\n| :--").first)
        let header = try parser.attributedString(for: table.streamingSource)
        XCTAssertFalse(String(header.characters).contains("|"))
        XCTAssertTrue(String(header.characters).contains("Index"))
        let complete = try XCTUnwrap(NativeReplyBlock.split("| A | B |\n|---|---|\n| 1 | 2 |").first)
        XCTAssertEqual(complete.streamingSource, complete.source)
    }

    @MainActor
    func testMarkdownMaintainsListTableQuoteAndReferenceLinks() throws {
        let markdown = """
        **Bold**

        > Quote

        1. First

        2. Second

        | Value | Name |
        |:-----:|------|
        | $1$ | [One][one] |

        [one]: https://example.com/1
        """
        let sections = NativeReplyBlock.split(markdown)
        XCTAssertEqual(sections.count, 1)
        let rendered = try NativeMarkdownParser().attributedString(for: sections[0].source)
        var quote = false, table = false
        var itemNumbers = Set<Int>()
        for intent in rendered.runs.flatMap({ $0.presentationIntent?.components ?? [] }) {
            switch intent.kind {
            case .listItem(let ordinal): itemNumbers.insert(ordinal)
            case .blockQuote: quote = true
            case .table: table = true
            default: break
            }
        }
        XCTAssertTrue(table && quote)
        XCTAssertEqual(itemNumbers, [1, 2])
        XCTAssertTrue(rendered.runs.contains { $0.link?.absoluteString == "https://example.com/1" })
    }

    func testOnlyCompleteHTMLPagesGetAnInMemoryDemo() throws {
        let page = "<!DOCTYPE html>\r\n<input type=range>"
        let complete = try XCTUnwrap(NativeReplyBlock.split("```html\r\n\(page)\r\n```").first)
        XCTAssertEqual(complete.htmlDocument, page)
        XCTAssertNil(NativeReplyBlock.split("```html\n\(page)").first?.htmlDocument)
        XCTAssertNil(NativeReplyBlock.split("```html\n<p>Hello</p>\n```").first?.htmlDocument)
        XCTAssertNil(NativeReplyBlock.split("```text\n\(page)\n```").first?.htmlDocument)
    }

    @MainActor
    func testScreenshotEquationsAreNativeAttachments() throws {
        let reply = #"Move $n$ from $0$ to $60$. The ratio **$F(n)/F(n-1)$** approaches $\varphi \approx 1.61803399$."#
        let text = try NativeMarkdownParser().attributedString(for: reply)
        let math = text.runs.compactMap { $0.textual.attachment?.description }
        XCTAssertEqual(math, ["$n$", "$0$", "$60$", "$F(n)/F(n-1)$", #"$\varphi \approx 1.61803399$"#])
        XCTAssertTrue(text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    @MainActor
    func testMathPreservesBackslashesIndicesAndMatrixRows() throws {
        let reply = #"""
        With \(F_n/F_{n-1}\), compute $a_i * b_j$.
        \[
        \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}
        \]

        $$\frac{1+\sqrt{5}}{2}$$
        """#
        let text = try NativeMarkdownParser().attributedString(for: reply)
        let math = text.runs.compactMap { $0.textual.attachment?.description }
        XCTAssertEqual(math, ["$F_n/F_{n-1}$", "$a_i * b_j$",
                              #"$$\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}$$"#,
                              #"$$\frac{1+\sqrt{5}}{2}$$"#])
    }

    @MainActor
    func testDollarsInPricesAndCodeStayLiteral() throws {
        let reply = #"""
        Prices $10 to $20, \$25 or \$35 and `$n$`. Compute $2+2$.

        ```sh
        echo $PATH "$n$"
        ```
        """#
        let text = try NativeMarkdownParser().attributedString(for: reply)
        let result = String(text.characters)
        XCTAssertTrue(result.contains("Prices $10 to $20, $25 or $35 and $n$."))
        XCTAssertTrue(result.contains(#"echo $PATH "$n$""#))
        XCTAssertEqual(text.runs.compactMap { $0.textual.attachment?.description }, ["$2+2$"])
    }

    @MainActor
    func testUnknownTeXNeverDisappearsAndImagesDoNotLoad() throws {
        let input = #"Here is $\unsupportedtest{x}$, ![alt](https://example.com/image.jpg) and $not yet"#
        let text = try NativeMarkdownParser().attributedString(for: input)
        XCTAssertEqual(String(text.characters), #"Here is $\unsupportedtest{x}$, alt and $not yet"#)
        XCTAssertFalse(text.runs.contains { $0.imageURL != nil })
    }

    func testAppendRewritesAndArtifactExtractionKeepBlockOrder() {
        let cache = NativeReplyCache()
        var message = ChatMessage(role: .assistant, text: "")
        let complete = String(repeating: "🙂 Introduction\n\n", count: 40) +
            "````swift\nlet a = 1\n\n```\n````\n\n~~~html\n<input>\n~~~\n\nNext.\n\n```artifact demo.html\n<div>"
        for piece in complete {
            message.text.append(piece)
            _ = cache.blocks(for: message, streaming: true)
        }
        let blocks = cache.blocks(for: message, streaming: true)
        XCTAssertEqual(blocks, NativeReplyBlock.split(complete))
        XCTAssertEqual(blocks.compactMap(\.fence?.closed), [true, true, false])
        XCTAssertEqual(blocks.last?.fence?.artifactName, "demo.html")
        XCTAssertEqual(blocks.first(where: { $0.fence != nil })?.code, "let a = 1\n\n```")
        message.text = "Changed\n```python\nprint(1)\n```"
        XCTAssertEqual(cache.blocks(for: message, streaming: true).last?.code, "print(1)")
        message.text = "Final!"
        XCTAssertEqual(cache.blocks(for: message, streaming: false).map(\.source), ["Final!"])
    }

    func testDemoStaysInCodeUntilExplicitArtifactIsComplete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = NativeWorkspace(root: root)
        let id = UUID()
        let example = "```html\n<p>Hello</p>\n```"
        let partial = example + "\n\n```artifact demo.html\n<input type=range>"
        var message = ChatMessage(role: .assistant, text: partial)
        XCTAssertEqual(try NativeArtifacts.render(message, workspace: workspace, chatID: id), message)
        message.text += "\n```"
        let complete = try NativeArtifacts.render(message, workspace: workspace, chatID: id)
        XCTAssertEqual(complete.text, example)
        let file = try XCTUnwrap(complete.attachments.first)
        XCTAssertEqual(file.lastPathComponent, "demo.html")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "<input type=range>")
    }
}
