//
//  AppDelegate.swift
//  Thinspace
//

import AppKit

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var nativeZoomMonitor: Any?
    private var endingReply = false

    /// Launch visibility lives here rather than in the SwiftUI scene: the
    /// menu bar icon can now be hidden, so nothing in the scene tree is
    /// guaranteed to appear at launch. NSApplication invokes this callback
    /// itself, so `NSApp` is non-nil — safe against the macOS 27 launch-order
    /// trap documented on `AppTheme.apply()`.
    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard

        // Self-heal hand-edited defaults: with the Dock icon hidden, the menu
        // bar icon is the only way to reach the app, so it must stay visible.
        let showMenuBarIcon = (defaults.object(
            forKey: UserDefaultsKeys.showMenuBarIcon.rawValue
        ) as? Bool) ?? true
        let hideDockIcon = defaults.bool(forKey: UserDefaultsKeys.hideDockIcon.rawValue)
        if !showMenuBarIcon, hideDockIcon {
            defaults.set(true, forKey: UserDefaultsKeys.showMenuBarIcon.rawValue)
        }

        configureLaunchVisibility()

        if #available(macOS 27.3, *), ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil {
            let coordinator = AppCoordinator.shared
            let driver = SystemReplyActivity(clearInterrupted: coordinator.isNative)
            coordinator.attachReplyActivity(NativeReplyActivity(driver: driver))
        }

        // Consume native zoom before a focused text view handles the key.
        // The nonactivating Chat Bar can also lack an active app menu.
        nativeZoomMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.contains(.command) else { return event }
            return AppCoordinator.shared.handleNativeZoom(event) ? nil : event
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Open the shared main window when the Dock icon is clicked, including
        // when the Chat Bar is the only visible app window.
        NotificationCenter.default.post(name: .openMainWindow, object: nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication
    ) -> Bool {
        // Showing the Chat Bar deliberately orders out the main SwiftUI window.
        // AppKit does not count its floating NSPanel as an ordinary application
        // window, so without this override it schedules process termination just
        // as the panel is presented. Keep the menu bar app and global shortcut
        // alive until the user explicitly chooses Quit.
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if endingReply { return .terminateLater }
        guard let status = AppCoordinator.shared.replyActivity else { return .terminateNow }
        guard status.needsCleanup else {
            // A foreground turn has no system activity. Forget it before the
            // windows close so quitting cannot start a background update.
            status.dismiss()
            return .terminateNow
        }
        // Ending a Live Activity is asynchronous. Once willTerminate runs the
        // app would exit before the system received the dismissal.
        endingReply = true
        let cleanup = status.prepareForTermination()
        AppCoordinator.shared.native.stop()
        // terminateLater runs the modal loop, potentially inside a main queue
        // callback. Both completion and timeout must run in that loop.
        RunLoop.main.add(Timer(timeInterval: 1, target: self, selector: #selector(finishTermination),
                               userInfo: nil, repeats: false), forMode: .modalPanel)
        Task.detached { [weak self] in
            await cleanup.value
            RunLoop.main.perform(inModes: [.modalPanel]) { [weak self] in
                MainActor.assumeIsolated { self?.finishTermination() }
            }
        }
        return .terminateLater
    }

    @objc private func finishTermination() {
        guard endingReply else { return }
        endingReply = false
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let nativeZoomMonitor { NSEvent.removeMonitor(nativeZoomMonitor) }
        AppCoordinator.shared.native.stop()
        AppCoordinator.shared.native.clearTemporaryFiles()
    }

    private func configureLaunchVisibility() {
        AppTheme.current.apply()

        let defaults = UserDefaults.standard
        guard let mode = defaults.string(forKey: ChatMode.key).flatMap(ChatMode.init(rawValue:)) else {
            NSApp.setActivationPolicy(.regular)
            return
        }
        let hideWindowAtLaunch = defaults.bool(
            forKey: UserDefaultsKeys.hideWindowAtLaunch.rawValue
        )
        let hideDockIcon = !mode.usesLiveActivities && defaults.bool(forKey: UserDefaultsKeys.hideDockIcon.rawValue)

        guard hideDockIcon || hideWindowAtLaunch else {
            NSApp.setActivationPolicy(.regular)
            return
        }

        NSApp.setActivationPolicy(hideDockIcon ? .accessory : .regular)
        guard hideWindowAtLaunch else { return }

        DispatchQueue.main.asyncAfter(
            deadline: .now() + ThinspaceApp.Constants.hideWindowDelay
        ) {
            MainActor.assumeIsolated {
                AppCoordinator.mainWindow()?.orderOut(nil)
                // Let the preload finish so the first summon is ready. Hidden
                // launches use the same background grace period as other hides.
                AppCoordinator.shared.webSession?.updateSessionVisibility()
            }
        }
    }
}
