import SwiftUI

struct SplitModelPicker: View {
    let composer: NativeComposer
    let glass: Glass
    let namespace: Namespace.ID
    let backing: Color
    let temporaryStyle: PrivateChatStyle.Composer?
    var inline = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Namespace private var popoverFocus

    private var checking: Bool { composer.info.availability == .checking }
    private var detailInk: Color { .primary.opacity(contrast == .increased ? 1 : 0.7) }

    private var isOpen: Binding<Bool> {
        Binding(
            get: { composer.pickerOpen && composer.presented != inline },
            set: { open in
                guard composer.presented != inline, composer.pickerOpen != open else { return }
                if open { composer.setPickerOpen(true) } else { close() }
            }
        )
    }

    var body: some View {
        // Keep the summary mounted at its resting size in both windows.
        // AppKit fits the popover to the screen without resizing the editor's panel.
        Group {
            // The empty Chat Bar draws one moving glass surface behind all controls.
            if inline || !composer.hasConversation {
                summary
            } else {
                summary
                    .background(backing, in: .capsule)
                    .glassEffect(glass.interactive(), in: .capsule)
                    .glassEffectID("model", in: namespace)
                    .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
            }
        }
        .popover(isPresented: isOpen, arrowEdge: .bottom) {
            controls
                .frame(width: 324)
                .padding(5)
                .focusScope(popoverFocus)
                .onExitCommand(perform: close)
                .composerPopover(temporaryStyle)
        }
    }

    private func summaryLabel(_ modelName: String, effort: String? = nil, compact: Bool = false) -> some View {
        HStack(spacing: compact ? 4 : 7) {
            if !inline && !composer.hasConversation {
                ProviderMark(provider: composer.provider, size: 17)
                    .accessibilityHidden(true)
            }
            Text(modelName)
                .font(.system(size: inline ? 13 : 14, weight: .semibold))
                .truncationMode(.middle)
            if let effort {
                Divider().frame(height: 15)
                if !compact { Image(systemName: "brain").foregroundStyle(detailInk) }
                Text(effort)
            }
            Image(systemName: isOpen.wrappedValue ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(detailInk)
        }
    }

    private func summaryButton<Label: View>(action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action, label: label)
            .disabled(composer.generating)
            .overlay {
                if !inline {
                    // Keep the SwiftUI button for keyboard and VoiceOver.
                    // The pointer can either click it or move the whole panel.
                    WindowDragView {
                        if composer.presented && !composer.generating { action() }
                    }
                    .accessibilityHidden(true)
                }
            }
    }

    private var summary: some View {
        let modelName = composer.model?.name ?? composer.provider.nativeName
        let effort = composer.effort.map(AgentModel.title)
        let selection = effort.map { "\(modelName), \($0)" } ?? modelName
        return HStack(spacing: 0) {
            summaryButton {
                isOpen.wrappedValue.toggle()
            } label: {
                ViewThatFits(in: .horizontal) {
                    if let effort {
                        summaryLabel(modelName, effort: effort)
                            .fixedSize(horizontal: true, vertical: false)
                        summaryLabel(modelName, effort: effort, compact: true)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    summaryLabel(modelName, compact: true)
                }
                .font(.system(size: inline ? 13 : 14, weight: .medium))
                .lineLimit(1)
                .padding(.leading, inline ? 10 : 15).padding(.trailing, 11)
                .frame(height: 36)
                .contentShape(Capsule())
            }
            .help("Choose model and thinking effort (\(selection))")
            .accessibilityLabel("Model and thinking effort")
            .accessibilityValue(selection)
            .accessibilityIdentifier("ModelPickerButton")

            Divider().frame(height: 16)
            summaryButton(action: composer.toggleTemporary) {
                HStack(spacing: 5) {
                    Image(systemName: composer.isTemporary ? "eye.slash.fill" : "eye.slash")
                    if composer.isTemporary { Text("Temporary").fontWeight(.semibold) }
                }
                .lineLimit(1).font(.system(size: 13))
                .padding(.horizontal, composer.isTemporary ? 9 : 0)
                .frame(minWidth: 34, minHeight: 34)
                .foregroundStyle(temporaryStyle?.surface ?? Color.primary)
                .background(temporaryStyle?.ink ?? Color.clear, in: Capsule())
                .contentShape(Capsule())
            }
            .padding(.horizontal, 4)
            .layoutPriority(1)
            .accessibilityLabel("Temporary Chat")
            .accessibilityValue(composer.isTemporary ? "On" : "Off")
            .accessibilityHint("Skips Thinspace history. The CLI and provider may keep data.")
            .help("Temporary Chat (⇧⌘N) skips Thinspace history. The CLI and provider may keep data.")
        }
        .buttonStyle(PickerButtonStyle())
        .frame(height: ChatBarLens.selectorHeight)
    }

    private var modelStatus: String {
        if let error = composer.info.modelError { return error }
        switch composer.info.availability {
        case .checking: return "Loading models…"
        case .ready: return "Using the default model"
        default: return composer.info.availability.label
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                ProviderMark(provider: composer.provider, size: 16).accessibilityHidden(true)
                Text(composer.provider.nativeName).font(.headline).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let temporaryStyle {
                    Image(systemName: "eye.slash.fill").foregroundStyle(temporaryStyle.ink)
                        .accessibilityLabel("Temporary Chat")
                        .help("Temporary Chat")
                }
                Spacer()
                Button(action: composer.refresh) {
                    Group {
                        if checking { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "arrow.clockwise").foregroundStyle(.secondary) }
                    }
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
                }
                .help("Refresh models")
                .accessibilityLabel(checking ? "Refreshing models" : "Refresh models")
                .disabled(composer.generating || checking)
                Button(action: close) {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                        .frame(width: 32, height: 32)
                        .background(.primary.opacity(0.08), in: Circle())
                }.help("Done (Esc)").accessibilityLabel("Done")
            }.buttonStyle(PickerButtonStyle())
            Divider()
            if let model = composer.model {
                modelPicker(model)
                if model.efforts.count > 1, let current = composer.effort {
                    Divider()
                    effortSlider(current: current, levels: model.efforts)
                }
            } else {
                Text(modelStatus)
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 15).padding(.top, 9).padding(.bottom, 12)
    }

    private func effortSlider(current: String, levels: [String]) -> some View {
        let currentTitle = AgentModel.title(current)
        let tint: Color = contrast == .increased ? .primary :
            (temporaryStyle?.ink ?? composer.provider.surfaceTint)
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "brain").frame(width: 17).foregroundStyle(.secondary)
                Text("Thinking effort")
                Spacer()
                Text(currentTitle).fontWeight(.semibold)
            }
            .accessibilityHidden(true)
            Slider(value: Binding(
                get: { Double(levels.firstIndex(of: composer.effort ?? current) ?? 0) },
                set: { value in
                    let index = Int(value.rounded())
                    guard levels.indices.contains(index), levels[index] != composer.effort,
                          levels == composer.model?.efforts else { return }
                    composer.chooseEffort(levels[index])
                }
            ), in: 0...Double(levels.count - 1), step: 1)
            .tint(tint)
            .accessibilityLabel("Thinking effort")
            .accessibilityValue(currentTitle)
            .accessibilityIdentifier("ThinkingEffortSlider")
            .disabled(composer.generating || checking)
            HStack {
                Text(AgentModel.title(levels[0]))
                Spacer()
                Text(AgentModel.title(levels[levels.count - 1]))
            }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }

    private func modelPicker(_ model: AgentModel) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "square.3.layers.3d").frame(width: 17).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Model").fixedSize().accessibilityHidden(true)
            Picker("Model", selection: Binding(
                get: { composer.model?.id ?? model.id },
                set: composer.chooseModel
            )) {
                ForEach(composer.info.models) { option in
                    Text(option.name).tag(option.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .truncationMode(.middle)
            .controlSize(.regular)
            .tint(.primary)
            .disabled(composer.generating || checking)
            .prefersDefaultFocus(true, in: popoverFocus)
            .accessibilityIdentifier("ModelMenu")
            .help("Model (\(model.name))")
        }
        .lineLimit(1).frame(height: 30)
    }

    private func close() {
        composer.setPickerOpen(false)
        composer.requestFocus()
    }
}

private struct PickerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.08 : 0), in: Capsule())
            .opacity(enabled ? 1 : 0.55)
            .onHover { hovered = $0 }
    }
}
