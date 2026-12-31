import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Only one demo can run in a transcript. Reading the source and running it are
/// separate actions. Closing or switching chats also cancels pending file reads.
@MainActor @Observable
final class NativeDemoSession {
    enum Tab { case preview, source }

    let preview = NativeHTMLPreview()
    private(set) var activeID: NativeDemo.ID?
    private(set) var source: String?
    private(set) var error: String?
    private(set) var tab = Tab.source
    @ObservationIgnored private var reading: Task<Void, Never>?

    func open(_ item: NativeDemo, tab: Tab) {
        if activeID == item.id, reading != nil {
            self.tab = tab
            return
        }
        if activeID == item.id, let source {
            self.tab = tab
            // WebKit preparation is asynchronous. Switching back to Preview
            // during that work should leave the existing load in progress.
            if tab == .preview, preview.webView == nil, preview.state != .loading {
                preview.load(source)
            }
            return
        }
        close()
        activeID = item.id
        self.tab = tab
        reading = Task(priority: .userInitiated) { [weak self] in
            let result = await Self.read(item)
            guard let self, !Task.isCancelled, self.activeID == item.id else { return }
            self.reading = nil
            switch result {
            case .success(let html):
                self.source = html
                if self.tab == .preview { self.preview.load(html) }
            case .failure(let failure):
                self.error = failure.localizedDescription
            }
        }
    }

    // Keep file work off the main actor while inheriting cancellation from close().
    @concurrent private static func read(_ item: NativeDemo) async -> Result<String, Error> {
        Result {
            try Task.checkCancellation()
            return try item.source()
        }
    }

    func close() {
        reading?.cancel()
        reading = nil
        preview.close()
        activeID = nil
        source = nil
        error = nil
    }
}

struct NativeHTMLCard: View {
    let item: NativeDemo
    let compact: Bool
    let points: CGFloat
    var quickLook: (() -> Void)?

    @Environment(NativeDemoSession.self) private var session
    @State private var expanded = false
    @State private var saveFailed = false

    private var active: Bool { session.activeID == item.id }

    var body: some View {
        VStack(spacing: 0) {
            toolbar(inSheet: false)
            if active && !expanded {
                Divider()
                if session.error == nil {
                    panel.frame(height: compact ? 270 : 310)
                } else {
                    panel.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 13))
        .clipShape(.rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(.quaternary).allowsHitTesting(false)
        }
        .onChange(of: active) { if !active { expanded = false } }
        .sheet(isPresented: $expanded) {
            VStack(spacing: 0) {
                toolbar(inSheet: true)
                Divider()
                panel
            }
            .frame(minWidth: 520, idealWidth: 920, maxWidth: .infinity,
                   minHeight: 360, idealHeight: 650, maxHeight: .infinity)
            .presentationSizing(.fitted)
        }
    }

    private func toolbar(inSheet: Bool) -> some View {
        let small = compact && !inSheet
        return HStack(spacing: small ? 6 : 8) {
            title
                .frame(maxWidth: .infinity, alignment: .leading)
            if active {
                if session.source != nil {
                    if session.tab == .source, session.preview.state == .idle {
                        runButton
                    } else {
                        Picker("Demo view", selection: Binding(get: { session.tab }, set: { session.open(item, tab: $0) })) {
                            Text("Preview").tag(NativeDemoSession.Tab.preview)
                            Text("Source").tag(NativeDemoSession.Tab.source)
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                saveButton
                if inSheet {
                    Button("Done") { expanded = false }.keyboardShortcut(.cancelAction)
                } else {
                    toolButton("Expand Demo", symbol: "arrow.up.left.and.arrow.down.right") { expanded = true }
                        .disabled(session.source == nil)
                    toolButton("Close Demo", symbol: "xmark", action: session.close)
                }
            } else {
                runButton
                toolButton("View Source Without Running", symbol: "chevron.left.forwardslash.chevron.right") {
                    session.open(item, tab: .source)
                }
                saveButton
            }
        }
        .font(.body)
        .controlSize(small ? .small : .regular)
        .padding(.horizontal, small ? 10 : 14)
        .frame(minHeight: inSheet ? 52 : 44)
        // Present export errors on whichever surface is visible when writing finishes.
        .alert("Couldn’t save a copy", isPresented: Binding(
            get: { saveFailed && expanded == inSheet },
            set: { saveFailed = $0 }
        )) {
            Button("OK") {}
        } message: { Text("Check that the original file is available and the destination is writable.") }
    }

    private var title: some View {
        let label = Text(verbatim: item.name)
            .font(.system(size: min(15, max(13, points * 0.88)), weight: .medium))
            .lineLimit(1).truncationMode(.middle)
            .help(item.name)
        return Group {
            if case .file(let file) = item.id {
                label.onDrag { NSItemProvider(object: file as NSURL) }
                    .contextMenu {
                        if let quickLook { Button("Quick Look", systemImage: "eye", action: quickLook) }
                        Button("Save a Copy…", systemImage: "arrow.down.to.line", action: saveCopy)
                        Button("Show in Finder", systemImage: "magnifyingglass") {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        }
                        Button("Copy File", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([file as NSURL])
                        }
                    }
            } else {
                label
            }
        }
    }

    private var runButton: some View {
        Button("Run Demo", systemImage: "play.fill") { session.open(item, tab: .preview) }
            .fixedSize()
            .help("Run the demo in an isolated offline preview")
    }

    private var saveButton: some View {
        toolButton("Save a Copy…", symbol: "arrow.down.to.line", action: saveCopy)
    }

    private func toolButton(_ label: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    @ViewBuilder private var panel: some View {
        if let message = session.error {
            DemoError(message: message) { session.open(item, tab: session.tab) }
        } else if let source = session.source {
            // Keep the live page attached while inspecting its source. Removing
            // and reinserting a WebKit surface can leave it blank until input.
            ZStack {
                DemoSurface(preview: session.preview) { session.open(item, tab: .preview) }
                    .opacity(session.tab == .preview ? 1 : 0)
                    .allowsHitTesting(session.tab == .preview)
                    .accessibilityHidden(session.tab != .preview)
                if session.tab == .source {
                    VStack(spacing: 0) {
                        HStack {
                            Text("HTML").foregroundStyle(.secondary)
                            Spacer()
                            TranscriptCopyButton(label: "Copy HTML") { TranscriptCopyButton.copy(source) }
                        }
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 15).frame(height: 37)
                        DemoSource(source: source, points: points * 0.882)
                            .id(item.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        } else {
            ProgressView("Opening HTML…").controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func saveCopy() {
        let demo = item
        TranscriptExport.save(name: demo.name, write: { destination in
            try demo.export(to: destination)
        }, failure: { saveFailed = true })
    }
}

/// Let AppKit lay out the visible lines instead of measuring an entire page of
/// source to size a SwiftUI scroll view. A source view lives for one demo only.
private struct DemoSource: NSViewRepresentable {
    let source: String
    let points: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.drawsBackground = false
        editor.isRichText = false
        editor.isEditable = false
        editor.isSelectable = true
        editor.allowsUndo = false
        editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 10, height: 6)
        editor.textColor = .labelColor
        editor.font = .monospacedSystemFont(ofSize: points, weight: .regular)
        editor.string = source
        editor.setAccessibilityLabel("HTML source")
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        if editor.font?.pointSize != points {
            editor.font = .monospacedSystemFont(ofSize: points, weight: .regular)
        }
    }
}

private struct DemoError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(message).font(.body).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again", action: retry)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DemoSurface: View {
    @ObservedObject var preview: NativeHTMLPreview
    let retry: () -> Void

    var body: some View {
        ZStack {
            if let webView = preview.webView {
                HostedWebView(webView: webView).id(ObjectIdentifier(webView))
            }
            switch preview.state {
            case .idle: EmptyView()
            case .loading:
                ProgressView("Starting preview…").controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
            case .failed(let reason):
                DemoError(message: reason, retry: retry)
            case .ready: EmptyView()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Reparent the existing WebKit surface when expanding/collapsing. Do not
    // restart the demo, discard slider positions, or attach a second runtime.
    private struct HostedWebView: NSViewRepresentable {
        let webView: WKWebView

        func makeNSView(context: Context) -> NSView {
            let host = NSView()
            webView.removeFromSuperview()
            webView.frame = host.bounds
            webView.autoresizingMask = [.width, .height]
            host.addSubview(webView)
            return host
        }

        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}

@MainActor
enum TranscriptExport {
    static func save(name: String, write: @escaping @Sendable (URL) throws -> Void,
                     failure: @escaping () -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        if let type = UTType(filenameExtension: (name as NSString).pathExtension) {
            panel.allowedContentTypes = [type]
        }
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let target = panel.url else { return }
            Task(priority: .userInitiated) {
                do { try await performWrite(write, to: target) }
                catch { failure() }
            }
        }
        if let host = NSApp.keyWindow {
            panel.beginSheetModal(for: host, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    @concurrent private static func performWrite(_ write: @Sendable (URL) throws -> Void, to target: URL) async throws {
        try write(target)
    }
}
