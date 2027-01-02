import AppKit
import Textual

/// Textual and selection share one parse of a visible block. For a block
/// outside the lazy stack we only need the text, and only when copying.
@MainActor
final class ReplyContent: MarkupParser {
    let block: NativeReplyBlock
    private let parser: NativeMarkdownParser
    private let streaming: Bool

    init(block: NativeReplyBlock, parser: NativeMarkdownParser, streaming: Bool) {
        self.block = block
        self.parser = parser
        self.streaming = streaming
    }

    var isPlainCode: Bool {
        guard let fence = block.fence else { return false }
        return !fence.closed || block.source.utf8.count > 65_536
    }

    lazy var markup = streaming ? block.streamingSource : block.displaySource
    private lazy var parsed = (try? parser.attributedString(for: markup)) ?? AttributedString(markup)
    func attributedString(for input: String) throws -> AttributedString {
        if input == markup { return parsed }
        return try parser.attributedString(for: input)
    }

    lazy var text = selectionText(formatted: false)

    func selectionText(formatted: Bool) -> ReplySelectionText {
        if isPlainCode { return ReplySelectionText(code: block.code ?? "") }
        return ReplySelectionText(parsed, formatted: formatted)
    }
}

/// One range per rendered label, in the same UTF-16 coordinates as Text.Layout.
/// Foundation's full Markdown parser omits the separators between paragraphs,
/// list items and table cells. Insert them without making them hit targets.
struct ReplySelectionText {
    let value: NSAttributedString
    let fragments: [Range<Int>]
    private static let equation = NSAttributedString.Key("ThinspaceEquation")

    init(code: String) {
        value = NSAttributedString(string: code)
        fragments = [0..<value.length]
    }

    @MainActor
    init(_ parsed: AttributedString, formatted: Bool) {
        let output = NSMutableAttributedString()
        var ranges: [Range<Int>] = []
        var previous: PresentationIntent?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            let kind = components.first?.kind
            if case .thematicBreak = kind { continue }
            let item = components.firstIndex { component in
                if case .listItem = component.kind { return true }
                return false
            }
            if output.length > 0 {
                let separator: String
                if case .tableCell = kind, previous?.components.last == components.last {
                    separator = previous?.components.dropFirst().first == components.dropFirst().first ? "\t" : "\n"
                } else if item != nil {
                    separator = "\n"
                } else {
                    separator = "\n\n"
                }
                output.append(NSAttributedString(string: separator))
            }
            if let item, case .listItem(let ordinal) = components[item].kind,
               previous?.components.contains(components[item]) != true, item + 1 < components.count {
                let ordered = components[item + 1].kind == .orderedList
                output.append(NSAttributedString(string: ordered ? "\(ordinal). " : "• "))
            }
            let start = output.length
            for run in parsed[range].runs {
                var attributes = formatted ? Self.copyAttributes(run) : [:]
                if let url = run.link { attributes[.link] = url }
                if let math = run.textual.attachment { attributes[Self.equation] = math.description }
                let text = String(parsed[run.range].characters)
                output.append(NSAttributedString(string: text, attributes: attributes))
            }
            // The highlighter omits the line terminator before the closing fence.
            if case .codeBlock = kind, output.length > start, output.string.last == "\n" {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
            }
            ranges.append(start..<output.length)
            previous = intent
        }
        value = output
        fragments = ranges
    }

    @MainActor
    private static func copyAttributes(_ run: AttributedString.Runs.Run) -> [NSAttributedString.Key: Any] {
        let inline = run.inlinePresentationIntent ?? []
        let kind = run.presentationIntent?.components.first?.kind
        var attributes: [NSAttributedString.Key: Any] = [:]
        var traits: NSFontTraitMask = []
        if inline.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
        if inline.contains(.emphasized) { traits.insert(.italicFontMask) }
        if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if case .header = kind { traits.insert(.boldFontMask) }
        var mono = inline.contains(.code)
        if case .codeBlock = kind { mono = true }
        let font: NSFont = mono ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        attributes[.font] = traits.isEmpty ? font : NSFontManager.shared.convert(font, toHaveTrait: traits)
        return attributes
    }

    func slice(_ range: Range<Int>) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: value.attributedSubstring(from: NSRange(range)))
        result.enumerateAttribute(Self.equation, in: NSRange(location: 0, length: result.length),
                                  options: [.reverse, .longestEffectiveRangeNotRequired]) { math, range, _ in
            if let math = math as? String {
                result.replaceCharacters(in: range, with: NSAttributedString(string: String(repeating: math, count: range.length)))
            }
        }
        return result
    }
}

struct ReplyPosition: Comparable {
    let block: Int
    let offset: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.block, lhs.offset) < (rhs.block, rhs.offset)
    }
}

extension Range where Bound == ReplyPosition {
    func intersection(block: Int, length: Int) -> Range<Int>? {
        guard lowerBound.block <= block, block <= upperBound.block else { return nil }
        let start = block == lowerBound.block ? lowerBound.offset : 0
        let end = block == upperBound.block ? Swift.min(upperBound.offset, length) : length
        return start < end ? start..<end : nil
    }

    @MainActor
    func copiedText(message: UUID, cache: NativeReplyCache, parser: NativeMarkdownParser) -> NSAttributedString {
        let result = NSMutableAttributedString()
        guard let reply = cache.reply(for: message) else { return result }
        for block in reply.blocks where lowerBound.block <= block.id && block.id <= upperBound.block {
            // Demo cards and pending artifact labels are controls, not reply text.
            if reply.streaming ? block.fence?.artifactName != nil : block.htmlDocument != nil { continue }
            let content = ReplyContent(block: block, parser: parser,
                                       streaming: reply.streaming && block.id == reply.blocks.last?.id)
            let text = content.selectionText(formatted: true)
            guard let range = intersection(block: block.id, length: text.value.length) else { continue }
            if result.length > 0 { result.append(NSAttributedString(string: "\n\n")) }
            result.append(text.slice(range))
        }
        return result
    }
}
