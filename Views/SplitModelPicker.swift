import SwiftUI

struct SplitModelPicker: View {
    let composer: NativeComposer
    let glass: Glass
    let namespace: Namespace.ID
    var inline = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var modelName: String { composer.model?.name ?? composer.provider.cliName }
    private var efforts: [String] { composer.model?.efforts ?? [] }

    var body: some View {
        if inline {
            summary
                .popover(isPresented: Binding(
                    get: { composer.pickerOpen && !composer.presented },
                    set: { if !composer.presented { composer.setPickerOpen($0) } }
                ), arrowEdge: .bottom) {
                    controls.frame(width: 324).padding(5)
                }
        } else if composer.pickerOpen && composer.presented {
            controls
                .glassEffect(glass, in: .rect(cornerRadius: 24))
                .glassEffectID("model", in: namespace)
                .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                .onExitCommand(perform: close)
        } else {
            summary
                .glassEffect(glass.interactive(), in: .capsule)
                .glassEffectID("model", in: namespace)
                .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
        }
    }

    private func summaryLabel(showEffort: Bool) -> some View {
        HStack(spacing: 7) {
            if !inline { Image(systemName: "square.3.layers.3d") }
            Text(modelName).truncationMode(.middle)
            if showEffort, let level = composer.effort {
                Divider().frame(height: 15)
                Image(systemName: "brain").foregroundStyle(.tint)
                Text(AgentModel.title(level))
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        }
    }

    private var summary: some View {
        HStack(spacing: 0) {
            Button {
                composer.setPickerOpen(true)
            } label: {
                ViewThatFits(in: .horizontal) {
                    summaryLabel(showEffort: true)
                    summaryLabel(showEffort: false)
                }
                .font(.system(size: inline ? 13 : 14, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .padding(.leading, inline ? 10 : 15).padding(.trailing, 11)
                .frame(height: 42)
                .contentShape(Capsule())
            }
            .help([modelName, composer.effort.map(AgentModel.title)].compactMap { $0 }.joined(separator: " · "))
            .accessibilityLabel("Model and thinking effort")
            .accessibilityValue([modelName, composer.effort.map(AgentModel.title)].compactMap { $0 }.joined(separator: ", "))
            .disabled(composer.generating)

            Divider().frame(height: 16)
            Button(action: composer.toggleTemporary) {
                HStack(spacing: 5) {
                    Image(systemName: composer.isTemporary ? "eye.slash.fill" : "eye.slash")
                    if composer.isTemporary { Text("Temporary").fontWeight(.medium) }
                }
                .lineLimit(1).font(.system(size: 13))
                .padding(.horizontal, composer.isTemporary ? 9 : 0)
                .frame(minWidth: 31, minHeight: 30)
                .background(.purple.opacity(composer.isTemporary ? 0.22 : 0), in: Capsule())
                .contentShape(Capsule())
            }
            .padding(.horizontal, 6)
            .layoutPriority(1)
            .disabled(composer.generating)
            .accessibilityLabel(composer.isTemporary ? "End Temporary Chat" : "Start Temporary Chat")
            .help("Temporary Chat (⇧⌘N) skips Thinspace history. The CLI and provider may keep data.")
        }
        .buttonStyle(.plain)
        .frame(height: 42)
    }

    private var controls: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Text(composer.provider.cliName).fontWeight(.semibold)
                if composer.isTemporary { Image(systemName: "eye.slash.fill").foregroundStyle(.purple) }
                if composer.info.availability == .checking { ProgressView().controlSize(.mini) }
                Spacer()
                Button(action: composer.refresh) {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                }
                .help("Refresh available models").accessibilityLabel("Refresh available models")
                .disabled(composer.generating || composer.info.availability == .checking)
                Button(action: close) {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                        .frame(width: 28, height: 28)
                        .background(.primary.opacity(0.08), in: Circle())
                }.help("Done (Esc)").accessibilityLabel("Done")
            }.buttonStyle(.plain)
            Divider()
            if composer.info.models.isEmpty {
                Text(composer.info.modelError ?? (composer.info.availability == .ready ? "CLI default" : composer.info.availability.label))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                selectionRow("Model", symbol: "square.3.layers.3d", value: modelName) {
                    ForEach(composer.info.models) { model in
                        Button { composer.chooseModel(model.id) } label: {
                            if model.id == composer.model?.id { Label(model.name, systemImage: "checkmark") }
                            else { Text(model.name) }
                        }
                    }
                }
            }
            if let current = composer.effort, efforts.count > 1 {
                selectionRow("Thinking", symbol: "brain", value: AgentModel.title(current)) {
                    ForEach(efforts, id: \.self) { effort in
                        Button { composer.chooseEffort(effort) } label: {
                            if effort == current { Label(AgentModel.title(effort), systemImage: "checkmark") }
                            else { Text(AgentModel.title(effort)) }
                        }
                    }
                }
                .accessibilityLabel("Thinking effort")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 15).padding(.top, 9).padding(.bottom, 12)
        .frame(maxWidth: 338)
    }

    private func selectionRow<Content: View>(_ label: String, symbol: String, value: String,
                                              @ViewBuilder choices: () -> Content) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 17)
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Menu(content: choices) {
                Text(value).lineLimit(1).truncationMode(.middle)
            }
            .menuStyle(.button)
            .controlSize(.regular)
            .tint(.primary)
            .disabled(composer.generating)
            .accessibilityLabel(label).accessibilityValue(value)
        }
        .lineLimit(1).frame(height: 30)
    }

    private func close() {
        composer.setPickerOpen(false)
        composer.requestFocus()
    }
}
