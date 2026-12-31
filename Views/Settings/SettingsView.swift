//
//  SettingsView.swift
//  Thinspace
//

import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case appearance = "Appearance"
    case chatBar = "Chat Bar"
    case privacy = "Privacy"
    case about = "About"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .chatBar: "rectangle.bottomthird.inset.filled"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    let coordinator: AppCoordinator
    @State private var selection: SettingsPage?
    @State private var clearingWebsites = false

    init(coordinator: AppCoordinator, initialPage: SettingsPage = .general) {
        self.coordinator = coordinator
        _selection = State(initialValue: initialPage)
    }

    private var page: SettingsPage { selection ?? .general }

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: $selection) { item in
                Label(item.rawValue, systemImage: item.symbol)
                    .padding(.vertical, 3)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                sidebarViewChoice.padding(12)
            }
            .navigationSplitViewColumnWidth(min: 168, ideal: 184, max: 216)
        } detail: {
            Form {
                switch page {
                case .general: GeneralSettingsSections(coordinator: coordinator)
                case .appearance: AppearanceSettingsSections(coordinator: coordinator)
                case .chatBar: ChatBarSettingsSections(coordinator: coordinator)
                case .privacy: PrivacySettingsSections(coordinator: coordinator, isClearing: $clearingWebsites)
                case .about: AboutSettingsSection(coordinator: coordinator)
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .navigationTitle(page.rawValue)
            .id(page)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: SettingsLayout.minWidth, idealWidth: SettingsLayout.width,
               maxWidth: .infinity, minHeight: SettingsLayout.minHeight,
               idealHeight: SettingsLayout.defaultHeight, maxHeight: .infinity)
    }

    /// Keep the scope of controls visible when browsing the other panes.
    @ViewBuilder private var sidebarViewChoice: some View {
        if let mode = coordinator.mode {
            VStack(alignment: .leading, spacing: 6) {
                Text("Chat View")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 5)
                    .accessibilityHidden(true)
                ChatViewPicker(coordinator: coordinator, current: mode)
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
            }
        } else {
            Button("Choose a View…") { coordinator.showSetup() }
                .disabled(coordinator.interfaceLocked || coordinator.showingSetup)
        }
    }
}

enum SettingsLayout {
    static let width: CGFloat = 784
    static let minWidth: CGFloat = 680
    static let minHeight: CGFloat = 400
    static let defaultHeight: CGFloat = 610
}

struct ChatViewPicker: View {
    let coordinator: AppCoordinator
    let current: ChatMode

    var body: some View {
        Picker("Chat View", selection: Binding(
            get: { coordinator.mode ?? current },
            set: { if $0 != coordinator.mode { coordinator.selectMode($0) } }
        )) {
            ForEach(ChatMode.allCases, id: \.self) { choice in
                Text(choice.title).tag(choice)
            }
        }
        .disabled(coordinator.interfaceLocked || coordinator.showingSetup)
    }
}

/// A compact, keyboard-accessible choice with a visual preview. The checkmark
/// and selection trait keep selection independent of the system accent.
struct SettingsChoice<Artwork: View>: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                artwork()
                    .frame(height: 36)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout.weight(.medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(selected ? Color.accentColor.opacity(0.10) : .primary.opacity(0.035),
                        in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.23),
                                  lineWidth: selected ? 2 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .background(Color(nsColor: .controlBackgroundColor), in: .circle)
                        .font(.system(size: 14))
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SettingsValueHeader: View {
    let title: String
    let value: String
    let isDefault: Bool
    let reset: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().foregroundStyle(.secondary)
            Button("Reset", action: reset)
                .controlSize(.small)
                .accessibilityLabel("Reset \(title)")
                .disabled(isDefault)
        }
    }
}

extension Binding where Value == Bool {
    /// Presents a stored "hide" flag as a positive toggle without renaming
    /// the underlying defaults key.
    var inverted: Binding<Bool> {
        Binding(get: { !wrappedValue }, set: { wrappedValue = !$0 })
    }
}
