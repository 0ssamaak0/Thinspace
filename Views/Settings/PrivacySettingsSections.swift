//
//  PrivacySettingsSections.swift
//  Thinspace
//

import SwiftUI
import AppKit

struct PrivacySettingsSections: View {
    let coordinator: AppCoordinator
    @Binding var isClearing: Bool

    @AppStorage(UserDefaultsKeys.captureSelectedText.rawValue)
    private var captureSelectedText = false
    @State private var isAccessibilityTrusted = false
    @State private var showingResetAlert = false
    @State private var workspaceError: String?

    var body: some View {
        textCapture

        switch coordinator.mode {
        case .web: websitePrivacy
        case .native: nativePrivacy
        case nil: EmptyView()
        }
    }

    private var textCapture: some View {
        Section {
            Toggle("Capture Selected Text from Other Apps", isOn: $captureSelectedText)
                .onChange(of: captureSelectedText) { _, enabled in
                    SelectionCaptureService.shared.syncWithPreference()
                    // Only an explicit opt-in can show the system permission prompt.
                    if enabled {
                        isAccessibilityTrusted = SelectionCaptureService.shared.requestPermission()
                    } else {
                        isAccessibilityTrusted = false
                        coordinator.webSession?.cancelPendingComposerActions()
                    }
                }
                .onAppear(perform: refreshAccessibilityStatus)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    refreshAccessibilityStatus()
                }

            if captureSelectedText {
                if isAccessibilityTrusted {
                    Label("Accessibility access granted", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent {
                        Button("Open System Settings…") {
                            SelectionCaptureService.shared.openAccessibilitySettings()
                        }
                    } label: {
                        Label("Accessibility access required", systemImage: "exclamationmark.triangle")
                    }
                }
            }
        } header: {
            Text("Text Capture")
        } footer: {
            switch coordinator.mode {
            case .native:
                Text("An empty Chat Bar can quote the selection with its app and document name. Click the quote to edit or remove it. Requires Accessibility access.")
            case .web:
                Text("The Chat Bar can insert the selection, app and document name into a supported website editor. Existing drafts and attachments are skipped. Requires Accessibility access.")
            case nil:
                Text("The Chat Bar can quote the selection with its app and document name. Requires Accessibility access.")
            }
        }
    }

    private func refreshAccessibilityStatus() {
        isAccessibilityTrusted = captureSelectedText && SelectionCaptureService.shared.isTrusted
    }

    private var websitePrivacy: some View {
        Section {
            LabeledContent {
                if isClearing {
                    ProgressView("Resetting…").controlSize(.small)
                } else {
                    Button("Reset…", role: .destructive) { showingResetAlert = true }
                        .disabled(coordinator.interfaceLocked)
                        .accessibilityLabel("Reset Website Data")
                }
            } label: {
                Label("Reset Website Data", systemImage: "globe")
            }
            .alert("Reset Website Data?", isPresented: $showingResetAlert) {
                Button("Cancel", role: .cancel) {}
                Button("Reset", role: .destructive, action: clearWebsiteData)
            } message: {
                Text("You’ll be signed out of Claude, Gemini, and ChatGPT in Thinspace on this Mac. Any unsent website draft will be lost.")
            }
            .onDisappear { showingResetAlert = false }
        } header: {
            Text("Website Data")
        } footer: {
            Text("Signs you out and clears local website data for all three providers on this Mac.")
        }
    }

    @ViewBuilder private var nativePrivacy: some View {
        Section {
            LabeledContent {
                Button("Open in Finder", systemImage: "folder", action: openWorkspace)
            } label: {
                Text("Workspace")
                Text((coordinator.native.catalog.workspace.root.path as NSString).abbreviatingWithTildeInPath)
                    .textSelection(.enabled)
            }
            .alert("Couldn’t Open Workspace", isPresented: Binding(
                get: { workspaceError != nil },
                set: { if !$0 { workspaceError = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(workspaceError ?? "")
            }
            .onDisappear { workspaceError = nil }
        } header: {
            Text("Chats and Files")
        } footer: {
            Text("Deleting a chat from the sidebar removes its local transcript. Generated files stay in the workspace.")
        }

        Section {
            LabeledContent {
                Text("⇧⌘N").foregroundStyle(.secondary).accessibilityLabel("Shift Command N")
            } label: {
                Label("Temporary Chat", systemImage: "eye.slash")
            }
        } footer: {
            Text("Thinspace keeps Temporary Chats out of your history. The provider or its command-line tool may still save messages. Files you save separately are kept.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func openWorkspace() {
        let workspace = coordinator.native.catalog.workspace
        do {
            try workspace.prepare()
            if !NSWorkspace.shared.open(workspace.root) {
                workspaceError = "Finder couldn’t open \(workspace.root.path)."
            }
        } catch {
            workspaceError = error.localizedDescription
        }
    }

    private func clearWebsiteData() {
        guard coordinator.mode == .web, !isClearing else { return }
        isClearing = true
        coordinator.webViewModel.clearAllWebsiteData {
            isClearing = false
        }
    }
}
