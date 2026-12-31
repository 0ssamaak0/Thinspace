//
//  ChatBarSettingsSections.swift
//  Thinspace
//

import SwiftUI
import KeyboardShortcuts

struct ChatBarSettingsSections: View {
    let coordinator: AppCoordinator

    @AppStorage(UserDefaultsKeys.panelPosition.rawValue)
    private var panelPosition: PanelPosition = .bottomCenter
    @State private var shortcut = KeyboardShortcuts.getShortcut(for: .bringToFront)

    var body: some View {
        Section("Keyboard Shortcut") {
            LabeledContent("Show or Hide Chat Bar") {
                HStack(spacing: 12) {
                    KeyboardShortcuts.Recorder(for: .bringToFront) { shortcut = $0 }
                        .accessibilityLabel("Show or Hide Chat Bar")
                    Button("Reset") {
                        KeyboardShortcuts.reset(.bringToFront)
                        shortcut = KeyboardShortcuts.getShortcut(for: .bringToFront)
                    }
                    .controlSize(.small)
                    .disabled(shortcut == KeyboardShortcuts.Name.bringToFront.initialShortcut)
                    .accessibilityLabel("Reset Chat Bar Shortcut")
                    .help("Restore Option-Space")
                }
            }
            if coordinator.mode == .native {
                LabeledContent("Open in Main Window") {
                    Text("⇧⌘Return")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Shift Command Return")
                }
            }
        }

        Section {
            HStack(spacing: 8) {
                ForEach(PanelPosition.allCases, id: \.self) { position in
                    SettingsChoice(title: position.shortTitle, selected: position == panelPosition) {
                        panelPosition = position
                    } artwork: {
                        PositionPreview(position: position)
                    }
                    .accessibilityLabel(position.displayName)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Chat Bar Position")
            .onChange(of: panelPosition) { _, _ in coordinator.resetChatBarPosition() }

            if let mode = coordinator.mode {
                BarWidthControl(coordinator: coordinator, mode: mode)
                    .id(mode)
            }
        } header: {
            Text("Screen Position and Size")
        } footer: {
            if coordinator.mode == .native {
                Text("Drag the model name or the space beside it to move the Chat Bar. Choose Last Position to keep it there the next time it opens.")
            } else {
                Text("Place the Chat Bar along the bottom of the display or keep it where you left it.")
            }
        }
    }
}

private extension PanelPosition {
    var shortTitle: String {
        switch self {
        case .bottomLeft: "Left"
        case .bottomCenter: "Center"
        case .bottomRight: "Right"
        case .rememberLast: "Last Position"
        }
    }
}

private struct PositionPreview: View {
    let position: PanelPosition

    private var placement: Alignment {
        switch position {
        case .bottomLeft: .bottomLeading
        case .bottomCenter: .bottom
        case .bottomRight: .bottomTrailing
        case .rememberLast: .center
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(.primary.opacity(0.06))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(.secondary.opacity(0.55), lineWidth: 1.5)
            }
            .overlay(alignment: placement) {
                if position == .rememberLast {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 15, weight: .medium))
                } else {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 23, height: 6)
                        .padding(5)
                }
            }
            .frame(width: 52, height: 34)
    }
}

private struct BarWidthControl: View {
    let coordinator: AppCoordinator
    let mode: ChatMode

    @AppStorage(UserDefaultsKeys.nativePanelWidth.rawValue) private var nativeWidth = 0.0
    @AppStorage(UserDefaultsKeys.panelWidth.rawValue) private var webWidth = 0.0
    @State private var pendingWidth: Double?

    private typealias Size = ChatBarPanel.Constants
    private var minimum: Double { mode == .native ? Size.nativeMinWidth : Size.minWidth }
    private var standard: Double { mode == .native ? Size.nativeDefaultWidth : Size.defaultWidth }
    private var width: Double {
        if let pendingWidth { return pendingWidth }
        let stored = mode == .native ? nativeWidth : webWidth
        return ChatBarPanel.boundedWidth(stored, native: mode == .native).rounded()
    }

    var body: some View {
        VStack(spacing: 12) {
            SettingsValueHeader(title: "Chat Bar Width", value: "\(Int(width)) pt", isDefault: width == standard) {
                apply(standard)
            }
            HStack {
                Text("\(Int(minimum))")
                    .accessibilityHidden(true)
                Slider(value: Binding(
                    get: { width },
                    set: { value in
                        if pendingWidth != nil { pendingWidth = value.rounded() }
                        else { apply(value.rounded()) }
                    }
                ), in: minimum...Size.maxWidth, onEditingChanged: editingChanged)
                .labelsHidden()
                .accessibilityLabel("Chat Bar Width")
                .accessibilityValue("\(Int(width)) points")
                .accessibilityIdentifier("ChatBarWidthSlider")
                Text("\(Int(Size.maxWidth))")
                    .accessibilityHidden(true)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    /// Show the exact value while dragging, with a single persistent resize
    /// on release. Keyboard and accessibility steps apply immediately.
    private func editingChanged(_ editing: Bool) {
        if editing {
            pendingWidth = width
        } else if let value = pendingWidth {
            pendingWidth = nil
            apply(value)
        }
    }

    private func apply(_ value: Double) {
        guard coordinator.mode == mode else { return }
        coordinator.setChatBarWidth(value)
    }
}
