import AppKit
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct NativeTranscript: View {
    let chat: NativeChat
    let workspace: NativeWorkspace
    let presented: Bool
    private var messages: [ChatMessage] { chat.messages }
    let provider: LLMProvider
    let compact: Bool
    let isResponding: Bool
    let status: String
    var onEdit: ((UUID) -> Void)? = nil

    @AppStorage(NativeTextSize.key) private var bodyPoints = NativeTextSize.defaultSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var points: CGFloat { CGFloat(NativeTextSize.clamped(bodyPoints)) }
    private var turnSpacing: CGFloat { compact ? points : points + 8 }
    @State private var cache = NativeReplyCache()
    @State private var parser = NativeMarkdownParser()
    @State private var selection = ReplySelection()
    @State private var demos = NativeDemoSession()
    @State private var previewURL: URL?

    private var statusText: String {
        let label = status.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isResponding else { return label }
        // The growing answer already signals progress. Keep tool activity visible.
        if label.isEmpty || label == "Responding…" || label == "Replying…" {
            if let reply = messages.last, reply.role == .assistant,
               !reply.attachments.isEmpty || reply.text.contains(where: { !$0.isWhitespace }) {
                return ""
            }
            return "Responding…"
        }
        return label
    }

    var body: some View {
        Group {
            if messages.isEmpty && statusText.isEmpty {
                emptyState
            } else {
                transcript
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(demos)
        .quickLookPreview($previewURL)
        .onDisappear { demos.close() }
        .onChange(of: presented) { if !presented { demos.close() } }
        .onChange(of: messages.first?.id) { previewURL = nil }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(cache.items(for: messages, responding: isResponding)) { item in
                    row(item.message, block: item.block, first: item.first,
                        last: item.last, streaming: item.streaming)
                }
                let label = statusText
                if !label.isEmpty {
                    responseStatus(label)
                }
            }
            .frame(maxWidth: 740)
            .padding(.horizontal, compact ? 14 : 32)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 12 : 24)
            // Keep the mouse responder alive when the row where a drag
            // began scrolls out of the lazy stack. Include both margins.
            .overlay {
                ReplySelectionSurface(selection: selection, cache: cache, parser: parser)
                    .accessibilityHidden(true)
            }
        }
        .modifier(TranscriptScrolling(firstID: messages.first?.id, compact: compact, selection: selection))
    }

    private func row(_ message: ChatMessage, block: NativeReplyBlock?, first: Bool,
                     last: Bool, streaming: Bool) -> some View {
        // Only the header needs the entire reply for Copy. A reused section
        // should not keep an older snapshot of a growing answer alive.
        var rowMessage = message
        if !first { rowMessage.text = "" }
        rowMessage.documents = nil
        return NativeTranscriptRow(
            message: rowMessage, block: block, parser: parser, selection: selection, first: first, last: last,
            streaming: streaming, points: points,
            workspace: workspace, chatID: chat.id, provider: provider,
            compact: compact, onEdit: message.role == .user ? onEdit : nil,
            editDisabled: message.role == .user && isResponding,
            preview: { [preview = $previewURL] in preview.wrappedValue = $0 }
        )
        .equatable()
        .padding(.top, first ? (message.id == messages.first?.id ? 0 : turnSpacing) : points * 0.75)
    }

    private var emptyState: some View {
        VStack(spacing: compact ? 7 : 12) {
            ProviderMark(provider: provider, size: compact ? 22 : 32)
                .accessibilityHidden(true)
            Text(provider.nativeName)
                .font(compact ? .headline : .title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func responseStatus(_ label: String) -> some View {
        HStack(spacing: 6) {
            if isResponding {
                ProviderMark(provider: provider, size: max(16, points))
                    .accessibilityHidden(true)
            }
            Text(label)
                .lineLimit(1)
                .help(label)
            if isResponding && !reduceMotion {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .tint(provider.surfaceTint)
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: max(13, points * 0.76), weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.top, messages.isEmpty ? 0 : turnSpacing)
    }
}

// Keep scroll updates local so changing the jump button does not rebuild the item list.
private struct TranscriptScrolling: ViewModifier {
    let firstID: UUID?
    let compact: Bool
    let selection: ReplySelection
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var scrollPhase = ScrollPhase.idle
    @State private var followsLatest = true

    func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollPosition($scrollPosition)
            .onChange(of: firstID) { scrollToLatest() }
            .onScrollGeometryChange(for: TranscriptViewport.self) {
                TranscriptViewport($0)
            } action: { previous, current in
                updateScroll(from: previous, to: current)
            }
            .onScrollPhaseChange { _, phase in
                scrollPhase = phase
                if phase == .idle && followsLatest && scrollPosition.isPositionedByUser {
                    scrollPosition.scrollTo(edge: .bottom)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsLatest {
                    Button("Jump to Latest", systemImage: "arrow.down", action: scrollToLatest)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .help("Jump to Latest")
                        .padding(.trailing, compact ? 14 : 32)
                        .padding(.bottom, 12)
                }
            }
    }

    private func scrollToLatest() {
        followsLatest = true
        scrollPosition.scrollTo(edge: .bottom)
    }

    private func updateScroll(from previous: TranscriptViewport, to current: TranscriptViewport) {
        let changedExtent = previous.contentHeight != current.contentHeight ||
            previous.viewportHeight != current.viewportHeight
        let offsetChange = current.offset - previous.offset
        // AppKit selection autoscroll leaves SwiftUI's scroll phase idle.
        let userScrolling = scrollPhase == .tracking || scrollPhase == .interacting ||
            scrollPhase == .decelerating || selection.range != nil

        // Content growth can move the bottom while the viewport stays still.
        // Only a move toward older content should disengage following.
        if offsetChange < -0.5 && (userScrolling || (!changedExtent && scrollPosition.isPositionedByUser)) {
            if current.remaining > 1 && followsLatest {
                followsLatest = false
                // Release the sticky bottom anchor before the next token.
                if selection.range != nil, scrollPosition.edge == .bottom {
                    scrollPosition.scrollTo(y: current.offset)
                }
            }
        } else if current.remaining <= 1 ||
                    (current.remaining <= 20 && offsetChange > 0 && (userScrolling || !changedExtent)) {
            if !followsLatest { followsLatest = true }
        } else if changedExtent && followsLatest && !userScrolling {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }
}

private struct TranscriptViewport: Equatable {
    let offset: CGFloat
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    let remaining: CGFloat

    init(_ geometry: ScrollGeometry) {
        offset = geometry.contentOffset.y
        contentHeight = geometry.contentSize.height
        viewportHeight = geometry.containerSize.height
        remaining = max(0, contentHeight + geometry.contentInsets.bottom - offset - viewportHeight)
    }
}

private struct NativeTranscriptRow: View, Equatable {
    let message: ChatMessage
    let block: NativeReplyBlock?
    let parser: NativeMarkdownParser
    let selection: ReplySelection
    let first: Bool
    let last: Bool
    let streaming: Bool
    let points: CGFloat
    let workspace: NativeWorkspace
    let chatID: UUID
    let provider: LLMProvider
    let compact: Bool
    let onEdit: ((UUID) -> Void)?
    let editDisabled: Bool
    let preview: (URL) -> Void

    @Environment(NativeDemoSession.self) private var demos
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    // Do not re-create all the link, selection and layout machinery for
    // earlier sections merely because a different part of this answer grew.
    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.message.id == rhs.message.id, lhs.points == rhs.points, lhs.block == rhs.block,
              lhs.selection === rhs.selection,
              lhs.first == rhs.first, lhs.last == rhs.last, lhs.streaming == rhs.streaming,
              lhs.editDisabled == rhs.editDisabled, (lhs.onEdit == nil) == (rhs.onEdit == nil),
              lhs.compact == rhs.compact, lhs.provider == rhs.provider else { return false }
        return lhs.message == rhs.message
    }

    private var fromUser: Bool { message.role == .user }
    private var localFiles: [URL] {
        message.attachments.filter { url in
            let host = url.host ?? ""
            return url.isFileURL && (host.isEmpty || host == "localhost")
        }
    }

    var body: some View {
        VStack(alignment: fromUser ? .trailing : .leading, spacing: 5) {
            if first {
                HStack(spacing: 2) {
                    if !fromUser { roleLabel.padding(.trailing, 3) }
                    if !message.text.isEmpty, !streaming {
                        TranscriptCopyButton(label: fromUser ? "Copy Your Message" : "Copy Message", iconOnly: true) {
                            TranscriptCopyButton.copy(message.text)
                        }
                    }
                    if let onEdit {
                        Button { onEdit(message.id) } label: {
                            Image(systemName: "pencil")
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit Message")
                        .help(editDisabled ? "Editing is available when the reply finishes" : "Edit Message")
                        .disabled(editDisabled)
                    }
                    if fromUser { roleLabel.padding(.leading, 3) }
                }
                // Keep the first line still when Copy appears after streaming.
                .frame(minHeight: 24)
                .font(.system(size: max(13, points * 0.76), weight: .medium))
                .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                .contextMenu { messageActions }
            }
            VStack(alignment: fromUser ? .trailing : .leading, spacing: 12) {
                if fromUser, !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .font(.system(size: points))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let block {
                    if !streaming, let html = block.htmlDocument {
                        NativeHTMLCard(item: NativeDemo(html: html, message: message.id, offset: block.id),
                                       compact: compact, points: points)
                    } else {
                        NativeMessageBody(message: message.id, selection: selection, block: block, parser: parser, points: points,
                                          streaming: streaming && (last || block.fence?.artifactName != nil))
                            .equatable()
                            .environment(\.openURL, OpenURLAction(handler: openLink))
                    }
                }
                if last, !message.attachments.isEmpty {
                    let files = localFiles
                    if !files.isEmpty { attachmentGrid(files) }
                }
            }
            .padding(.horizontal, fromUser ? 11 : 0)
            .padding(.vertical, fromUser ? 8 : 0)
            .background {
                if fromUser {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(provider.surfaceTint.opacity(0.10))
                        .overlay {
                            if contrast == .increased {
                                RoundedRectangle(cornerRadius: 14)
                                    .strokeBorder(.primary.opacity(0.5))
                            }
                        }
                        .contextMenu { messageActions }
                }
            }
        }
        .padding(.leading, fromUser ? (compact ? 20 : 74) : 0)
        .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
    }

    private var roleLabel: some View {
        Group {
            if message.isError {
                Label("Error", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.red)
            } else if fromUser {
                Text("You")
                    .fontWeight(.semibold)
            } else {
                HStack(spacing: 6) {
                    ProviderMark(provider: provider, size: max(16, points))
                        .accessibilityHidden(true)
                    Text(provider.nativeName)
                        .fontWeight(.semibold)
                        .foregroundStyle(contrast == .increased ? .primary : provider.labelColor(in: scheme))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func attachmentGrid(_ files: [URL]) -> some View {
        if fromUser {
            let maxTileWidth: CGFloat = compact ? 142 : 176
            let columns = [GridItem(.adaptive(minimum: compact ? 106 : 132, maximum: maxTileWidth), spacing: 8)]
            let maxWidth = CGFloat(files.count) * (maxTileWidth + 8) - 8
            LazyVGrid(columns: columns, alignment: .trailing, spacing: 8) {
                attachments(files)
            }
            .frame(maxWidth: maxWidth)
        } else {
            VStack(alignment: .leading, spacing: 10) { attachments(files) }
        }
    }

    private func attachments(_ files: [URL]) -> some View {
        ForEach(files.indices, id: \.self) { index in
            let url = files[index]
            if !fromUser, url.pathExtension.lowercased() == "html" {
                NativeHTMLCard(item: NativeDemo(file: url, workspace: workspace, chatID: message.artifactChatID ?? chatID),
                               compact: compact, points: points, quickLook: { preview(url) })
            } else {
                TranscriptAttachment(url: url, compact: compact, generated: !fromUser) { preview(url) }
                    .frame(maxWidth: fromUser ? .infinity : (compact ? 314 : 418), alignment: .leading)
            }
        }
    }

    @ViewBuilder private var messageActions: some View {
        if !message.text.isEmpty {
            Button("Copy Message", systemImage: "doc.on.doc") {
                TranscriptCopyButton.copy(message.text)
            }
        }
        if let onEdit {
            Button("Edit Message", systemImage: "pencil") { onEdit(message.id) }
                .disabled(editDisabled)
        }
    }

    private func openLink(_ url: URL) -> OpenURLAction.Result {
        if let match = localFiles.first(where: { file in
            if url.isFileURL { return file.standardizedFileURL == url.standardizedFileURL }
            return url.scheme == nil && url.host == nil && url.path == file.lastPathComponent
        }) {
            if !fromUser, match.pathExtension.lowercased() == "html" {
                demos.open(NativeDemo(file: match, workspace: workspace, chatID: message.artifactChatID ?? chatID), tab: .source)
            } else {
                preview(match)
            }
            return .handled
        }
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false else { return .discarded }
        return .systemAction
    }
}

private struct TranscriptAttachment: View {
    let url: URL
    let compact: Bool
    let generated: Bool
    let preview: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var thumbnail: CGImage?
    @State private var saveFailed = false

    private var isImage: Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) && type != .svg
    }

    var body: some View {
        let showsImage = isImage
        let previewTitle = "Quick Look — " + url.lastPathComponent
        VStack(spacing: 5) {
            if showsImage {
                Button(action: preview) { imagePreview }
                    .buttonStyle(.plain)
                    // The filename provides the same action for keyboard and VoiceOver.
                    .focusable(false)
                    .accessibilityHidden(true)
                    .help(previewTitle)
                    .task(id: url) { await loadThumbnail() }
                    .onDisappear { thumbnail = nil }
            }
            HStack(spacing: 7) {
                Button(action: preview) {
                    HStack(spacing: 6) {
                        if !showsImage {
                            Image(systemName: "doc")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(verbatim: url.lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .font(generated ? .callout.weight(.medium) : .caption)
                    .frame(maxWidth: .infinity, minHeight: generated ? 26 : 20, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: previewTitle))
                .help(previewTitle)
                if generated {
                    Button(action: saveCopy) {
                        Image(systemName: "arrow.down.to.line")
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .fixedSize()
                    .accessibilityLabel("Save a Copy of " + url.lastPathComponent)
                    .help("Save a Copy…")
                }
            }
            .padding(.horizontal, generated ? 4 : 0)
        }
        .padding(7)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(contrast == .increased ? .secondary : .quaternary)
                .allowsHitTesting(false)
        }
        .onDrag { NSItemProvider(object: url as NSURL) }
        .contextMenu {
            Button("Quick Look", systemImage: "eye", action: preview)
            Button("Save a Copy…", systemImage: "arrow.down.to.line", action: saveCopy)
            Button("Show in Finder", systemImage: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Button("Copy File", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([url as NSURL])
            }
        }
        .alert("Couldn’t save a copy", isPresented: $saveFailed) {
            Button("OK") {}
        } message: { Text("Check that the original file is available and the destination is writable.") }
    }

    private func saveCopy() {
        let source = url
        TranscriptExport.save(name: source.lastPathComponent, write: { destination in
            try NativeArtifacts.export(source, to: destination)
        }, failure: { saveFailed = true })
    }

    private var imagePreview: some View {
        ZStack {
            Rectangle().fill(.quaternary.opacity(0.55))
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "photo")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(height: generated ? (compact ? 193 : 266) : (compact ? 67 : 94))
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityHidden(true)
    }

    private func loadThumbnail() async {
        guard !Task.isCancelled else { return }
        thumbnail = nil
        let file = url
        let dimension = generated ? 850 : 360
        let decode = Task.detached(priority: .utility) { Self.downsample(file, size: dimension) }
        let image = await withTaskCancellationHandler {
            await decode.value
        } onCancel: {
            decode.cancel()
        }
        if !Task.isCancelled { thumbnail = image }
    }

    private nonisolated static func downsample(_ url: URL, size: Int) -> CGImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              !Task.isCancelled
        else { return nil }
        let options = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}
