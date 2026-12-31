import SwiftUI

struct NativeChatHistory: View {
    let composer: NativeComposer
    let overlay: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var query: String
    @State private var removing: NativeChat?
    @FocusState.Binding var searching: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private func results(for term: String) -> [NativeChat] {
        let chats = composer.conversations
        guard !term.isEmpty, !chats.isEmpty else { return chats }
        let matchingProviders = LLMProvider.allCases.filter {
            $0.nativeName.localizedStandardContains(term) || $0.cliName.localizedStandardContains(term)
        }
        return chats.filter {
            matchingProviders.contains($0.provider) || $0.title.localizedStandardContains(term)
        }
    }

    var body: some View {
        if !composer.isTemporary {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let chats = results(for: term)
            VStack(spacing: 10) {
                header
                searchField
                    .onSubmit {
                        if let first = chats.first { open(first) }
                    }
                if chats.isEmpty {
                    emptyState(hasQuery: !term.isEmpty)
                } else {
                    List(chats) { item in
                        row(item)
                            .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                            .listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Rectangle().fill(.bar)
                }
            }
            .confirmationDialog("Remove this chat from Thinspace?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { item in
                Button("Remove", role: .destructive) { composer.forget(item) }
            } message: { item in
                Text("“\(item.title)” will be removed from Thinspace. The CLI’s history and exported files will remain.")
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Chats").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("New Chat", systemImage: "square.and.pencil") {
                composer.newChat()
                if overlay { composer.showingHistory = false }
            }
            .disabled(composer.generating)
            .help("New chat with \(composer.provider.nativeName) (⌘N)")
            if overlay {
                Button("Close History", systemImage: "xmark") {
                    composer.showingHistory = false
                    composer.requestFocus()
                }
                .help("Close History (⌘.)")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search chats", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onAppear { if overlay { searching = true } }
                .help("Search by title or agent (⌘F). Press Return to open the first match.")
                .onChange(of: composer.focusHistorySearch, initial: true) { _, requested in
                    guard requested else { return }
                    composer.focusHistorySearch = false
                    searching = true
                }
                .onExitCommand {
                    if query.isEmpty {
                        searching = false
                        if overlay { composer.showingHistory = false }
                        composer.requestFocus()
                    } else {
                        query = ""
                    }
                }
            if !query.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill", action: clearSearch)
                    .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                    .help("Clear Search (Esc)")
            } else if !searching {
                Text("⌘F").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                    .onTapGesture { searching = true }
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(.quaternary, in: .rect(cornerRadius: 9))
        .overlay {
            if searching || contrast == .increased {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(searching ? Color.accentColor : Color.secondary, lineWidth: searching ? 2 : 1)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 12)
    }

    private func emptyState(hasQuery: Bool) -> some View {
        VStack(spacing: 7) {
            Image(systemName: hasQuery ? "magnifyingglass" : "clock")
                .font(.title2).accessibilityHidden(true)
            Text(hasQuery ? "No matching chats" : "No saved chats").font(.headline)
            if hasQuery {
                Button("Clear Search", action: clearSearch).buttonStyle(.link)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clearSearch() {
        query = ""
        searching = true
    }

    private func open(_ item: NativeChat) {
        guard !composer.generating else { return }
        searching = false
        if item.id == composer.chat.id { composer.requestFocus() }
        else { composer.open(item) }
        if overlay { composer.showingHistory = false }
    }

    private func row(_ item: NativeChat) -> some View {
        let selected = item.id == composer.chat.id
        let accent = item.provider.surfaceTint
        let title = item.title
        return Button {
            open(item)
        } label: {
            HStack(spacing: 9) {
                ProviderMark(provider: item.provider, size: 20)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body.weight(selected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        Text(item.provider.nativeName)
                            .fontWeight(.medium)
                            .foregroundStyle(contrast == .increased ? .primary : item.provider.labelColor(in: scheme))
                        Spacer(minLength: 0)
                        if Calendar.current.isDateInToday(item.updated) {
                            Text(item.updated, style: .time)
                        } else {
                            Text(item.updated, format: .dateTime.month(.abbreviated).day())
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(contrast == .increased ? .primary : .secondary)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(HistoryRowStyle(accent: accent, selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(composer.generating)
        .help("\(title)\n\(item.provider.nativeName) · \(item.updated.formatted())")
        .contextMenu {
            Button("Remove from History", systemImage: "trash", role: .destructive) { removing = item }
                .disabled(composer.generating)
        }
    }
}

private struct HistoryRowStyle: ButtonStyle {
    let accent: Color
    let selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let opacity = configuration.isPressed ? 0.22 : selected ? 0.16 : hovering ? 0.07 : 0
        configuration.label
            .background(accent.opacity(opacity), in: .rect(cornerRadius: 10))
            .overlay {
                if selected && (contrast == .increased || differentiateWithoutColor) {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(.primary, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovering = $0 }
    }
}
