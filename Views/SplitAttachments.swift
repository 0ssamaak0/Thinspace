//
//  SplitAttachments.swift
//  Thinspace
//

import SwiftUI

struct SplitAttachments: View {
    let composer: NativeComposer
    let presented: Bool
    @State private var editingQuote = false

    var body: some View {
        HStack(spacing: 6) {
            if composer.files.count > 1 {
                Label("\(composer.files.count)", systemImage: "paperclip")
                    .font(.callout.monospacedDigit())
                    .accessibilityLabel("\(composer.files.count) files attached")
            }
            ScrollViewReader { reader in
                chips.onChange(of: composer.files) { before, after in
                    // Reveal additions even when the row was already full.
                    if after.count > before.count, let last = after.last {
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
                    chip(remove: "Remove selection", action: { composer.replaceQuote(nil) }) {
                        Button { editingQuote = true } label: {
                            Label(String(quote.prefix(160)).replacingOccurrences(of: "\n", with: " "),
                                  systemImage: "quote.opening")
                        }
                        .help("Review and edit selection")
                        .accessibilityHint("Review and edit selection")
                        .popover(isPresented: $editingQuote) {
                            QuoteEditor(text: quote) { value in
                                if composer.draftRevision == revision, composer.quote == quote {
                                    composer.replaceQuote(value)
                                }
                                editingQuote = false
                            }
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
            .buttonStyle(.plain)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(
        remove: String, action: @escaping () -> Void, @ViewBuilder label: () -> some View
    ) -> some View {
        HStack(spacing: 4) {
            label().lineLimit(1).frame(maxWidth: 196)
            Button(action: action) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .accessibilityLabel(remove)
            .help(remove)
        }
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .frame(height: 31)
        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 11))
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
