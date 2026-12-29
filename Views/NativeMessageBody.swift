import SwiftUI

/// Foundation parses the Markdown and this view supplies the block layout that
/// SwiftUI Text leaves to its caller. One Text keeps the whole reply selectable.
struct NativeMessageBody: View, Equatable {
    let text: String
    let markdown: Bool

    var body: some View {
        Text(markdown ? Self.renderMarkdown(text) : AttributedString(text))
            .font(.body)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func renderMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: text, options: options),
              !parsed.characters.isEmpty else { return AttributedString(text) }

        var result = AttributedString()
        var lastBlock: Int?
        var lastListItem: Int?
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let block = components.first
            if block?.identity != lastBlock {
                let listItems = components.filter {
                    if case .listItem = $0.kind { return true }
                    return false
                }
                let item = listItems.first
                if !result.characters.isEmpty {
                    result.append(AttributedString(item != nil && lastListItem != nil ? "\n" : "\n\n"))
                }
                if let item, case .listItem(let ordinal) = item.kind, item.identity != lastListItem {
                    let indent = String(repeating: "\u{2002}", count: max(0, listItems.count - 1) * 2)
                    let parent = components.drop(while: { $0.identity != item.identity }).dropFirst().first
                    let marker = parent?.kind == .orderedList ? "\(ordinal)." : "•"
                    result.append(AttributedString("\(indent)\(marker)\u{2002}"))
                }
                lastBlock = block?.identity
                lastListItem = item?.identity
            }

            if run.imageURL != nil {
                // Only model-approved local attachments have visual previews.
                let alt = String(parsed[run.range].characters).replacingOccurrences(of: "\u{FFFC}", with: "")
                result.append(AttributedString(alt.isEmpty ? "Image" : alt))
                continue
            }

            var part = AttributedString(parsed[run.range])
            part.presentationIntent = nil
            switch block?.kind {
            case .header(let level):
                part.font = level == 1 ? .title3.weight(.semibold) : .headline
            case .codeBlock:
                if part.characters.last == "\n" { part.characters.removeLast() }
                part.font = .system(.callout, design: .monospaced)
            default:
                if run.inlinePresentationIntent?.contains(.code) == true {
                    part.font = .system(.callout, design: .monospaced)
                    part.backgroundColor = Color(nsColor: .quaternaryLabelColor)
                }
            }
            result.append(part)
        }
        return result
    }
}
