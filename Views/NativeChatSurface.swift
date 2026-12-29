import SwiftUI

struct NativeChatSurface: View {
    let composer: NativeComposer
    var compact = false
    var onComposerHeight: ((CGFloat) -> Void)?
    @State private var query = ""
    @State private var removing: NativeChat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < 658
            let showHistory = !compact && composer.showingHistory && !composer.isTemporary
            HStack(spacing: 0) {
                if showHistory && !narrow {
                    history(overlay: false).frame(width: min(247, geometry.size.width * 0.32))
                    Divider()
                }
                VStack(spacing: 0) {
                    if composer.hasConversation {
                        if compact {
                            Text(composer.provider.cliName)
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                                .frame(height: 44).padding(.top, 4)
                        }
                        NativeTranscript(messages: composer.chat.messages, provider: composer.provider, compact: compact,
                                         isResponding: composer.generating, status: composer.status)
                            .id(composer.chat.id)
                            .clipped()
                    } else if !compact {
                        Spacer(minLength: 0)
                        if geometry.size.height > (composer.files.isEmpty && composer.text.count < 90 ? 376 : 476) {
                            welcome.padding(.bottom, 28)
                        }
                    }
                    SplitComposer(composer: composer, compact: compact)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height in
                            if height > 0 { onComposerHeight?(height) }
                        }
                        .padding(.horizontal, compact ? 6 : 22)
                        .padding(.top, composer.hasConversation ? 9 : 0)
                        .padding(.bottom, compact ? 4 : 20)
                    if !compact && !composer.hasConversation {
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .splitDropTarget(composer: composer, enabled: !compact || composer.presented)
                .overlay {
                    if composer.isDropTargeted && (!compact || composer.hasConversation) {
                        RoundedRectangle(cornerRadius: 22).stroke(composer.provider.accent, lineWidth: 2)
                            .padding(5).allowsHitTesting(false)
                    }
                }
            }
            .overlay(alignment: .leading) {
                if showHistory && narrow {
                    Color.black.opacity(0.10)
                        .onTapGesture { composer.showingHistory = false }
                    history(overlay: true)
                        .frame(width: min(265, geometry.size.width * 0.75))
                        .background(.regularMaterial)
                        .shadow(color: .black.opacity(0.12), radius: 11)
                        .transition(.move(edge: .leading))
                }
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: composer.showingHistory)
        .onAppear { composer.requestFocus() }
        .onChange(of: composer.provider) { query = "" }
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            let tint = composer.isTemporary ? Color.purple : composer.provider.accent
            Image(systemName: composer.isTemporary ? "eye.slash.fill" : "bubble.left.and.text.bubble.right")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 62, height: 62)
                .glassEffect(.regular.tint(tint.opacity(0.12)), in: .circle)
            Text(composer.isTemporary ? "Temporary Chat" : "Chat with " + composer.provider.cliName)
                .font(.system(size: 26, weight: .semibold))
            Text(composer.isTemporary ? "Thinspace won’t save this chat. The CLI or provider may keep it." :
                    "Ask a question or drop an image, PDF or text file.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }

    private var filteredHistory: [NativeChat] {
        composer.conversations.filter { item in
            item.provider == composer.provider && (query.isEmpty || item.title.localizedCaseInsensitiveContains(query))
        }
    }

    private func history(overlay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chats").font(.headline).padding(.leading, 14).padding(.top, 12)
            TextField("Search chats", text: $query).textFieldStyle(.roundedBorder).padding(.horizontal, 12)
            if filteredHistory.isEmpty {
                Text(query.isEmpty ? "No saved chats" : "No results").foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                Spacer()
            } else {
                List(filteredHistory) { item in
                    Button {
                        composer.open(item)
                        if overlay { composer.showingHistory = false }
                    } label: {
                        Text(item.title).lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(composer.generating)
                    .help(item.title)
                    .listRowBackground(item.id == composer.chat.id ? Color.accentColor.opacity(0.16) : Color.clear)
                    .contextMenu {
                        Button("Remove from History", role: .destructive) { removing = item }
                            .disabled(composer.generating)
                    }
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden)
            }
        }
        .background(.bar)
        .confirmationDialog("Remove this chat from Thinspace?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("Remove", role: .destructive) { composer.forget(item) }
        } message: { _ in
            Text("The CLI’s history and exported files will remain.")
        }
    }
}
