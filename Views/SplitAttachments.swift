//
//  SplitAttachments.swift
//  Thinspace
//

import SwiftUI

struct SplitAttachments: View {
    let composer: NativeComposer
    let presented: Bool
    let temporaryStyle: PrivateChatStyle.Composer?
    @State private var editingQuote = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 6) {
            if composer.files.count > 1 {
                Label("\(composer.files.count)", systemImage: "paperclip")
                    .font(.callout.monospacedDigit())
                    .fixedSize()
                    .accessibilityLabel("\(composer.files.count) files attached")
                    .help("Scroll horizontally or hold Shift while scrolling to review attachments")
            }
            ScrollViewReader { reader in
                chips.onChange(of: composer.files, initial: true) { before, after in
                    // The row may first appear with an entire batch already attached.
                    if after.count >= before.count, let last = after.last {
                        reader.scrollTo(last, anchor: .trailing)
                    }
                }
            }
        }
        .frame(height: 32)
        .onChange(of: composer.draftRevision) { editingQuote = false }
        .onChange(of: presented) { editingQuote = false }
    }

    private var chips: some View {
        let revision = composer.draftRevision
        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                if let quote = composer.quote {
                    let preview = quote.prefix(160).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    chip(remove: "Remove selection", action: { composer.replaceQuote(nil) }) {
                        Button { editingQuote = true } label: {
                            Label(preview.isEmpty ? "Selected text" : preview, systemImage: "quote.opening")
                                .frame(height: 26)
                                .contentShape(Rectangle())
                        }
                        .help("Review and edit selection")
                        .accessibilityLabel("Edit selected text")
                        .accessibilityValue(Text(verbatim: preview))
                        .popover(isPresented: $editingQuote) {
                            QuoteEditor(text: quote) { value in
                                if composer.draftRevision == revision, composer.quote == quote {
                                    composer.replaceQuote(value)
                                }
                                editingQuote = false
                            }
                            .composerPopover(temporaryStyle)
                        }
                    }
                }
                ForEach(composer.files, id: \.self) { url in
                    chip(remove: "Remove \(url.lastPathComponent)", action: { composer.removeFile(url) }) {
                        Label(url.lastPathComponent, systemImage: "doc")
                            .truncationMode(.middle)
                            .help(url.path)
                    }
                }
            }
            .font(.callout)
            .buttonStyle(.plain)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func chip(
        remove: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return HStack(spacing: 4) {
            label().lineLimit(1).frame(maxWidth: 168)
            RemoveAttachmentButton(title: remove, action: action)
        }
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .frame(height: 31)
        .background(.primary.opacity(0.08), in: shape)
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(.primary.opacity(0.65)).allowsHitTesting(false)
            }
        }
    }
}

private struct RemoveAttachmentButton: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 20, height: 20)
                .background(.primary.opacity(hovered ? 0.14 : 0), in: Circle())
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct QuoteEditor: View {
    @State var text: String
    let save: (String?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Selected Text", systemImage: "quote.opening").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 160)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 10))
                .accessibilityLabel("Selected text")
            HStack {
                Button("Remove", role: .destructive) { save(nil) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { save(text) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
