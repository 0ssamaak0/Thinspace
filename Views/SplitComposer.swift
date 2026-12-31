//
//  SplitComposer.swift
//  Thinspace
//

import SwiftUI
import UniformTypeIdentifiers

struct SplitComposer: View {
    let composer: NativeComposer
    let compact: Bool
    var availableHeight: CGFloat = .infinity
    @Namespace private var glassID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    @State private var draftFocused = false
    @State private var choosingFiles = false
    @State private var importRevision: Int?

    private var presented: Bool { !compact || composer.presented }
    private var temporaryStyle: PrivateChatStyle.Composer? {
        guard composer.isTemporary else { return nil }
        return .init(window: scheme, opaque: reduceTransparency || increasedContrast)
    }
    private var accent: Color { temporaryStyle?.ink ?? composer.provider.accent }
    private var whiteAccent: Bool { !composer.isTemporary && composer.provider == .chatgpt }
    private var controlTint: Color { whiteAccent || increasedContrast ? .primary : accent }
    private var increasedContrast: Bool { contrast == .increased }
    // Keep the fill legible even when the wallpaper matches the provider.
    private var backing: Color {
        let dark = scheme == .dark
        let color: Color
        if let temporaryStyle { return temporaryStyle.backing }
        switch composer.provider {
        case .chatgpt:
            color = dark ? Color(white: 0.13) : .white
        case .gemini:
            color = dark ? Color(red: 0.055, green: 0.15, blue: 0.29) : Color(red: 0.84, green: 0.92, blue: 1)
        case .claude:
            color = dark ? Color(red: 0.27, green: 0.12, blue: 0.055) : Color(red: 1, green: 0.89, blue: 0.79)
        }
        if reduceTransparency || increasedContrast { return color }
        return color.opacity(compact && !composer.hasConversation ? 0.68 : 0.58)
    }

    private var rim: Color {
        if increasedContrast || composer.isDropTargeted { return controlTint }
        if let temporaryStyle { return temporaryStyle.ink.opacity(draftFocused ? 0.28 : 0.10) }
        if whiteAccent && scheme == .light { return .black.opacity(draftFocused ? 0.32 : 0.17) }
        return accent.opacity(draftFocused ? 0.70 : 0.43)
    }

    private var glass: Glass {
        if let temporaryStyle { return .regular.tint(temporaryStyle.surface.opacity(0.35)) }
        return .regular.tint(accent.opacity(whiteAccent ? 0.14 : 0.21))
    }

    var body: some View {
        Group {
            if compact && !composer.hasConversation {
                liquidLauncher
            } else if compact {
                conversationComposer
                    .animation(
                        reduceMotion ? nil : .spring(duration: presented ? 0.34 : 0.21, bounce: presented ? 0.13 : 0),
                        value: presented
                    )
            } else {
                windowComposer
            }
        }
        .frame(maxWidth: 680)
        .fixedSize(horizontal: false, vertical: true)
        .tint(controlTint)
        .environment(\.colorScheme, temporaryStyle?.colorScheme ?? scheme)
        .allowsHitTesting(presented)
        .accessibilityHidden(!presented)
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) {
            guard importRevision == composer.draftRevision else { return }
            switch $0 {
            case .success(let files): composer.addFiles(files)
            case .failure(let error) where (error as? CocoaError)?.code != .userCancelled:
                composer.error = "Couldn’t open the selected files."
            case .failure: break
            }
        }
    }

    private var floatingPicker: some View {
        SplitModelPicker(composer: composer, glass: glass, namespace: glassID,
                         backing: backing, temporaryStyle: temporaryStyle)
    }

    private var liquidLauncher: some View {
        LiquidLauncher(
            phase: presented || reduceMotion ? 1 : 0,
            glass: glass, backing: backing, rim: rim,
            lineWidth: increasedContrast ? (draftFocused ? 3 : 1.5) : 1.25,
            dropTarget: composer.isDropTargeted
        ) {
            floatingPicker
        } plus: {
            attachButton
        } draft: {
            draftContents
                .background {
                    Color.clear.contentShape(RoundedRectangle(cornerRadius: ChatBarLens.button / 2, style: .continuous))
                        .onTapGesture { composer.requestFocus() }
                }
        } drag: {
            WindowDragView().accessibilityHidden(true)
        }
    }

    // The panel around an existing conversation has its own presentation.
    private var conversationComposer: some View {
        GlassEffectContainer(spacing: ChatBarLens.mergeDistance) {
            VStack(spacing: ChatBarLens.rowSpacing) {
                floatingPicker
                    .offset(y: presented || reduceMotion ? 0 : 52)
                    .opacity(presented ? 1 : 0)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .background { WindowDragView().accessibilityHidden(true) }
                HStack(alignment: .bottom, spacing: ChatBarLens.gap) {
                    if presented {
                        attachButton
                            .background(backing, in: Circle())
                            .glassEffect(glass.interactive(), in: .circle)
                            .glassEffectID("attach", in: glassID)
                            .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                            .transition(reduceMotion ? .identity : .offset(x: direction == .rightToLeft ? -67 : 67))
                    } else {
                        Color.clear.frame(width: ChatBarLens.button, height: ChatBarLens.button)
                    }
                    messageBar
                }
            }
        }
    }

    private var windowComposer: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return VStack(alignment: .leading, spacing: 9) {
            windowContext.padding(.horizontal, 9)
            editor.padding(.horizontal, 9)
            HStack(spacing: 2) {
                attachButton
                SplitModelPicker(composer: composer, glass: glass, namespace: glassID,
                                 backing: backing, temporaryStyle: temporaryStyle, inline: true)
                Spacer(minLength: 0)
                sendButton
            }
        }
        .padding(.top, 16).padding([.horizontal, .bottom], 10)
        .background { draftBackground(shape) }
        .glassEffect(glass, in: shape)
    }

    private var hasContext: Bool {
        composer.editingMessageID != nil || composer.error != nil || readinessProblem != nil ||
        composer.quote != nil || !composer.files.isEmpty
    }

    private var editorLimit: CGFloat {
        guard !compact, availableHeight < 380, hasContext else { return SplitDraftEditor.Editor.maxHeight }
        return SplitDraftEditor.Editor.lineHeight * (availableHeight < 250 ? 1 : 2)
    }

    // Keep the draft and controls reachable even in a short window with an
    // edit banner, a warning and attachments. Scroll just the extra context.
    @ViewBuilder private var windowContext: some View {
        if hasContext {
            if availableHeight < 460 {
                // Reserve the usage footer, controls, insets and stack spacing.
                let limit = max(52, availableHeight - editorLimit - 138)
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 9) { attachmentsAndStatus }
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) { attachmentsAndStatus }
                    }
                    .frame(height: limit)
                }
                .frame(maxHeight: limit)
            } else {
                attachmentsAndStatus
            }
        }
    }

    // Keep the fill inside the glass so it follows the draft during the morph.
    private func draftBackground(_ shape: RoundedRectangle) -> some View {
        shape.fill(backing)
            .overlay {
                if composer.isDropTargeted {
                    shape.strokeBorder(rim, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
                } else {
                    shape.strokeBorder(rim, lineWidth: increasedContrast ? (draftFocused ? 3 : 1.5) : 1.25)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: draftFocused)
            .contentShape(shape)
            .onTapGesture { composer.requestFocus() }
    }

    private var attachButton: some View {
        let size: CGFloat = compact ? ChatBarLens.button : 38
        return Button {
            importRevision = composer.draftRevision
            choosingFiles = true
        } label: {
            Image(systemName: composer.isDropTargeted ? "arrow.down" : "plus")
                .font(.system(size: compact ? 23 : 18, weight: .medium))
                .frame(width: size, height: size)
                .background(.primary.opacity(compact ? 0 : (increasedContrast ? 0.15 : 0.07)), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Attach files")
        .help("Attach files")
    }

    @ViewBuilder private var attachmentsAndStatus: some View {
        if composer.editingMessageID != nil { editingStrip }
        if let error = composer.error {
            statusRow(error, symbol: "exclamationmark.triangle.fill") {
                Button { composer.error = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss warning")
                .help("Dismiss warning")
            }
        } else if let problem = readinessProblem {
            statusRow(problem, symbol: "exclamationmark.circle") {
                Button("Check Again", action: composer.refresh).controlSize(.small)
            }
        }
        if composer.quote != nil || !composer.files.isEmpty {
            SplitAttachments(composer: composer, presented: presented, temporaryStyle: temporaryStyle)
        }
    }

    private var editingStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil")
                .font(.body.weight(.semibold))
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Editing message").font(.callout.weight(.semibold))
                Text(composer.isTemporary
                     ? "Sending replaces the rest of this temporary chat."
                     : "Sending starts a new chat and keeps the original.")
                    .font(.callout)
                    .foregroundStyle(Color.primary.opacity(increasedContrast ? 1 : 0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button { composer.cancelEditing() } label: {
                Text("Cancel")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .background(.primary.opacity(0.08), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Cancel editing")
        }
        .padding(.trailing, 4)
    }

    private var editor: some View {
        SplitDraftEditor(composer: composer, providerName: composer.provider.nativeName,
                         presented: presented, heightLimit: editorLimit, onFocusChange: { draftFocused = $0 })
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if composer.text.isEmpty {
                    Text(composer.isDropTargeted ? "Drop files or text here" : "Message " + composer.provider.nativeName)
                        .font(.system(size: 17))
                        .foregroundStyle(Color.primary.opacity(composer.isDropTargeted || increasedContrast ? 1 : 0.68))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private var draftContents: some View {
        VStack(alignment: .leading, spacing: 8) {
            attachmentsAndStatus
            HStack(alignment: .bottom, spacing: 10) {
                editor.frame(minHeight: 38)
                sendButton
            }
        }
        .padding(.leading, 20)
        .padding([.vertical, .trailing], 10)
    }

    private var messageBar: some View {
        let shape = RoundedRectangle(cornerRadius: 29, style: .continuous)
        return draftContents
            .background { draftBackground(shape) }
            .opacity(presented ? 1 : 0)
            .glassEffect(glass, in: shape)
            .glassEffectID("draft", in: glassID)
            .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
            .scaleEffect(presented || reduceMotion ? 1 : 0.8, anchor: .bottom)
    }

    private var sendButton: some View {
        let stop = composer.generating
        let enabled = stop || composer.canSend
        let sendTitle = composer.editingMessageID == nil ? "Send message" :
            (composer.isTemporary ? "Send edited message" : "Send edit in a new chat")
        let checking = composer.info.availability == .checking && !stop
        let ink: Color = temporaryStyle?.surface ?? (whiteAccent ? .black : .white)
        return Button {
            if stop { composer.stop() } else { composer.send() }
        } label: {
            Group {
                if checking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: stop ? "stop.fill" : "arrow.up")
                        .font(.system(size: stop ? 15 : 21, weight: .semibold))
                        .foregroundStyle(enabled ? ink : Color.primary.opacity(increasedContrast ? 1 : 0.58))
                }
            }
            .frame(width: 38, height: 38)
            .background {
                Circle().fill(enabled ? accent : .primary.opacity(0.11))
                    .overlay {
                        if enabled && whiteAccent {
                            Circle().strokeBorder(.black.opacity(increasedContrast ? 0.7 : 0.22))
                        } else if enabled && !composer.isTemporary {
                            Circle().fill(.black.opacity(increasedContrast ? 0.32 : 0.12))
                        }
                    }
            }
            .contentShape(Circle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: enabled)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(stop ? "Stop response" : checking ? "Checking connection…" : sendTitle)
        .help(stop ? "Stop response" : checking ? "Checking connection…" : "\(sendTitle) (Return) · New line (Shift-Return)")
    }

    private func statusRow<Action: View>(_ message: String, symbol: String,
                                         @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(message)
                .lineLimit(3)
                .textSelection(.enabled)
                .help(message)
                .frame(maxWidth: .infinity, alignment: .leading)
            action().fixedSize()
        }
        .padding(.trailing, 4)
        .font(.callout)
    }

    private var readinessProblem: String? {
        let agent = composer.provider
        switch composer.info.availability {
        case .signedOut: return "Sign in from Terminal with " + agent.loginCommand
        case .missing: return agent.cliName + " isn’t installed."
        case .failed(let reason): return reason
        case .checking, .ready: return nil
        }
    }
}
