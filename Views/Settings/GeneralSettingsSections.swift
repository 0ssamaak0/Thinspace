//
//  GeneralSettingsSections.swift
//  Thinspace
//

import SwiftUI
import AppKit
import ServiceManagement

extension ChatMode {
    func settingsProviderName(_ provider: LLMProvider) -> String {
        switch self {
        case .native: provider.nativeName
        case .web: provider.displayName
        }
    }
}

struct GeneralSettingsSections: View {
    let coordinator: AppCoordinator

    @AppStorage(UserDefaultsKeys.hideWindowAtLaunch.rawValue)
    private var hideWindowAtLaunch = false
    @AppStorage(UserDefaultsKeys.hideDockIcon.rawValue)
    private var hideDockIcon = false
    @AppStorage(UserDefaultsKeys.showMenuBarIcon.rawValue)
    private var showMenuBarIcon = true
    @AppStorage(UserDefaultsKeys.nativeLiveActivities.rawValue)
    private var liveActivities = true

    @State private var loginStatus: SMAppService.Status = .notRegistered
    @State private var loginItemProblem: String?

    private var locked: Bool { coordinator.interfaceLocked || coordinator.showingSetup }

    var body: some View {
        if let mode = coordinator.mode {
            chat(mode)
        } else {
            Section("Chat") {
                LabeledContent("Chat View") {
                    Button("Choose a View…") { coordinator.showSetup() }
                        .disabled(locked)
                }
            }
        }

        if coordinator.mode?.usesLiveActivities == true {
            replyStatus
        } else {
            appIcons
        }

        Section("Windows and Startup") {
            Toggle("Keep Main Window on Top", isOn: Binding(
                get: { coordinator.alwaysOnTop },
                set: { if $0 != coordinator.alwaysOnTop { coordinator.toggleAlwaysOnTop() } }
            ))
            Toggle("Show Main Window at Launch", isOn: $hideWindowAtLaunch.inverted)
            loginItem
        }
    }

    private func chat(_ mode: ChatMode) -> some View {
        Section {
            ChatViewPicker(coordinator: coordinator, current: mode)
                .pickerStyle(.segmented)

            if mode == .native {
                HStack(spacing: 10) {
                    ForEach(LLMProvider.allCases) { provider in
                        SettingsChoice(title: mode.settingsProviderName(provider),
                                       selected: coordinator.activeProvider == provider) {
                            coordinator.switchProvider(to: provider)
                        } artwork: {
                            ProviderMark(provider: provider, size: 28)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Provider")
                .disabled(locked)
                connection
            } else {
                Picker("Website", selection: Binding(
                    get: { coordinator.activeProvider },
                    set: { coordinator.switchProvider(to: $0) }
                )) {
                    ForEach(LLMProvider.allCases) { provider in
                        Text(mode.settingsProviderName(provider)).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(locked)
            }
        } header: {
            Text("Chat")
        } footer: {
            if mode == .native {
                Text("Thinspace keeps a draft for each provider while the app is open.")
            } else {
                Text("Each website has its own sign-in. Thinspace asks before discarding a draft when you switch websites.")
            }
        }
    }

    private var connection: some View {
        let status = coordinator.native.info.availability
        return LabeledContent {
            Button("Setup and Connections…") { coordinator.showSetup() }
                .disabled(locked)
        } label: {
            HStack(spacing: 6) {
                switch status {
                case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                case .checking: ProgressView().controlSize(.mini).accessibilityHidden(true)
                default: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                }
                Text(coordinator.native.provider.cliName)
            }
            Text(status.label)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var replyStatus: some View {
        Section {
            Toggle("Show Live Activities", isOn: $liveActivities)
                .onChange(of: liveActivities) { _, enabled in
                    if !enabled { coordinator.replyActivity?.dismiss() }
                }
            if liveActivities, let activity = coordinator.replyActivity {
                LabeledContent {
                    Button("Test Live Activity") { coordinator.testReplyActivity() }
                        .accessibilityIdentifier("TestReplyActivity")
                        .disabled(activity.turn != nil || coordinator.native.generating)
                } label: {
                    activityPreviewLabel(activity)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let problem = activity.problem {
                    Label(problem.message, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        } header: {
            Text("Menu Bar")
        } footer: {
            Text("See silent reply updates when you switch apps or minimize Thinspace. An open Chat Bar keeps the activity hidden.")
        }
    }

    private var appIcons: some View {
        Section {
            Toggle("Show Dock Icon", isOn: $hideDockIcon.inverted)
                .onChange(of: hideDockIcon) { _, hidden in
                    NSApp.setActivationPolicy(hidden ? .accessory : .regular)
                    if hidden { showMenuBarIcon = true }
                }

            Toggle("Show Menu Bar Icon", isOn: $showMenuBarIcon)
                .onChange(of: showMenuBarIcon) { _, shown in
                    if !shown, hideDockIcon {
                        hideDockIcon = false
                        NSApp.setActivationPolicy(.regular)
                    }
                }
        } header: {
            Text("Dock and Menu Bar")
        } footer: {
            Text("Thinspace keeps at least one icon visible so you can always reopen it.")
        }
    }

    private var loginItem: some View {
        Group {
            Toggle("Launch at Login", isOn: Binding(
                get: { loginStatus.hasLoginItem },
                set: applyLaunchAtLogin
            ))
            .onAppear(perform: refreshLoginStatus)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshLoginStatus()
            }
            .alert("Couldn’t Change Login Item", isPresented: Binding(
                get: { loginItemProblem != nil },
                set: { if !$0 { loginItemProblem = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(loginItemProblem ?? "")
            }

            if loginStatus == .requiresApproval {
                LabeledContent("Login item needs approval") {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
        }
    }

    private func activityPreviewLabel(_ activity: NativeReplyActivity) -> Text {
        if let event = activity.current {
            let provider = event.provider.nativeName
            switch event.phase {
            case .loading: return Text("\(provider) · Responding…")
            case .ready: return Text("\(provider) · Reply ready")
            case .failed: return Text("\(provider) · Reply failed")
            case .stopped: return Text("\(provider) · Reply stopped")
            }
        }
        if coordinator.native.generating {
            return Text("Test after the current reply finishes.")
        }
        if activity.turn != nil {
            return Text("Switch apps now to see the preview.")
        }
        return Text("Start a five-second test, then switch apps.")
    }

    private func refreshLoginStatus() {
        loginStatus = SMAppService.mainApp.status
    }

    private func applyLaunchAtLogin(_ enable: Bool) {
        let service = SMAppService.mainApp
        defer { refreshLoginStatus() }
        guard enable != service.status.hasLoginItem else { return }
        do {
            if enable { try service.register() }
            else { try service.unregister() }
        } catch {
            loginItemProblem = error.localizedDescription
        }
    }
}

private extension SMAppService.Status {
    /// A pending item is registered. macOS still needs the user to approve
    /// it, and they can remove it here without granting that approval.
    var hasLoginItem: Bool { self == .enabled || self == .requiresApproval }
}
