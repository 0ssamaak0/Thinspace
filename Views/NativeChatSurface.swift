import SwiftUI

struct NativeChatSurface: View {
    let composer: NativeComposer
    var compact = false
    @State private var historyQuery = ""
    @FocusState private var historyFocused: Bool
    var onComposerHeight: ((CGFloat) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < 658
            let showHistory = !compact && composer.showingHistory && !composer.isTemporary
            let sidebarWidth = showHistory && !narrow ? min(282, max(224, geometry.size.width * 0.285)) : 0
            let contentWidth = geometry.size.width - sidebarWidth
            let inset: CGFloat = compact ? 6 : max(14, 22 - max(0, 480 - contentWidth) / 10)
            HStack(spacing: 0) {
                if showHistory && !narrow {
                    NativeChatHistory(composer: composer, overlay: false, query: $historyQuery, searching: $historyFocused)
                        .frame(width: sidebarWidth)
                    Divider()
                }
                VStack(spacing: 0) {
                    if composer.hasConversation {
                        if compact {
                            providerHeading(size: 18, font: .headline)
                                .padding(.horizontal, 60)
                                .frame(height: 44).padding(.top, 4)
                        }
                        NativeTranscript(chat: composer.chat, workspace: composer.fileWorkspace,
                                         presented: compact == composer.presented,
                                         provider: composer.provider, compact: compact,
                                         isResponding: composer.generating, status: composer.status,
                                         onEdit: { composer.beginEditing($0) })
                            .id(composer.chat.id)
                            .clipped()
                    } else if !compact {
                        Spacer(minLength: 0)
                        welcome
                            .padding(.horizontal, inset)
                    }
                    SplitComposer(composer: composer, compact: compact, availableHeight: geometry.size.height)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height in
                            if height > 0 { onComposerHeight?(height) }
                        }
                        .padding(.horizontal, inset)
                        .padding(.top, composer.hasConversation ? 9 : 0)
                        .padding(.bottom, 4)
                    if !compact {
                        if !composer.hasConversation { Spacer(minLength: 0) }
                        NativeUsageFooter(composer: composer)
                            .padding(.bottom, 6)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .accessibilityHidden(showHistory && narrow)
                .disabled(showHistory && narrow)
                .splitDropTarget(composer: composer, enabled: !(showHistory && narrow) && (!compact || composer.presented))
                .overlay {
                    if composer.isDropTargeted && (!compact || composer.hasConversation) {
                        RoundedRectangle(cornerRadius: 22)
                            .stroke(composer.isTemporary ? PrivateChatStyle.accent : composer.provider.surfaceTint, lineWidth: 2)
                            .padding(5).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
            .overlay(alignment: .leading) {
                if showHistory && narrow {
                    Color.black.opacity(0.16)
                        .onTapGesture {
                            composer.showingHistory = false
                            composer.requestFocus()
                        }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .leading) {
                if showHistory && narrow {
                    NativeChatHistory(composer: composer, overlay: true, query: $historyQuery, searching: $historyFocused)
                        .frame(width: min(282, geometry.size.width * 0.79))
                        .background(.regularMaterial)
                        .shadow(color: .black.opacity(0.14), radius: 12, x: 4)
                        .transition(.move(edge: .leading))
                }
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: composer.showingHistory)
        .onChange(of: composer.showingHistory) { _, visible in
            if !visible { historyQuery = "" }
        }
        .onChange(of: composer.isTemporary) { _, temporary in
            if temporary { historyQuery = "" }
        }
        .onAppear { if !composer.focusHistorySearch { composer.requestFocus() } }
    }

    private func providerHeading(size: CGFloat, font: Font) -> some View {
        HStack(spacing: size * 0.32) {
            ProviderMark(provider: composer.provider, size: size)
                .accessibilityHidden(true)
            Text(composer.provider.nativeName)
                .font(font)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var welcome: some View {
        // Fit the space left by the editor, including attachments and availability messages.
        ViewThatFits(in: .vertical) {
            VStack(spacing: 10) {
                providerHeading(size: 38, font: .largeTitle.weight(.semibold))
                welcomeHint
            }
            .padding(.bottom, 24)
            if composer.isTemporary {
                welcomeHint.padding(.bottom, 12)
            } else {
                providerHeading(size: 24, font: .title2.weight(.semibold))
                    .padding(.bottom, 16)
            }
            Color.clear.frame(height: 0)
        }
        .font(.body)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var welcomeHint: some View {
        if composer.isTemporary {
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "eye.slash.fill")
                        .foregroundStyle(PrivateChatStyle.accent)
                        .accessibilityLabel("Temporary Chat")
                    Text("Thinspace won’t save this chat.")
                }
                Text("The CLI or provider may keep a copy.")
            }
            .accessibilityElement(children: .combine)
        } else {
            Text("Drop an image, PDF or text file here.")
        }
    }
}
