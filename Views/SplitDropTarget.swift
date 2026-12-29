import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// The host is the drag destination behind the transcript, the controls
    /// and the transparent gaps between them. It never overlays the editor.
    @MainActor func splitDropTarget(composer: NativeComposer, enabled: Bool) -> some View {
        SplitDropSurface(content: self, composer: composer, enabled: enabled)
    }
}

private struct SplitDropSurface<Content: View>: NSViewRepresentable {
    let content: Content
    let composer: NativeComposer
    let enabled: Bool

    func makeNSView(context: Context) -> Host {
        let host = Host(rootView: content)
        host.sizingOptions = []
        host.registerForDraggedTypes(SplitDropPart.attachmentTypes + [.string])
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.composer = composer
        host.enabled = enabled
        host.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Host: NSHostingView<Content> {
        weak var composer: NativeComposer?
        var enabled = false
        private let drop = SplitDropTarget()

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            drop.begin(sender, composer: composer, enabled: enabled)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            drop.update(sender, composer: composer, enabled: enabled)
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            !drop.operation(sender, composer: composer, enabled: enabled).isEmpty
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            drop.perform(sender, composer: composer, enabled: enabled)
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { drop.end(composer) }
        override func draggingEnded(_ sender: NSDraggingInfo) { drop.end(composer) }
    }
}

/// A drag stays bound to the draft that accepted it. The editor and its
/// surrounding AppKit view both use this state machine and pasteboard decoder.
@MainActor
final class SplitDropTarget {
    private var revision: Int?
    var active: Bool { revision != nil }

    func begin(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool) -> NSDragOperation {
        guard enabled, let composer,
              sender.draggingPasteboard.availableType(from: SplitDropPart.attachmentTypes + [.string]) != nil else {
            return []
        }
        revision = composer.draftRevision
        return update(sender, composer: composer, enabled: enabled)
    }

    func operation(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool) -> NSDragOperation {
        guard enabled, let composer, revision == composer.draftRevision else { return [] }
        let allowed = sender.draggingSourceOperationMask
        if allowed.contains(.copy) { return .copy }
        return allowed.contains(.link) ? .link : []
    }

    func update(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool) -> NSDragOperation {
        let op = operation(sender, composer: composer, enabled: enabled)
        if composer?.isDropTargeted != !op.isEmpty { composer?.isDropTargeted = !op.isEmpty }
        return op
    }

    func perform(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool,
                 editor: SplitDraftEditor.Editor? = nil) -> Bool {
        defer { end(composer) }
        guard !operation(sender, composer: composer, enabled: enabled).isEmpty, let composer else { return false }
        return SplitDropPart.insert(from: sender.draggingPasteboard, to: composer, editor: editor)
    }

    func end(_ composer: NativeComposer?) {
        guard active else { return }
        revision = nil
        composer?.isDropTargeted = false
    }
}

/// One representation per dragged item. In particular, Finder supplies a file
/// reference, a display name and sometimes an image preview for the same file.
enum SplitDropPart: Sendable {
    case file(URL)
    case text(String)
    case image(Data)
    case pdf(Data)

    static let attachmentTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .URL, .pdf, .png, NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier), NSPasteboard.PasteboardType(UTType.webP.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier), .tiff
    ]

    static func decode(_ bytes: Data, type: UTType) -> Self? {
        if type.conforms(to: .url) {
            guard let url = URL(dataRepresentation: bytes, relativeTo: nil) else { return nil }
            if url.isFileURL { return .file((url as NSURL).filePathURL ?? url) }
            guard ["https", "http"].contains(url.scheme?.lowercased()) else { return nil }
            return .text(url.absoluteString)
        }
        if type == .pdf { return .pdf(bytes) }
        if type.conforms(to: .image) {
            if [.png, .jpeg, .gif, .webP].contains(type) { return .image(bytes) }
            // Bound the conversion of a TIFF or HEIC representation just as
            // the native client bounds its image input.
            guard bytes.count <= 64 * 1024 * 1024,
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2048
                  ] as CFDictionary),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
            return .image(png)
        }
        if type.conforms(to: .plainText),
           let text = String(data: bytes, encoding: .utf8) {
            return .text(text)
        }
        return nil
    }

    private static func read(_ item: NSPasteboardItem) -> Self? {
        // Prefer a local path, then the actual PDF or picture, and only
        // then the source link sometimes supplied by a browser.
        var link: Self?
        for kind in attachmentTypes + [.string] where item.types.contains(kind) {
            if kind == .string, let link { return link }
            guard let type = UTType(kind.rawValue), let data = item.data(forType: kind),
                  let part = decode(data, type: type) else { continue }
            if case .text = part, kind == .URL { link = part; continue }
            return part
        }
        return link
    }

    @MainActor @discardableResult
    static func insert(from board: NSPasteboard, to composer: NativeComposer,
                       editor: SplitDraftEditor.Editor? = nil) -> Bool {
        let initialCount = composer.files.count
        let current = editor ?? (NSApp?.keyWindow?.firstResponder as? SplitDraftEditor.Editor)
        let target = current.flatMap { $0.composer === composer && $0.isEditable && $0.string == composer.text ? $0 : nil }
        let selection = target?.selectedRange() ?? composer.selection
        let range = Range(selection, in: composer.text)
        var remaining = AgentInput.maxText - composer.text.count
        if let range { remaining += composer.text[range].count }
        if let quote = composer.quote { remaining -= quote.count + 2 }
        var text = ""
        var warning: String?
        // Materialize only one pasteboard payload at a time, in drag order.
        // Keep the first rejection even when later items attach successfully.
        for item in board.pasteboardItems ?? [] {
            switch autoreleasepool(invoking: { read(item) }) {
            case .file(let url): composer.addFiles([url])
            case .text(let value):
                guard !value.isEmpty else { continue }
                let count = value.count + (text.isEmpty ? 0 : 1)
                guard count <= remaining else {
                    warning = warning ?? "The dropped text is too long."
                    continue
                }
                remaining -= count
                if !text.isEmpty { text += "\n" }
                text += value
                continue
            case .image(let data): composer.pasteImage(data)
            case .pdf(let data): composer.pastePDF(data)
            case nil:
                warning = warning ?? "Some items couldn’t be read. Use + to select local files."
                continue
            }
            warning = warning ?? composer.error
        }
        if let warning { composer.error = warning }
        var inserted = composer.files.count > initialCount
        if !text.isEmpty {
            if let target {
                target.breakUndoCoalescing()
                target.insertText(text, replacementRange: selection)
                target.breakUndoCoalescing()
                inserted = true
            } else if let range {
                let caret = selection.location + text.utf16.count
                composer.text.replaceSubrange(range, with: text)
                composer.selection = NSRange(location: caret, length: 0)
                inserted = true
            }
            composer.requestFocus()
        }
        return inserted
    }
}
