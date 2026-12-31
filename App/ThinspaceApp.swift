//
//  ThinspaceApp.swift
//  Thinspace
//
//  Created by alexcding on 2025-12-13.
//

import SwiftUI
import KeyboardShortcuts
import AppKit

// MARK: - Keyboard Shortcut Definition

extension KeyboardShortcuts.Name {
    static let bringToFront = Self(
        "bringToFront",
        initial: .init(.space, modifiers: [.option])
    )
}

// MARK: - Main App

@main
enum ThinspaceEntry {
    @MainActor static func main() {
        if AgentAttachmentTool.runIfRequested() { return }
        let release = "com.0ssamaak0.thinspace"
        let preview = release + ".preview"
        let candidate = release + ".candidate"
        let prism = release + ".prism"
        let parent = [preview: release, candidate: preview, prism: candidate, release + ".studio": prism]
        if ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil,
           let identifier = Bundle.main.bundleIdentifier, let source = parent[identifier],
           let previous = UserDefaults(suiteName: source) {
            seedPreview(from: previous, into: .standard, includeWebView: source == candidate || source == prism)
        }
        ThinspaceApp.main()
    }

    /// Local previews have separate identities for ActivityKit. Older previews
    /// only inherit CLI choices. Later preview builds also inherit the last
    /// website and the layout preferences for each chat view.
    /// Never copy site data, sign-ins or the welcome flag across builds.
    @MainActor static func seedPreview(from previous: UserDefaults, into defaults: UserDefaults,
                                       includeWebView: Bool = false) {
        guard defaults.object(forKey: ChatMode.key) == nil,
              let mode = previous.string(forKey: ChatMode.key).flatMap(ChatMode.init(rawValue:)),
              mode == .native || includeWebView else { return }
        var keys = [NativeComposer.providerKey, UserDefaultsKeys.nativeLiveActivities.rawValue,
                    UserDefaultsKeys.nativeTextSize.rawValue, UserDefaultsKeys.appTheme.rawValue]
        if includeWebView {
            keys.append(LLMProvider.defaultsKey)
            let layout: [UserDefaultsKeys] = [.nativePanelWidth, .panelWidth, .panelHeight,
                                              .panelPosition, .panelX, .panelY, .pageZoom]
            keys.append(contentsOf: layout.map(\.rawValue))
        }
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = previous.object(forKey: key) { defaults.set(value, forKey: key) }
        }
        for provider in LLMProvider.allCases {
            let modelKey = "cliModel.\(provider.rawValue)"
            guard let model = previous.string(forKey: modelKey), defaults.object(forKey: modelKey) == nil else { continue }
            defaults.set(model, forKey: modelKey)
            let effortKey = "cliEffort.\(provider.rawValue).\(model)"
            if let effort = previous.string(forKey: effortKey) { defaults.set(effort, forKey: effortKey) }
        }
        defaults.set(mode.rawValue, forKey: ChatMode.key)
    }
}

struct ThinspaceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Deliberately not `@State`. The global hotkey handler reads the
    /// coordinator from a Carbon callback, outside any view update, and reading
    /// a `@State` value there re-evaluates its initializer: every keypress
    /// produced a fresh coordinator, a fresh WKWebView, and another Chat Bar
    /// panel left on screen.
    private let coordinator = AppCoordinator.shared

    /// `KeyboardShortcuts.onKeyDown` appends to a shared list rather than
    /// replacing, so a second registration would fire the handler twice.
    @MainActor private static var didRegisterHotKey = false

    @AppStorage(UserDefaultsKeys.showMenuBarIcon.rawValue)
    private var showMenuBarIcon = true
    @AppStorage(ChatMode.key) private var modeID = ""

    private var menuBarVisibility: Binding<Bool> {
        let useActivities = ChatMode(rawValue: modeID)?.usesLiveActivities == true
        return Binding(
            get: { !useActivities && showMenuBarIcon },
            set: { if !useActivities { showMenuBarIcon = $0 } }
        )
    }

    var body: some Scene {
        Window(AppCoordinator.Constants.mainWindowTitle, id: AppCoordinator.Constants.mainWindowIdentifier) {
            MainWindowView(coordinator: coordinator)
                .onOpenURL { coordinator.openReply($0) }
                .frame(
                    minWidth: Constants.mainWindowMinWidth,
                    minHeight: Constants.mainWindowMinHeight
                )
        }
        .defaultSize(
            width: Constants.mainWindowDefaultWidth,
            height: Constants.mainWindowDefaultHeight
        )
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(before: .help) {
                Button("What’s New in Thinspace 2.0") { coordinator.showWhatsNew() }
                    .disabled(!coordinator.canShowWhatsNew)
                Divider()
            }
            CommandGroup(replacing: .newItem) {
                Group {
                    Button {
                        coordinator.openNewChat()
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(coordinator.interfaceLocked || !coordinator.capabilities.contains(.newChat))

                    Button {
                        coordinator.togglePrivateChat()
                    } label: {
                        Label(coordinator.privateChatTitle,
                              systemImage: "eye.slash")
                    }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(coordinator.interfaceLocked || !coordinator.capabilities.contains(.privateChat))

                    Button {
                        coordinator.toggleSidebar()
                    } label: {
                        Label(coordinator.isNative
                              ? (coordinator.native.showingHistory ? "Hide Chat History" : "Show Chat History")
                              : "Toggle Sidebar",
                              systemImage: "sidebar.left")
                    }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!coordinator.capabilities.contains(.sidebar) || (coordinator.isNative && coordinator.isPrivate))

                    if coordinator.capabilities.contains(.newProject) {
                        Divider()

                        Button {
                            coordinator.openNewProject()
                        } label: {
                            Label("New Project", systemImage: "folder.badge.plus")
                        }
                    }

                    if coordinator.capabilities.contains(.projects) {
                        Button {
                            coordinator.openProjects()
                        } label: {
                            Label("Projects", systemImage: "folder")
                        }
                    }

                    if coordinator.capabilities.contains(.claudeCode) {
                        Button {
                            coordinator.openClaudeCode()
                        } label: {
                            Label("Claude Code", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }

                    if coordinator.capabilities.contains(.providerSettings) {
                        Button {
                            coordinator.openProviderSettings()
                        } label: {
                            Label(
                                "\(coordinator.activeProvider.displayName) Settings",
                                systemImage: "gearshape"
                            )
                        }
                    }
                }
                .disabled(coordinator.showingSetup || coordinator.showingWelcome || coordinator.isConfirmingProviderSwitch)
            }

            CommandGroup(after: .textEditing) {
                Group {
                    if coordinator.mode == .web {
                        Button {
                            coordinator.showFindBar()
                        } label: {
                            Label("Find on Page", systemImage: "magnifyingglass")
                        }
                        .keyboardShortcut("f", modifiers: .command)

                        Button("Find Next") {
                            coordinator.findAgain(forward: true)
                        }
                        .keyboardShortcut("g", modifiers: .command)

                        Button("Find Previous") {
                            coordinator.findAgain(forward: false)
                        }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                    } else if coordinator.isNative {
                        Button("Search Chats", systemImage: "magnifyingglass") { coordinator.searchNativeChats() }
                            .keyboardShortcut("f", modifiers: .command)
                            .disabled(coordinator.isPrivate)
                    }
                }
                .disabled(coordinator.showingSetup || coordinator.showingWelcome || coordinator.isConfirmingProviderSwitch)
            }

            CommandMenu("Provider") {
                ProviderMenuItems(coordinator: coordinator, includeShortcuts: true)
            }

            CommandGroup(after: .toolbar) {
                Group {
                    if coordinator.isNative && coordinator.native.presented {
                        Button("Open in Main Window", systemImage: "macwindow") {
                            coordinator.expandToMainWindow()
                        }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])

                        Divider()
                    }

                    if coordinator.mode == .web {
                        Button {
                            coordinator.goBack()
                        } label: {
                            Label("Back", systemImage: "chevron.left")
                        }
                        .keyboardShortcut("[", modifiers: .command)
                        .disabled(!coordinator.canGoBack)

                        Button {
                            coordinator.goForward()
                        } label: {
                            Label("Forward", systemImage: "chevron.right")
                        }
                        .keyboardShortcut("]", modifiers: .command)
                        .disabled(!coordinator.canGoForward)

                        Button {
                            coordinator.goHome()
                        } label: {
                            Label("Go Home", systemImage: "house")
                        }
                        .keyboardShortcut("h", modifiers: [.command, .shift])

                        Divider()
                    }

                    Button {
                        coordinator.reload()
                    } label: {
                        Label(coordinator.isNative ? "Refresh Models" : "Reload Page", systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(coordinator.mode == nil || coordinator.interfaceLocked)

                    if coordinator.mode == .web {
                        Button {
                            coordinator.showDownloads()
                        } label: {
                            Label("Downloads", systemImage: "arrow.down.circle")
                        }
                    }

                    Divider()

                    Toggle(isOn: Binding(
                        get: { coordinator.alwaysOnTop },
                        set: { if $0 != coordinator.alwaysOnTop { coordinator.toggleAlwaysOnTop() } }
                    )) {
                        Label("Always on Top", systemImage: "pin")
                    }
                    .keyboardShortcut("t", modifiers: [.command, .shift])

                    Divider()

                    Button {
                        coordinator.zoomIn()
                    } label: {
                        Label(coordinator.isNative ? "Increase Text Size" : "Zoom In", systemImage: "plus.magnifyingglass")
                    }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(coordinator.mode == nil)

                    Button {
                        coordinator.zoomOut()
                    } label: {
                        Label(coordinator.isNative ? "Decrease Text Size" : "Zoom Out", systemImage: "minus.magnifyingglass")
                    }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(coordinator.mode == nil)

                    Button {
                        coordinator.resetZoom()
                    } label: {
                        Label(coordinator.isNative ? "Reset Text Size" : "Actual Size", systemImage: "1.magnifyingglass")
                    }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(coordinator.mode == nil)
                }
                .disabled(coordinator.showingSetup || coordinator.showingWelcome || coordinator.isConfirmingProviderSwitch)
            }
        }

        Settings {
            SettingsView(coordinator: coordinator)
        }
        .windowResizability(.contentSize)
        .defaultSize(
            width: SettingsLayout.width,
            height: SettingsLayout.defaultHeight
        )

        MenuBarExtra(isInserted: menuBarVisibility) {
            MenuBarView(coordinator: coordinator)
        } label: {
            Image(Constants.menuBarIcon)
                .renderingMode(.template)
                .accessibilityLabel("Thinspace")
        }
        .menuBarExtraStyle(.menu)
    }

    init() {
        // The theme is applied in `AppDelegate.applicationDidFinishLaunching`,
        // not here: `NSApp` does not exist yet when SwiftUI initializes this
        // value.
        SelectionCaptureService.shared.syncWithPreference()

        if !Self.didRegisterHotKey {
            Self.didRegisterHotKey = true
            KeyboardShortcuts.onKeyDown(for: .bringToFront) {
                AppCoordinator.shared.toggleChatBar()
            }
        }
    }

}

// MARK: - Constants

extension ThinspaceApp {
    struct Constants {
        static let mainWindowMinWidth: CGFloat = 400
        static let mainWindowMinHeight: CGFloat = 300
        static let mainWindowDefaultWidth: CGFloat = 1000
        static let mainWindowDefaultHeight: CGFloat = 700

        /// Template image set in the asset catalog, not an SF Symbol: the mark
        /// is redrawn for menu bar size rather than scaled from the app icon.
        static let menuBarIcon = "MenuBarIcon"
        static let hideWindowDelay: TimeInterval = 0.1
    }
}
