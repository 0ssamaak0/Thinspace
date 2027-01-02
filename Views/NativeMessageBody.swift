import SwiftUI
import Textual

/// A visible section of an assistant reply. Normal text, tables and equations
/// stay in SwiftUI. The code highlighter only runs for visible, finished code.
struct NativeMessageBody: View, Equatable {
    let message: UUID
    let selection: ReplySelection
    let block: NativeReplyBlock
    let parser: NativeMarkdownParser
    let points: CGFloat
    let streaming: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.message == rhs.message, lhs.points == rhs.points, lhs.parser == rhs.parser,
              lhs.selection === rhs.selection else { return false }
        if let fence = lhs.block.fence {
            // A streaming artifact only shows its name. Other fences render
            // identically when the next block takes over as the streaming tail.
            if lhs.streaming, rhs.streaming, fence.artifactName != nil {
                return lhs.block.id == rhs.block.id && lhs.block.fence == rhs.block.fence
            }
            if lhs.streaming != rhs.streaming, fence.artifactName != nil { return false }
        } else if lhs.streaming != rhs.streaming { return false }
        return lhs.block == rhs.block
    }

    // Keep the glyph size and leading steady when a streaming fence closes.
    private var codePoints: CGFloat { max(12, points * 0.9) }

    var body: some View {
        let content = ReplyContent(block: block, parser: parser, streaming: streaming)
        Group {
            if streaming, let fence = block.fence, let name = fence.artifactName {
                Label("Preparing " + name, systemImage: "doc.badge.ellipsis")
                    .font(.system(size: points * 0.88, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            } else if let fence = block.fence, content.isPlainCode {
                // Don't tokenize a growing fence on every chunk or feed very
                // large generated files through the syntax highlighter.
                plainCode(block.code ?? "", language: fence.info)
            } else {
                StructuredText(content.markup, parser: content)
                    .textual.lineSpacing(.fontScaled(0.2))
                    .textual.paragraphStyle(ReplyParagraphStyle())
                    .textual.headingStyle(ReplyHeadingStyle())
                    .textual.codeBlockStyle(ReplyCodeStyle(scale: codePoints / points))
                    .textual.tableStyle(.overflow(relativeWidth: 2))
                    .textual.tableCellStyle(ReplyTableCellStyle())
                    .textual.overflowMode(.scroll)
            }
        }
        .font(.system(size: points))
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .overlayPreferenceValue(ReplyLayoutKey.self) { layout in
            if !layout.labels.isEmpty {
                GeometryReader { proxy in
                    ReplySelectionRow(message: message, selection: selection, content: content,
                                      layout: layout, geometry: proxy)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func plainCode(_ value: String, language: String) -> some View {
        CodeCard(language: language, copy: { TranscriptCopyButton.copy(value) }) {
            Text(verbatim: value)
                .font(.system(size: codePoints, design: .monospaced))
                .lineSpacing(codePoints * 0.28)
        }
    }
}

// Collect the labels before Textual's scrollable containers consume their
// layout preferences. List markers and the code toolbar are not text runs.
private struct ReplyParagraphStyle: StructuredText.ParagraphStyle {
    func makeBody(configuration: Configuration) -> some View {
        StructuredText.DefaultParagraphStyle().makeBody(configuration: configuration)
            .replyLabel()
    }
}

private struct ReplyTableCellStyle: StructuredText.TableCellStyle {
    func makeBody(configuration: Configuration) -> some View {
        StructuredText.DefaultTableCellStyle().makeBody(configuration: configuration)
            .replyLabel()
    }
}

private struct ReplyHeadingStyle: StructuredText.HeadingStyle {
    func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = switch configuration.headingLevel {
        case 1: 1.42
        case 2: 1.26
        case 3: 1.13
        default: 1
        }
        configuration.label
            .replyLabel()
            .textual.fontScale(scale)
            .textual.lineSpacing(.fontScaled(0.14))
            .textual.blockSpacing(.fontScaled(top: 1.2, bottom: 0.45))
            .fontWeight(.semibold)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ReplyCodeStyle: StructuredText.CodeBlockStyle {
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        CodeCard(language: configuration.languageHint, copy: configuration.codeBlock.copyToPasteboard) {
            configuration.label
                .textual.lineSpacing(.fontScaled(0.28))
                .textual.fontScale(scale)
                .monospaced()
        }
        .textual.blockSpacing(.fontScaled(top: 0.85, bottom: 0.25))
    }
}

private struct CodeCard<Code: View>: View {
    let language: String?
    let copy: () -> Void
    @ViewBuilder let content: () -> Code
    @State private var wrap = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var toolbarColor: Color { contrast == .increased ? .primary : .secondary }

    private var title: String {
        guard let language = language?.split(maxSplits: 1, whereSeparator: \.isWhitespace).first else { return "Code" }
        switch language.lowercased() {
        case "js", "javascript": return "JavaScript"
        case "ts", "typescript": return "TypeScript"
        case "objc", "objective-c": return "Objective-C"
        case "sh", "shell": return "Shell"
        case "html", "css", "sql", "json", "yaml", "xml", "url", "csv": return language.uppercased()
        default: return language.prefix(1).uppercased() + language.dropFirst()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Overflow { state in
                HStack(spacing: 14) {
                    Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button { wrap.toggle() } label: {
                        Image(systemName: "return")
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                            .foregroundStyle(wrap ? Color.accentColor : toolbarColor)
                    }
                    .buttonStyle(.plain)
                    .help(wrap ? "Scroll Long Lines" : "Wrap Long Lines")
                    .accessibilityLabel(wrap ? "Scroll Long Lines" : "Wrap Long Lines")
                    TranscriptCopyButton(label: "Copy Code", action: copy)
                        .fixedSize()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(toolbarColor)
                .padding(.horizontal, 15).frame(height: 37)
                .frame(width: state.containerWidth)
            }
            .textual.overflowMode(.scroll)
            .scrollDisabled(true)
            .scrollIndicators(.hidden)
            .frame(height: 37)
            .anchorPreference(key: ReplyLayoutKey.self, value: .bounds) { .init(toolbars: [$0]) }
            Divider()
            Overflow {
                content()
                    .replyLabel()
                    .fixedSize(horizontal: !wrap, vertical: true)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 11)
            }
            .textual.overflowMode(wrap ? .wrap : .scroll)
        }
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 13))
        .clipShape(.rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(contrast == .increased ? Color.primary.opacity(0.5) : Color.primary.opacity(0.12))
                .allowsHitTesting(false)
        }
    }
}

struct TranscriptCopyButton: View {
    let label: String
    var iconOnly = false
    let action: () -> Void
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            action()
            copied = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                if !iconOnly { Text(copied ? "Copied" : "Copy") }
            }
            .frame(width: iconOnly ? 24 : nil, height: iconOnly ? 24 : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : label)
        .help(label)
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            copied = false
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
