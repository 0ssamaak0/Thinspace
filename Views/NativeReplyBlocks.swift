import Foundation

/// A section is one row in the transcript's lazy stack. The byte offset is
/// stable across appends and also orders selection endpoints within a reply.
struct NativeReplyBlock: Equatable, Identifiable {
    let id: Int
    let source: String
    let fence: Fence?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.fence == rhs.fence &&
        lhs.source.utf8.count == rhs.source.utf8.count &&
        NativeReplyCache.hasPrefix(lhs.source, rhs.source)
    }

    struct Fence: Equatable {
        let marker: Character
        let count: Int
        let info: String
        var closed = false

        init?(_ line: Substring) {
            guard let marker = line.first, marker == "`" || marker == "~" else { return nil }
            let count = line.prefix { $0 == marker }.count
            guard count >= 3 else { return nil }
            let info = line.dropFirst(count).trimmingCharacters(in: .whitespaces)
            guard marker != "`" || !info.contains("`") else { return nil }
            self.marker = marker
            self.count = count
            self.info = info
        }

        func closes(_ line: Substring) -> Bool {
            let prefix = line.prefix { $0 == marker }
            return prefix.count >= count && line[prefix.endIndex...].allSatisfy(\.isWhitespace)
        }

        var artifactName: String? {
            let words = info.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard words.count == 2, words.first == "artifact" else { return nil }
            return String(words[1])
        }
    }

    /// Keep code unchanged, including indentation, when showing an HTML source
    /// or the unfinished tail of a streaming code block.
    var code: String? {
        guard let fence, let newline = source.firstIndex(where: \.isNewline) else { return nil }
        var body = source[source.index(after: newline)...]
        if fence.closed {
            guard let last = body.lastIndex(where: \.isNewline) else { return "" }
            body = body[..<last]
        }
        return String(body)
    }

    /// Keep HTML fragments as ordinary code examples. An entire fenced page
    /// can run in memory without writing anything to the workspace.
    var htmlDocument: String? {
        guard let fence, fence.closed, fence.info.lowercased() == "html", let code else { return nil }
        let start = code.drop(while: \.isWhitespace).prefix(16).lowercased()
        return start.hasPrefix("<!doctype html") || start.hasPrefix("<html") ? code : nil
    }

    /// Textual's default math fence bypasses the parser. Route complete
    /// equations through the same bounds check and fallback as display math.
    var displaySource: String {
        guard let fence, fence.closed, fence.info.lowercased() == "math", let code else { return source }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$") { return trimmed }
        if trimmed.hasPrefix(#"\["#), trimmed.hasSuffix(#"\]"#) { return trimmed }
        return "$$" + trimmed + "$$"
    }

    /// Keep a partially received display equation on its own centered line.
    /// A table can arrive one cell at a time, before its alignment row. Only
    /// synthesize temporary markup for the last, actively growing section.
    var streamingSource: String {
        guard fence == nil else { return displaySource }
        let text = source.drop(while: \.isWhitespace)
        if (text.hasPrefix("$$") && !text.dropFirst(2).contains("$$")) ||
            (text.hasPrefix(#"\["#) && !text.dropFirst(2).contains(#"\]"#)) {
            return #"$$\cdots$$"#
        }
        guard text.first == "|" else { return source }
        let lines = text.split(maxSplits: 2, whereSeparator: \.isNewline)
        guard lines.count <= 2, let header = lines.first,
              lines.count == 1 || lines[1].allSatisfy({ $0.isWhitespace || "|:-".contains($0) })
        else { return source }
        let cells = header.split(separator: "|").count
        if cells == 0 { return "…" }
        return header + "\n|" + String(repeating: "---|", count: cells)
    }

    static func split(_ text: String, startingAt offset: Int = 0,
                      continuing open: (fence: Fence, lineStart: Int)? = nil) -> [Self] {
        guard !text.isEmpty else { return [] }
        var result: [Self] = []
        var start = text.utf8.index(text.startIndex, offsetBy: offset)
        var cursor = open.map { text.utf8.index(text.startIndex, offsetBy: $0.lineStart) } ?? start
        var fence = open?.fence
        var mathEnd: String?
        var blank = false
        var inList = false
        var structured = false

        func finish(at end: String.Index) {
            var slice = text[start..<end]
            while slice.last?.isNewline == true { slice.removeLast() }
            if !slice.isEmpty {
                result.append(Self(id: text.utf8.distance(from: text.startIndex, to: start),
                                   source: String(slice), fence: fence))
            }
            start = end
            fence = nil
            inList = false
            structured = false
            blank = false
        }

        while cursor < text.endIndex {
            let lineStart = cursor
            let end = text[cursor...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = text[cursor..<end]
            cursor = end == text.endIndex ? end : text.index(after: end)
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            let indent = line[..<trimmed.startIndex]
            let indented = indent.contains("\t") || indent.utf8.count > 3

            if let open = fence {
                if !indented && open.closes(trimmed) {
                    fence?.closed = true
                    finish(at: cursor)
                }
                continue
            }
            if let delimiter = mathEnd {
                if trimmed.contains(delimiter) { mathEnd = nil }
                continue
            }
            guard let initial = trimmed.first else {
                if start == lineStart { start = cursor }
                blank = true
                continue
            }

            // A reference definition can change links in earlier sections,
            // but bracketed text inside a code block cannot.
            if initial == "[", !indented, trimmed.contains("]:"),
               trimmed.range(of: #"^\[[^\]\r\n]+\]:\s*\S"#, options: .regularExpression) != nil {
                return [Self(id: 0, source: text, fence: nil)]
            }

            let list = Self.isListItem(trimmed)
            let nested = indented || (inList && !indent.isEmpty)
            if !nested, let open = Fence(trimmed) {
                finish(at: lineStart)
                fence = open
                continue
            }

            // Tables, lists, and quotes have expensive independent layouts.
            // Keep them stable when the next paragraph starts arriving.
            let element = list || "#>|".contains(initial) || trimmed.hasPrefix("$$") || trimmed.hasPrefix(#"\["#)
            if blank, !nested, !(inList && list),
               structured || element || text[start..<lineStart].utf8.count >= 480 {
                finish(at: lineStart)
            }
            if !nested {
                if element { structured = true }
                if list { inList = true }
                else if blank { inList = false }
                if trimmed.hasPrefix("$$"), !trimmed.dropFirst(2).contains("$$") { mathEnd = "$$" }
                if trimmed.hasPrefix(#"\["#), !trimmed.dropFirst(2).contains(#"\]"#) { mathEnd = #"\]"# }
            }
            blank = false
        }
        finish(at: text.endIndex)
        return result
    }

    private static func isListItem(_ line: Substring) -> Bool {
        let rest = line.drop(while: \.isNumber)
        guard let marker = rest.first else { return false }
        let allowed = line.startIndex == rest.startIndex ? "-*+" : ".)"
        return allowed.contains(marker) && rest.dropFirst().first?.isWhitespace == true
    }
}

/// The same byte offset occurs in every answer. A lazy stack needs a single
/// list of identities that stay unique across messages as new turns arrive.
struct NativeTranscriptItem: Identifiable {
    struct ID: Hashable {
        let message: UUID
        let offset: Int?
    }
    let message: ChatMessage
    let block: NativeReplyBlock?
    let first: Bool
    let last: Bool
    let streaming: Bool
    var id: ID { ID(message: message.id, offset: block?.id) }
}

/// A per-transcript cache. No response data survives closing the conversation.
final class NativeReplyCache {
    private struct Entry {
        let text: String
        let blocks: [NativeReplyBlock]
        let streaming: Bool
    }
    private var entries: [UUID: Entry] = [:]

    // A selected row may have scrolled out of the lazy stack before Copy.
    func reply(for id: UUID) -> (blocks: [NativeReplyBlock], streaming: Bool)? {
        guard let entry = entries[id] else { return nil }
        return (entry.blocks, entry.streaming)
    }

    func items(for messages: [ChatMessage], responding: Bool) -> [NativeTranscriptItem] {
        var items: [NativeTranscriptItem] = []
        items.reserveCapacity(messages.count)
        var responses = 0
        for message in messages {
            let fromAgent = message.role == .assistant
            if fromAgent { responses += 1 }
            let streaming = fromAgent && responding && message.id == messages.last?.id
            let parts = fromAgent ? blocks(for: message, streaming: streaming) : []
            if parts.isEmpty {
                // Pending turns use the separate loading row.
                guard !fromAgent || !message.attachments.isEmpty || message.isError else { continue }
                items.append(.init(message: message, block: nil, first: true, last: true, streaming: streaming))
            } else {
                for part in parts {
                    items.append(.init(message: message, block: part, first: part.id == parts.first?.id,
                                       last: part.id == parts.last?.id, streaming: streaming))
                }
            }
        }
        // Editing in a temporary chat replaces its suffix without changing
        // the chat id. Discard superseded replies as soon as they leave.
        if entries.count > responses {
            let live = Set(messages.lazy.filter { $0.role == .assistant }.map(\.id))
            entries = entries.filter { live.contains($0.key) }
        }
        return items
    }

    func blocks(for message: ChatMessage, streaming: Bool) -> [NativeReplyBlock] {
        let text = message.text
        let blocks: [NativeReplyBlock]
        if let previous = entries[message.id], previous.streaming == streaming,
           Self.hasPrefix(text, previous.text) {
            if previous.text.utf8.count == text.utf8.count { return previous.blocks }
            blocks = streaming ? Self.appending(text, to: previous) : NativeReplyBlock.split(text)
        } else {
            // Providers can replace an answer, and saving artifacts rewrites
            // it at completion. Always reconcile at the end of a stream.
            blocks = NativeReplyBlock.split(text)
        }
        entries[message.id] = Entry(text: text, blocks: blocks, streaming: streaming)
        return blocks
    }

    /// Byte offsets must still refer to the same bytes. Unicode-equivalent
    /// strings can have different encodings, especially across a replacement.
    fileprivate static func hasPrefix(_ text: String, _ prefix: String) -> Bool {
        guard text.utf8.count >= prefix.utf8.count else { return false }
        var text = text, prefix = prefix
        return text.withUTF8 { full in
            prefix.withUTF8 { bytes in
                guard !bytes.isEmpty, let lhs = full.baseAddress, let rhs = bytes.baseAddress else {
                    return bytes.isEmpty
                }
                return lhs == rhs || memcmp(lhs, rhs, bytes.count) == 0
            }
        }
    }

    private static func appending(_ text: String, to previous: Entry) -> [NativeReplyBlock] {
        let old = previous.blocks
        guard let last = old.last else { return NativeReplyBlock.split(text) }

        // A closed fence isolates the next block from all earlier context.
        // The closer itself can still change until its newline arrives.
        if last.fence?.closed == true, previous.text.last?.isNewline == true, previous.text.last != "\r" {
            let tail = NativeReplyBlock.split(text, startingAt: previous.text.utf8.count)
            return tail.first?.id == 0 ? tail : old + tail
        }
        // A partial line can still become a list, a fence or a reference
        // definition. In an open fence only its last line can become a closer.
        var index = old.count - 1
        if index > 0, last.fence?.closed != true, old[index - 1].fence?.closed != true {
            index -= 1
        }
        var resume: (NativeReplyBlock.Fence, Int)?
        if let fence = last.fence, !fence.closed, previous.text.last != "\r" {
            let start = previous.text.utf8.index(previous.text.startIndex, offsetBy: last.id)
            if let end = previous.text[start...].lastIndex(where: \.isNewline) {
                let nextLine = previous.text.index(after: end)
                index = old.count - 1
                resume = (fence, previous.text.utf8.distance(from: previous.text.startIndex, to: nextLine))
            }
        }
        let tail = NativeReplyBlock.split(text, startingAt: old[index].id, continuing: resume)
        if index == 0 || tail.first?.id == 0 { return tail }
        return old.prefix(index) + tail
    }
}
