import AppKit
import Observation

/// Shared by the launcher and the full native window. CLI conversations
/// are independent of any WebKit surface used to preview a generated demo.
@MainActor
@Observable
final class NativeComposer {
    static let providerKey = "nativeCLIProvider"
    let catalog: AgentCatalog
    private let store: NativeHistory
    private let defaults: UserDefaults
    private(set) var chat: NativeChat
    private(set) var conversations: [NativeChat] = []
    private(set) var isTemporary = false
    private(set) var generating = false
    private(set) var status = ""
    var showingHistory = false
    var focusHistorySearch = false
    var error: String?
    var text = ""
    var selection = NSRange(location: 0, length: 0)
    private(set) var files: [URL] = []
    private(set) var quote: String?
    var isDropTargeted = false
    var presented = false
    private(set) var focusRequest = 0
    private(set) var draftRevision = 0
    private(set) var pickerOpen = false
    @ObservationIgnored var onProviderChange: (() -> Void)?
    @ObservationIgnored var onReplyActivity: ((NativeReplyEvent) -> Void)?
    @ObservationIgnored var onDiscardChat: ((UUID) -> Void)?
    private var edit: Edit?
    var editingMessageID: UUID? { edit?.id }
    private var preferredModel: String?
    private var preferredEffort: String?
    @ObservationIgnored private var submission: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var drafts: [UUID: Draft] = [:]
    @ObservationIgnored private var edits: [UUID: Edit] = [:]
    @ObservationIgnored private var unsentChat: [LLMProvider: NativeChat] = [:]
    @ObservationIgnored private var lastChat: [LLMProvider: NativeChat] = [:]
    @ObservationIgnored private var suspendedChat: NativeChat?
    @ObservationIgnored private var temporaryWorkspace: NativeWorkspace?
    @ObservationIgnored private var pastedFiles = Set<URL>()

    private struct Draft {
        var text: String
        var files: [URL]
        var quote: String?
        var selection: NSRange

        var hasContent: Bool { !text.isEmpty || !files.isEmpty || quote != nil }

        func hasSameContent(as other: Draft?) -> Bool {
            guard let other else { return !hasContent }
            return text == other.text && files == other.files && quote == other.quote
        }
    }

    private struct Edit {
        let id: UUID
        let previousDraft: Draft
    }

    init(provider: LLMProvider? = nil, catalog: AgentCatalog? = nil, store: NativeHistory = NativeHistory(),
         defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.catalog = catalog ?? AgentCatalog()
        self.store = store
        let agent = provider ?? defaults.string(forKey: Self.providerKey).flatMap(LLMProvider.init(rawValue:)) ?? .chatgpt
        self.chat = NativeChat(provider: agent)
        restorePreferences()
    }

    var provider: LLMProvider { chat.provider }
    var info: AgentInfo { catalog[provider] }
    var model: AgentModel? {
        info.models.first { $0.id == preferredModel } ?? info.models.first(where: \.isDefault) ?? info.models.first
    }
    var effort: String? {
        guard let model else { return nil }
        if let preferredEffort, model.efforts.contains(preferredEffort) { return preferredEffort }
        return model.defaultEffort.flatMap { model.efforts.contains($0) ? $0 : nil } ?? model.efforts.first
    }
    var hasDraft: Bool { draft.hasContent }
    var hasConversation: Bool { generating || !chat.messages.isEmpty }
    var canSend: Bool {
        guard !generating, info.availability == .ready, info.executable != nil else { return false }
        return !files.isEmpty || quote != nil || text.contains { !$0.isWhitespace }
    }
    var message: String {
        [text, quote ?? ""].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    func activate(selecting requested: LLMProvider? = nil) {
        if let requested, requested != provider { switchProvider(requested) }
        else { refresh() }
        guard !started else { return }
        started = true
        Task { [weak self, store] in
            let saved = await store.load()
            guard let self else { return }
            let existing = Set(self.conversations.map(\.id))
            self.conversations += saved.filter { !existing.contains($0.id) }
        }
    }

    func setPickerOpen(_ open: Bool) { pickerOpen = open }
    func requestFocus() { focusRequest &+= 1 }
    func refresh() { catalog.refresh(provider, includingModels: true) }

    private func restorePreferences() {
        preferredModel = defaults.string(forKey: "cliModel.\(provider.rawValue)")
        preferredEffort = defaults.string(forKey: "cliEffort.\(provider.rawValue).\(preferredModel ?? "")")
    }

    func chooseModel(_ id: String) {
        guard !generating, info.models.contains(where: { $0.id == id }) else { return }
        defaults.set(id, forKey: "cliModel.\(provider.rawValue)")
        restorePreferences()
    }

    func chooseEffort(_ chosen: String) {
        guard !generating, let model, model.efforts.contains(chosen) else { return }
        if preferredModel != model.id { chooseModel(model.id) }
        guard preferredEffort != chosen else { return }
        defaults.set(chosen, forKey: "cliEffort.\(provider.rawValue).\(model.id)")
        preferredEffort = chosen
    }

    func replaceQuote(_ value: String?) {
        quote = value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? value : nil
    }

    func capture(_ value: CapturedSelection) {
        guard !hasDraft, selection.location == 0 else { return }
        replaceQuote("--- \(value.sourceLabel) ---\n\(value.text)")
    }

    func addFiles(_ urls: [URL]) {
        error = nil
        var imageBytes = files.filter(AgentInput.isImage).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        for url in urls {
            guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else {
                error = "Choose local files."
                continue
            }
            let file = url.standardizedFileURL
            guard !files.contains(file) else { continue }
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize else {
                error = "Choose individual files that Thinspace can read."
                continue
            }
            guard files.count < AgentInput.maxFiles else {
                error = "Attach up to 12 files per message."
                break
            }
            if AgentInput.isImage(file) {
                guard size <= AgentInput.maxImageBytes - imageBytes else {
                    error = "Use up to 20 MB of images per message."
                    continue
                }
                imageBytes += size
            }
            files.append(file)
        }
        requestFocus()
    }

    func pasteImage(_ data: Data) {
        guard !data.isEmpty, data.count <= AgentInput.maxImageBytes else { error = "This image is too large."; return }
        savePaste { try NativeArtifacts.saveImage(data, workspace: $0, chatID: chat.id) }
    }

    func pastePDF(_ data: Data) {
        // A selection copied from Preview has bytes but no path. Bound the
        // clipboard write only. File URLs go straight through addFiles.
        guard data.count <= 64 * 1024 * 1024 else {
            error = "This PDF is too large to paste. Use + to select the file."
            return
        }
        guard data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else {
            error = "Couldn’t read this PDF. Use + to select the file."
            return
        }
        savePaste { try $0.save(data, named: "Document.pdf", in: chat.id) }
    }

    private func savePaste(_ save: (NativeWorkspace) throws -> URL) {
        guard files.count < AgentInput.maxFiles else {
            error = "Attach up to \(AgentInput.maxFiles) files per message."
            return
        }
        do {
            let path = fileWorkspace.root.appendingPathComponent("Pastes", isDirectory: true)
            guard fileWorkspace.contains(path) else { throw CocoaError(.fileWriteNoPermission) }
            let url = try save(NativeWorkspace(root: path))
            pastedFiles.insert(url)
            addFiles([url])
            if !files.contains(url) { discardPaste(url) }
        } catch { self.error = "Can’t prepare the pasted attachment." }
    }

    private func discardPaste(_ url: URL) {
        guard pastedFiles.remove(url) != nil, fileWorkspace.contains(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func removeFile(_ url: URL) {
        files.removeAll { $0 == url }
        discardPaste(url)
        error = nil
    }

    /// Editing stages a copy. Until Send, the saved transcript and CLI session
    /// are untouched and cancelling restores the previous draft and selection.
    func beginEditing(_ id: UUID) {
        guard !generating, let message = chat.messages.first(where: { $0.id == id && $0.role == .user }) else { return }
        guard editingMessageID != id else { requestFocus(); return }
        if edit != nil { cancelEditing() }
        edit = Edit(id: id, previousDraft: draft)
        pickerOpen = false
        restore(Draft(text: message.text, files: message.attachments, quote: nil,
                      selection: NSRange(location: message.text.utf16.count, length: 0)))
        requestFocus()
    }

    func cancelEditing() {
        guard let edit else { return }
        for url in files where !edit.previousDraft.files.contains(url) { discardPaste(url) }
        self.edit = nil
        restore(edit.previousDraft)
        requestFocus()
    }

    var fileWorkspace: NativeWorkspace { temporaryWorkspace ?? catalog.workspace }
    private var draft: Draft { Draft(text: text, files: files, quote: quote, selection: selection) }

    private func restore(_ value: Draft? = nil) {
        draftRevision &+= 1
        text = value?.text ?? ""
        files = value?.files ?? []
        quote = value?.quote
        selection = value?.selection ?? NSRange(location: 0, length: 0)
        error = nil
        isDropTargeted = false
    }

    private func switchChat(_ next: NativeChat) {
        let before = provider
        if !isTemporary {
            if hasDraft || edit != nil {
                drafts[chat.id] = draft
                edits[chat.id] = edit
                // A brand-new draft has no saved history row. New Chat
                // returns to it after browsing a previous conversation.
                if !hasConversation { unsentChat[provider] = chat }
            }
            lastChat[provider] = chat
        }
        if unsentChat[next.provider]?.id == next.id { unsentChat[next.provider] = nil }
        chat = next
        edit = edits.removeValue(forKey: next.id)
        restore(drafts.removeValue(forKey: next.id))
        pickerOpen = false
        if before != provider {
            defaults.set(provider.rawValue, forKey: Self.providerKey)
            restorePreferences()
            refresh()
            onProviderChange?()
        }
        requestFocus()
    }

    func switchProvider(_ next: LLMProvider) {
        guard next != provider, !generating else { return }
        if isTemporary { toggleTemporary() }
        switchChat(lastChat[next] ?? NativeChat(provider: next))
    }

    func newChat() {
        guard !generating else { return }
        if isTemporary { toggleTemporary() }
        if !hasConversation { requestFocus(); return }
        switchChat(unsentChat[provider] ?? NativeChat(provider: provider))
    }

    func open(_ item: NativeChat) {
        guard !generating, !isTemporary, item.id != chat.id else { return }
        switchChat(item)
    }

    func forget(_ item: NativeChat) {
        guard !generating, !isTemporary else { return }
        if chat.id == item.id {
            switchChat(unsentChat[provider] ?? NativeChat(provider: provider))
        }
        if lastChat[item.provider]?.id == item.id { lastChat[item.provider] = nil }
        if let discarded = drafts.removeValue(forKey: item.id) {
            for file in discarded.files { discardPaste(file) }
        }
        if let discarded = edits.removeValue(forKey: item.id) {
            for file in discarded.previousDraft.files { discardPaste(file) }
        }
        conversations.removeAll { $0.id == item.id }
        onDiscardChat?(item.id)
        Task {
            do { try await store.forget(item.id) }
            catch { self.error = "Couldn’t remove this chat from Thinspace history." }
        }
    }

    func toggleTemporary() {
        guard !generating else { return }
        // The view hides history in a temporary chat. Preserve the user's
        // sidebar preference when returning to the suspended conversation.
        if isTemporary {
            onDiscardChat?(chat.id)
            switchChat(suspendedChat ?? NativeChat(provider: provider))
            suspendedChat = nil
            isTemporary = false
            clearTemporaryFiles()
        } else {
            guard let workspace = try? NativeWorkspace(temporaryIn: FileManager.default.temporaryDirectory) else {
                error = "Couldn’t create a temporary chat. Check available disk space and try again."
                return
            }
            onDiscardChat?(chat.id)
            suspendedChat = chat
            switchChat(NativeChat(provider: provider))
            temporaryWorkspace = workspace
            isTemporary = true
        }
    }

    func clearTemporaryFiles() {
        if let directory = temporaryWorkspace?.root {
            pastedFiles = pastedFiles.filter { !$0.path.hasPrefix(directory.path + "/") }
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryWorkspace = nil
    }

    func stop() { submission?.cancel() }

    func send() {
        guard canSend, let executable = info.executable else { return }
        let outgoing = draft
        let revision = edit
        let original = revision == nil ? nil : chat
        if let revision {
            guard let index = chat.messages.firstIndex(where: { $0.id == revision.id && $0.role == .user }) else { return }
            // A CLI session remembers the superseded answer. Start fresh at
            // the edited turn and replay only the context before that turn.
            if !isTemporary {
                if revision.previousDraft.hasContent { drafts[chat.id] = revision.previousDraft }
                let source = chat.id
                var earlier = Array(chat.messages.prefix(index))
                for i in earlier.indices where earlier[i].role == .assistant && !earlier[i].attachments.isEmpty {
                    if earlier[i].artifactChatID == nil { earlier[i].artifactChatID = source }
                }
                chat = NativeChat(provider: provider, messages: earlier)
            } else {
                chat.messages.removeSubrange(index...)
                chat.session = nil
            }
            edit = nil
        }
        let request = AgentRequest(provider: provider, model: model, effort: effort, session: chat.session,
                                   temporary: isTemporary, text: message, files: files, history: chat.messages)
        let workspace = catalog.workspace
        let output = fileWorkspace
        let id = chat.id
        let turnID = UUID()
        let source = provider
        generating = true
        status = "Responding…"
        pickerOpen = false
        chat.messages.append(ChatMessage(role: .user, text: request.text, attachments: request.files))
        if revision != nil { chat.titleMessageID = chat.messages.last?.id }
        chat.messages.append(ChatMessage(role: .assistant, text: ""))
        let reply = chat.messages.count - 1
        let resumedDraft = isTemporary ? revision?.previousDraft : nil
        restore(resumedDraft)
        requestFocus()
        onReplyActivity?(NativeReplyEvent(turnID: turnID, chatID: id, provider: source, phase: .loading))
        submission = Task { [weak self] in
            guard let self else { return }
            var outcome = ReplyPhase.ready
            defer {
                self.status = ""
                self.generating = false
                self.submission = nil
                self.onReplyActivity?(NativeReplyEvent(turnID: turnID, chatID: self.chat.id, provider: source, phase: outcome))
            }
            let clock = ContinuousClock()
            var nextFlush = clock.now
            var answer = self.chat.messages[reply]
            var answerChanged = false
            var replying = false
            var session: String?
            var documents: [AgentDocument]?
            do {
                try Task.checkCancellation()
                for try await event in AgentProtocol.stream(request, executable: executable, workspace: workspace) {
                    try Task.checkCancellation()
                    switch event {
                    case .documents(let files): documents = files
                    case .session(let key): session = key
                    case .activity(let label):
                        self.status = label
                        replying = label == "Replying…"
                    case .delta(let piece):
                        answer.text += piece
                        answerChanged = true
                        if !replying {
                            self.status = "Replying…"
                            replying = true
                        }
                    case .replace(let value):
                        answer.text = value
                        answerChanged = true
                    case .image(let bytes):
                        let file = try await Task.detached {
                            try NativeArtifacts.saveImage(bytes, workspace: output, chatID: id)
                        }.value
                        answer.attachments.append(file)
                        answerChanged = true
                    }
                    if clock.now >= nextFlush {
                        // Metadata can flush a pending delta without republishing an unchanged transcript.
                        if answerChanged {
                            self.chat.messages[reply] = answer
                            answerChanged = false
                        }
                        nextFlush = clock.now + .milliseconds(32)
                    }
                }
                try Task.checkCancellation()
                let complete = answer
                do {
                    answer = try await Task.detached {
                        try NativeArtifacts.render(complete, workspace: output, chatID: id)
                    }.value
                } catch { self.error = "Couldn’t save an artifact. Its contents are in the reply." }
                // Only completed turns can make attachments available again.
                // A failed or cancelled turn may still display a partial reply.
                try Task.checkCancellation()
                if let documents { self.chat.messages[reply - 1].documents = documents }
                if let session { self.chat.session = session }
            } catch {
                outcome = Task.isCancelled ? .stopped : .failed
                let reason = Task.isCancelled ? "Response stopped." :
                    (error as? AgentFailure)?.message ?? "Couldn’t send. Check your files and CLI sign-in."
                // An edit can restore a nonempty suspended draft immediately.
                // Keep it intact on failure unless the user has since changed it.
                if answer.text.isEmpty && answer.attachments.isEmpty && self.draft.hasSameContent(as: resumedDraft) {
                    if let original {
                        self.drafts[original.id] = nil
                        self.chat = original
                        self.edit = revision
                    } else {
                        self.chat.messages.removeLast(2)
                    }
                    self.restore(outgoing)
                    self.error = reason
                    return
                }
                answer.text += (answer.text.isEmpty ? "" : "\n\n") + reason
                answer.isError = true
            }
            self.pastedFiles.subtract(request.files)
            self.chat.messages[reply] = answer
            self.chat.updated = Date()
            if !self.isTemporary {
                self.conversations.removeAll { $0.id == id }
                self.conversations.insert(self.chat, at: 0)
                do { try await self.store.save(self.chat) }
                catch { self.error = "Your reply is here, but Thinspace couldn’t save the chat." }
            }
        }
    }
}
