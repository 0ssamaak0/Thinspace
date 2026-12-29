//
//  SplitComposer.swift
//  Thinspace
//

import SwiftUI
import UniformTypeIdentifiers

struct SplitComposer: View {
    let composer: NativeComposer
    let compact: Bool
    @Namespace private var glassID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @State private var choosingFiles = false
    @State private var importRevision: Int?

    private var presented: Bool { !compact || composer.presented }
    private var accent: Color { composer.isTemporary ? .purple : composer.provider.accent }
    private var glass: Glass {
        .regular.tint(accent.opacity(composer.isTemporary ? 0.21 : 0.10))
    }

    var body: some View {
        Group {
            if compact {
                launcher
            } else {
                windowComposer
            }
        }
        .frame(maxWidth: 680)
        .fixedSize(horizontal: false, vertical: true)
        .tint(accent)
        .allowsHitTesting(presented)
        .accessibilityHidden(!presented)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: composer.pickerOpen)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: composer.model?.efforts.isEmpty)
        .animation(
            reduceMotion ? nil : .spring(duration: presented ? 0.34 : 0.21, bounce: presented ? 0.13 : 0),
            value: presented
        )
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

    // The launcher alone uses separate glass surfaces. Its resting gaps exceed
    // the blend distance so the controls join only during the transition.
    private var launcher: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 10) {
                SplitModelPicker(composer: composer, glass: glass, namespace: glassID)
                    .offset(y: presented || reduceMotion ? 0 : 52)
                    .opacity(presented ? 1 : 0)
                    .padding(.horizontal, 44)
                HStack(alignment: .bottom, spacing: 9) {
                    if presented {
                        attachButton
                            .glassEffect(glass.interactive(), in: .circle)
                            .glassEffectID("attach", in: glassID)
                            .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                            .transition(reduceMotion ? .identity : .offset(x: direction == .rightToLeft ? -67 : 67))
                    } else {
                        Color.clear.frame(width: 58, height: 58)
                    }
                    messageBar
                }
            }
        }
    }

    private var windowComposer: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return VStack(alignment: .leading, spacing: 9) {
            attachmentsAndStatus.padding(.horizontal, 7)
            editor.padding(.horizontal, 9)
            HStack(spacing: 2) {
                attachButton
                SplitModelPicker(composer: composer, glass: glass, namespace: glassID, inline: true)
                Spacer(minLength: 0)
                sendButton
            }
        }
        .padding(.top, 16).padding([.horizontal, .bottom], 10)
        .background {
            Color.clear.contentShape(shape).onTapGesture { composer.requestFocus() }
        }
        .glassEffect(glass, in: shape)
    }

    private var attachButton: some View {
        let size: CGFloat = compact ? 58 : 38
        return Button {
            importRevision = composer.draftRevision
            choosingFiles = true
        } label: {
            Image(systemName: composer.isDropTargeted ? "arrow.down" : "plus")
                .font(.system(size: compact ? 23 : 18, weight: .regular))
                .frame(width: size, height: size)
                .background(.primary.opacity(compact ? 0 : 0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Attach files")
        .help("Attach files")
    }

    @ViewBuilder private var attachmentsAndStatus: some View {
        if let error = composer.error {
            warning(error)
        } else if let problem = readinessProblem {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                Text(problem).textSelection(.enabled).lineLimit(3)
                Spacer(minLength: 0)
                Button("Check Again", action: composer.refresh).controlSize(.small)
            }.font(.callout).padding(.trailing, 6)
        }
        if composer.quote != nil || !composer.files.isEmpty {
            SplitAttachments(composer: composer, presented: presented)
        }
    }

    private var editor: some View {
        SplitDraftEditor(composer: composer, providerName: composer.provider.cliName,
                         presented: presented, accent: NSColor(accent))
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                if composer.text.isEmpty {
                    Text(composer.isDropTargeted ? "Drop to attach" : "Message " + composer.provider.cliName)
                        .font(.system(size: 17))
                        .foregroundStyle(composer.isDropTargeted ? .primary : .secondary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private var messageBar: some View {
        let shape = RoundedRectangle(cornerRadius: 29, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            attachmentsAndStatus
            HStack(spacing: 10) {
                editor
                sendButton
            }
        }
        .padding(.leading, 20)
        .padding([.vertical, .trailing], 10)
        .background {
            Color.clear.contentShape(shape).onTapGesture { composer.requestFocus() }
        }
        .opacity(presented ? 1 : 0)
        .glassEffect(glass, in: shape)
        .glassEffectID("draft", in: glassID)
        .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
        .scaleEffect(presented || reduceMotion ? 1 : 0.8, anchor: .bottom)
    }

    private var sendButton: some View {
        let stop = composer.generating
        let enabled = stop || composer.canSend
        return Button {
            if stop { composer.stop() } else { composer.send() }
        } label: {
            Group {
                if composer.info.availability == .checking && !stop {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: stop ? "stop.fill" : "arrow.up")
                        .font(.system(size: stop ? 15 : 21, weight: .semibold))
                        .foregroundStyle(enabled ? Color.white : .secondary)
                }
            }
            .frame(width: 38, height: 38)
            .background(enabled ? accent : .primary.opacity(0.13), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(stop ? "Stop response" : composer.info.availability == .checking ? "Connecting" :
            "Send message")
        .help(stop ? "Stop response" : "Send (Return) · New line (Shift-Return)")
    }

    private func warning(_ message: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).lineLimit(3).help(message)
            Spacer(minLength: 0)
            Button { composer.error = nil } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss warning")
        }
        .padding(.trailing, 6)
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

extension LLMProvider {
    var accent: Color {
        switch self {
        case .claude: Color(red: 0.88, green: 0.38, blue: 0.14)
        case .gemini: .blue
        case .chatgpt: Color(red: 0.02, green: 0.60, blue: 0.46)
        }
    }
}
