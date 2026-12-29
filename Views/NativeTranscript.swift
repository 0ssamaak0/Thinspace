import AppKit
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct NativeTranscript: View {
    let messages: [ChatMessage]
    let provider: LLMProvider
    let compact: Bool
    let isResponding: Bool
    let status: String

    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var scrollPhase = ScrollPhase.idle
    @State private var followsLatest = true
    @State private var previewURL: URL?

    private var statusText: String {
        let label = status.trimmingCharacters(in: .whitespacesAndNewlines)
        return isResponding && label.isEmpty ? "Responding…" : label
    }

    var body: some View {
        let label = statusText
        VStack(spacing: 0) {
            if messages.isEmpty {
                emptyState
            } else {
                transcript
            }
            if !label.isEmpty {
                responseStatus(label)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .quickLookPreview($previewURL)
        .onChange(of: messages.first?.id) {
            previewURL = nil
            scrollToLatest()
        }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: compact ? 15 : 23) {
                ForEach(messages) { message in
                    NativeTranscriptRow(message: message, provider: provider, compact: compact) { url in
                        previewURL = url
                    }
                }
            }
            .frame(maxWidth: 740)
            .padding(.horizontal, compact ? 14 : 32)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 12 : 24)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($scrollPosition)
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
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .background(.regularMaterial, in: .capsule)
                    .padding(12)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: compact ? 7 : 12) {
            Image(systemName: "terminal")
                .font(.system(size: compact ? 19 : 27, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(provider.cliName)
                .font(compact ? .headline : .title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func responseStatus(_ label: String) -> some View {
        HStack(spacing: 7) {
            if isResponding {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
            }
            Text(label)
                .lineLimit(1)
                .help(label)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: 740, alignment: .leading)
        .padding(.horizontal, compact ? 14 : 32)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
    }

    private func scrollToLatest() {
        followsLatest = true
        scrollPosition.scrollTo(edge: .bottom)
    }

    private func updateScroll(from previous: TranscriptViewport, to current: TranscriptViewport) {
        let changedExtent = previous.contentHeight != current.contentHeight ||
            previous.viewportHeight != current.viewportHeight
        let offsetChange = current.offset - previous.offset
        let userScrolling = scrollPhase == .tracking || scrollPhase == .interacting || scrollPhase == .decelerating

        // Content growth can move the bottom while the viewport stays still.
        // Only a move toward older content should disengage following.
        if offsetChange < -0.5 && (userScrolling || (!changedExtent && scrollPosition.isPositionedByUser)) {
            if current.remaining > 1 && followsLatest { followsLatest = false }
        } else if current.remaining <= 1 || (current.remaining <= 20 && offsetChange > 0) {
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

private struct NativeTranscriptRow: View {
    let message: ChatMessage
    let provider: LLMProvider
    let compact: Bool
    let preview: (URL) -> Void

    private var fromUser: Bool { message.role == .user }
    private var localFiles: [URL] {
        message.attachments.filter { url in
            let host = url.host ?? ""
            return url.isFileURL && (host.isEmpty || host == "localhost")
        }
    }

    var body: some View {
        VStack(alignment: fromUser ? .trailing : .leading, spacing: 5) {
            roleLabel.contextMenu {
                if !message.text.isEmpty { copyMessageButton }
            }

            VStack(alignment: .leading, spacing: 8) {
                if !message.text.isEmpty {
                    NativeMessageBody(text: message.text, markdown: !fromUser)
                        .equatable()
                        .environment(\.openURL, OpenURLAction(handler: openLink))
                }
                if !localFiles.isEmpty {
                    attachmentGrid
                }
            }
            .padding(.horizontal, fromUser ? 11 : 0)
            .padding(.vertical, fromUser ? 8 : 0)
            .background {
                if fromUser {
                    RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .quaternaryLabelColor))
                }
            }
        }
        .padding(fromUser ? .leading : .trailing, compact ? 20 : 74)
        .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
    }

    private var roleLabel: some View {
        Group {
            if message.isError {
                Label("Error", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else {
                Text(fromUser ? "You" : provider.cliName)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption.weight(.semibold))
    }

    @ViewBuilder private var attachmentGrid: some View {
        if fromUser {
            let maxTileWidth: CGFloat = compact ? 142 : 176
            let columns = [GridItem(.adaptive(minimum: compact ? 106 : 132, maximum: maxTileWidth), spacing: 8)]
            let maxWidth = CGFloat(localFiles.count) * (maxTileWidth + 8) - 8
            LazyVGrid(columns: columns, alignment: .trailing, spacing: 8) {
                attachments
            }
            .frame(maxWidth: maxWidth)
        } else {
            VStack(alignment: .leading, spacing: 8) { attachments }
                .frame(maxWidth: compact ? 314 : 418, alignment: .leading)
        }
    }

    private var attachments: some View {
        ForEach(localFiles.indices, id: \.self) { index in
            let url = localFiles[index]
            TranscriptAttachment(url: url, compact: compact, generated: !fromUser) { preview(url) }
        }
    }

    private var copyMessageButton: some View {
        Button("Copy Message", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.text, forType: .string)
        }
    }

    private func openLink(_ url: URL) -> OpenURLAction.Result {
        if let match = localFiles.first(where: { file in
            if url.isFileURL { return file.standardizedFileURL == url.standardizedFileURL }
            return url.scheme == nil && url.host == nil && url.path == file.lastPathComponent
        }) {
            preview(match)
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
    @State private var thumbnail: CGImage?
    @State private var saveFailed = false

    private var isImage: Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) && type != .svg
    }

    var body: some View {
        VStack(spacing: 5) {
            if isImage {
                Button(action: preview) { imagePreview }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Preview " + url.lastPathComponent)
            }
            HStack(spacing: 7) {
                Button(action: preview) {
                    HStack(spacing: 6) {
                        Image(systemName: isImage ? "photo" : "doc")
                            .foregroundStyle(.secondary)
                        Text(url.lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .font(generated ? .callout.weight(.medium) : .caption)
                    .frame(maxWidth: .infinity, minHeight: generated ? 26 : 15, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Quick Look")
                .help(url.lastPathComponent)
                if generated {
                    Button(action: saveCopy) {
                        Image(systemName: "arrow.down.to.line")
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Save a Copy of " + url.lastPathComponent)
                    .help("Save a Copy…")
                }
            }
            .padding(.horizontal, generated ? 4 : 0)
        }
        .padding(7)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary).allowsHitTesting(false)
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
        .task(id: url) { await loadThumbnail() }
    }

    private func saveCopy() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.canCreateDirectories = true
        if let type = UTType(filenameExtension: url.pathExtension) { panel.allowedContentTypes = [type] }
        let source = url
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let target = panel.url else { return }
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try NativeArtifacts.export(source, to: target)
                    }.value
                } catch { saveFailed = true }
            }
        }
        if let host = NSApp.keyWindow {
            panel.beginSheetModal(for: host, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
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
        thumbnail = nil
        guard isImage else { return }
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
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}
