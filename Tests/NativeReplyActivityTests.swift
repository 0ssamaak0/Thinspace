import ActivityKit
import AppKit
import Foundation
import XCTest
@testable import Thinspace

private actor ReplyRecorder: ReplyActivityDriver {
    var events: [NativeReplyEvent] = []
    var dismissals = 0
    var failure: ReplyActivityProblem?

    func setFailure(_ error: ReplyActivityProblem?) { failure = error }
    func show(_ event: NativeReplyEvent) async throws -> Bool {
        events.append(event)
        if let failure { throw failure }
        return true
    }
    func dismiss() async { dismissals += 1 }
}

@MainActor
final class NativeReplyActivityTests: XCTestCase {
    private func update(_ phase: ReplyPhase, replacing event: NativeReplyEvent? = nil) -> NativeReplyEvent {
        NativeReplyEvent(turnID: event?.turnID ?? UUID(), chatID: event?.chatID ?? UUID(),
                         provider: .chatgpt, phase: phase)
    }

    func testEmbeddedWidgetAndReplyLinksBelongToThisBuild() throws {
        let app = Bundle.main
        let bundleID = try XCTUnwrap(app.bundleIdentifier)
        let scheme = ReplyActivityLink.scheme
        XCTAssertEqual(bundleID, "com.0ssamaak0." + scheme)
        XCTAssertEqual(app.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool, true)
        let types = try XCTUnwrap(app.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        XCTAssertEqual(types.first?["CFBundleURLSchemes"] as? [String], [scheme])
        let plugins = try XCTUnwrap(app.builtInPlugInsURL)
        let extensionBundle = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("ThinspaceLiveActivity.appex")))
        let mark = try XCTUnwrap(extensionBundle.image(forResource: "MenuBarIcon"))
        XCTAssertEqual(mark.size, CGSize(width: 18, height: 18))
        XCTAssertEqual(app.image(forResource: "MenuBarIcon")?.size, mark.size)
        XCTAssertTrue(mark.isTemplate)
        let ring = try XCTUnwrap(extensionBundle.image(forResource: "ReplyArc"))
        XCTAssertNotNil(ring.withSymbolConfiguration(.init(pointSize: 16, weight: .regular)))
        XCTAssertNil(extensionBundle.image(forResource: "WelcomeIcon"))
        XCTAssertNil(extensionBundle.image(forResource: "WelcomeLandscape"))
        XCTAssertEqual(extensionBundle.bundleIdentifier, bundleID + ".liveactivity")
        XCTAssertEqual(extensionBundle.object(forInfoDictionaryKey: "ThinspaceReplyScheme") as? String, scheme)
        XCTAssertEqual(extensionBundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                       app.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    func testSystemDenialsGiveActionableFeedback() throws {
        guard #available(macOS 27.3, *) else { throw XCTSkip("Requires macOS 27.3") }
        let cases: [(ActivityAuthorizationError, ReplyActivityProblem)] = [
            (.denied, .disabled), (.visibility, .visibility), (.globalMaximumExceeded, .limit),
            (.targetMaximumExceeded, .limit), (.unsupportedTarget, .unavailable)
        ]
        for (error, expected) in cases {
            XCTAssertEqual(ReplyActivityProblem.classify(error, conflictingBuild: false), expected)
        }
        XCTAssertEqual(ReplyActivityProblem.classify(ActivityAuthorizationError.unsupportedTarget,
                                                     conflictingBuild: true), .conflictingBuild)
    }

    func testPrismPreviewPreservesLegacyChoiceAndShowsItsOwnWelcome() throws {
        let oldID = "Thinspace.Tests.Candidate." + UUID().uuidString
        let newID = "Thinspace.Tests.Prism." + UUID().uuidString
        let previous = try XCTUnwrap(UserDefaults(suiteName: oldID))
        let preview = try XCTUnwrap(UserDefaults(suiteName: newID))
        defer {
            previous.removePersistentDomain(forName: oldID)
            preview.removePersistentDomain(forName: newID)
        }
        previous.set("web", forKey: ChatMode.key)
        previous.set("claude", forKey: LLMProvider.defaultsKey)
        previous.set(true, forKey: UserDefaultsKeys.hasSeenWelcome20.rawValue)
        previous.set("cookie", forKey: "webData")
        previous.set(516, forKey: UserDefaultsKeys.nativePanelWidth.rawValue)
        previous.set(680, forKey: UserDefaultsKeys.panelWidth.rawValue)
        previous.set(true, forKey: UserDefaultsKeys.captureSelectedText.rawValue)
        preview.set(622, forKey: UserDefaultsKeys.panelWidth.rawValue)
        ThinspaceEntry.seedPreview(from: previous, into: preview, includeWebView: true)
        XCTAssertEqual(preview.string(forKey: ChatMode.key), "web")
        XCTAssertEqual(preview.string(forKey: LLMProvider.defaultsKey), "claude")
        XCTAssertNil(preview.object(forKey: "webData"))
        XCTAssertNil(preview.object(forKey: UserDefaultsKeys.captureSelectedText.rawValue))
        XCTAssertEqual(preview.integer(forKey: UserDefaultsKeys.nativePanelWidth.rawValue), 516)
        XCTAssertEqual(preview.integer(forKey: UserDefaultsKeys.panelWidth.rawValue), 622)
        XCTAssertNil(preview.object(forKey: UserDefaultsKeys.hasSeenWelcome20.rawValue))
        previous.set("native", forKey: ChatMode.key)
        ThinspaceEntry.seedPreview(from: previous, into: preview, includeWebView: true)
        XCTAssertEqual(preview.string(forKey: ChatMode.key), "web")
    }

    func testLocalPreviewKeepsOnlyNativeChoicesOnce() throws {
        let oldID = "Thinspace.Tests.Live.source." + UUID().uuidString
        let newID = "Thinspace.Tests.Live.preview." + UUID().uuidString
        let previous = try XCTUnwrap(UserDefaults(suiteName: oldID))
        let preview = try XCTUnwrap(UserDefaults(suiteName: newID))
        defer {
            previous.removePersistentDomain(forName: oldID)
            preview.removePersistentDomain(forName: newID)
        }
        previous.set("web", forKey: ChatMode.key)
        ThinspaceEntry.seedPreview(from: previous, into: preview)
        XCTAssertNil(preview.string(forKey: ChatMode.key))
        previous.set("native", forKey: ChatMode.key)
        previous.set("gemini", forKey: NativeComposer.providerKey)
        previous.set("sample", forKey: "cliModel.gemini")
        previous.set("high", forKey: "cliEffort.gemini.sample")
        previous.set("secret", forKey: "unrelated")
        previous.set(false, forKey: UserDefaultsKeys.nativeLiveActivities.rawValue)
        ThinspaceEntry.seedPreview(from: previous, into: preview)
        XCTAssertEqual(preview.string(forKey: ChatMode.key), "native")
        XCTAssertEqual(preview.string(forKey: NativeComposer.providerKey), "gemini")
        XCTAssertEqual(preview.string(forKey: "cliModel.gemini"), "sample")
        XCTAssertEqual(preview.string(forKey: "cliEffort.gemini.sample"), "high")
        XCTAssertEqual(preview.object(forKey: UserDefaultsKeys.nativeLiveActivities.rawValue) as? Bool, false)
        XCTAssertNil(preview.string(forKey: "unrelated"))
        preview.set("claude", forKey: NativeComposer.providerKey)
        ThinspaceEntry.seedPreview(from: previous, into: preview)
        XCTAssertEqual(preview.string(forKey: NativeComposer.providerKey), "claude")
        XCTAssertEqual(previous.string(forKey: NativeComposer.providerKey), "gemini")
    }

    func testRepliesReadInPlaceNeverStartAnActivityOrReappearLater() async throws {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        for phase in [ReplyPhase.ready, .failed, .stopped] {
            status.setChatVisible(true)
            let event = update(.loading)
            status.receive(event)
            XCTAssertEqual(status.turn, event)
            XCTAssertNil(status.current)
            XCTAssertFalse(status.needsCleanup)
            XCTAssertNil(status.chatID(for: try XCTUnwrap(ReplyActivityLink.url(for: event.turnID))))
            status.receive(update(phase, replacing: event))
            status.setChatVisible(false)
            XCTAssertNil(status.turn)
        }
        await status.finishPendingChanges()
        let events = await recorder.events
        let dismissals = await recorder.dismissals
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(dismissals, 0)
    }

    func testLeavingAndReturningDuringOneReplyShowsOnlyWhileAway() async throws {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        let event = update(.loading)
        let link = try XCTUnwrap(ReplyActivityLink.url(for: event.turnID))
        status.setChatVisible(true)
        status.receive(event)
        for _ in 0..<2 {
            status.setChatVisible(false)
            status.setChatVisible(false)
            await status.finishPendingChanges()
            XCTAssertEqual(status.current, event)
            XCTAssertEqual(status.chatID(for: link), event.chatID)
            status.setChatVisible(true)
            status.setChatVisible(true)
            await status.finishPendingChanges()
            XCTAssertFalse(status.needsCleanup)
            XCTAssertNil(status.chatID(for: link))
        }
        status.setChatVisible(false)
        let ready = update(.ready, replacing: event)
        status.receive(ready)
        await status.finishPendingChanges()
        XCTAssertEqual(status.current, ready)
        status.setChatVisible(true)
        status.setChatVisible(false)
        await status.finishPendingChanges()
        XCTAssertNil(status.turn)
        XCTAssertNil(status.current)
        let events = await recorder.events
        let dismissals = await recorder.dismissals
        XCTAssertEqual(events, [event, event, event, ready])
        XCTAssertEqual(dismissals, 3)
    }

    func testRapidFocusReversalInvalidatesQueuedWorkForTheSameTurn() async {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        let event = update(.loading)
        status.receive(event)
        status.setChatVisible(true)
        status.setChatVisible(false)
        await status.finishPendingChanges()
        let events = await recorder.events
        XCTAssertEqual(events, [event])
        status.setChatVisible(true)
        status.receive(update(.ready, replacing: event))
        status.setChatVisible(false)
        await status.finishPendingChanges()
        XCTAssertFalse(status.needsCleanup)
        let result = await recorder.events
        XCTAssertEqual(result, [event])
    }

    func testForegroundTurnIsForgottenOnDismissalAndLateEventsCannotReplaceIt() async {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        status.setChatVisible(true)
        let old = update(.loading)
        status.receive(old)
        status.dismiss()
        status.setChatVisible(false)
        XCTAssertNil(status.current)
        status.setChatVisible(true)
        let next = update(.loading)
        status.receive(next)
        status.receive(update(.ready, replacing: old))
        status.setChatVisible(false)
        await status.finishPendingChanges()
        let events = await recorder.events
        XCTAssertEqual(events, [next])
        status.dismiss()
        await status.finishPendingChanges()
    }

    func testSettingsPreviewCannotReplaceAnActualReply() async throws {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        let id = UUID()
        status.test(provider: .gemini, chatID: id, loadingDuration: .milliseconds(5))
        for _ in 0..<100 where status.current?.phase == .loading { try await Task.sleep(for: .milliseconds(5)) }
        await status.finishPendingChanges()
        XCTAssertEqual(status.current?.phase, .ready)
        XCTAssertEqual(status.current?.chatID, id)
        XCTAssertEqual(status.current?.provider, .gemini)
        status.dismiss()
        await status.finishPendingChanges()
        status.test(provider: .claude, chatID: id, loadingDuration: .milliseconds(15))
        await status.finishPendingChanges()
        let real = update(.loading)
        status.receive(real)
        status.test(provider: .gemini, chatID: id)
        try await Task.sleep(for: .milliseconds(40))
        await status.finishPendingChanges()
        XCTAssertEqual(status.current, real)
        let events = await recorder.events
        XCTAssertEqual(events.map(\.phase), [.loading, .ready, .loading, .loading])
        status.dismiss()
        await status.finishPendingChanges()
    }

    func testSettingsPreviewAlsoWaitsForTheUserToLeave() async throws {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        status.setChatVisible(true)
        status.test(provider: .claude, chatID: UUID(), loadingDuration: .milliseconds(5))
        for _ in 0..<100 where status.turn != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(status.turn)
        status.setChatVisible(false)
        await status.finishPendingChanges()
        let quiet = await recorder.events
        XCTAssertTrue(quiet.isEmpty)

        status.setChatVisible(true)
        status.test(provider: .claude, chatID: UUID(), loadingDuration: .milliseconds(5))
        XCTAssertNil(status.current)
        status.setChatVisible(false)
        for _ in 0..<100 where status.current?.phase == .loading { try await Task.sleep(for: .milliseconds(5)) }
        await status.finishPendingChanges()
        let events = await recorder.events
        XCTAssertEqual(events.map(\.phase), [.loading, .ready])
        status.setChatVisible(true)
        await status.finishPendingChanges()
        XCTAssertFalse(status.needsCleanup)
    }

    func testReplyStatusDoesNotContainConversationData() throws {
        if #available(macOS 27.3, *) {
            XCTAssertTrue(ChatMode.native.usesLiveActivities)
            let id = UUID()
            let data = try JSONEncoder().encode(ReplyActivityAttributes(provider: "claude", turnID: id))
            let attributes = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
            XCTAssertEqual(attributes, ["provider": "claude", "turnID": id.uuidString])
            for phase in [ReplyPhase.loading, .ready, .failed, .stopped] {
                let state = try JSONEncoder().encode(ReplyActivityAttributes.ContentState(phase: phase))
                XCTAssertEqual(try JSONSerialization.jsonObject(with: state) as? [String: String],
                               ["phase": phase.rawValue])
            }
        } else {
            XCTAssertFalse(ChatMode.native.usesLiveActivities)
        }
        XCTAssertFalse(ChatMode.web.usesLiveActivities)
    }

    func testTapsRequireTheCurrentlyDisplayedTurn() async throws {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        let event = update(.loading)
        status.receive(event)
        let link = try XCTUnwrap(ReplyActivityLink.url(for: event.turnID))
        XCTAssertEqual(status.chatID(for: link), event.chatID)
        for bad in ["thinspace.other://reply/\(event.turnID)", "\(ReplyActivityLink.scheme)://reply/\(UUID())", "https://reply/\(event.turnID)",
                    "\(ReplyActivityLink.scheme)://other/\(event.turnID)", "\(link)?user=text", "\(link)#fake",
                    "\(ReplyActivityLink.scheme)://user@reply/\(event.turnID)"] {
            XCTAssertNil(status.chatID(for: try XCTUnwrap(URL(string: bad))))
        }
        status.receive(update(.ready, replacing: event))
        await status.finishPendingChanges()
        XCTAssertEqual(status.chatID(for: link), event.chatID)
        status.dismiss()
        await status.finishPendingChanges()
        XCTAssertNil(status.chatID(for: link))
        let count = await recorder.dismissals
        XCTAssertEqual(count, 1)
    }

    func testAReplacementIgnoresStaleCompletionsAndExpiresOnce() async throws {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder, visibleDuration: .milliseconds(20))
        let first = update(.loading)
        let second = update(.loading)
        status.receive(first)
        await status.finishPendingChanges()
        status.receive(second)
        status.receive(update(.ready, replacing: first))
        status.receive(update(.stopped, replacing: second))
        status.receive(update(.failed, replacing: second))
        await status.finishPendingChanges()
        let snapshots = await recorder.events
        XCTAssertEqual(snapshots.map(\.phase), [.loading, .loading, .stopped])
        for _ in 0..<100 where status.current != nil { try await Task.sleep(for: .milliseconds(5)) }
        await status.finishPendingChanges()
        XCTAssertNil(status.current)
        let count = await recorder.dismissals
        XCTAssertEqual(count, 1)
    }

    func testDismissingWhileWorkIsQueuedClearsBothAPendingStartAndALateReply() async {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        let first = update(.loading)
        status.receive(first)
        XCTAssertTrue(status.needsCleanup)
        status.dismiss()
        status.dismiss()
        status.receive(update(.ready, replacing: first))
        XCTAssertNil(status.current)
        await status.finishPendingChanges()
        XCTAssertFalse(status.needsCleanup)
        let count = await recorder.dismissals
        let events = await recorder.events
        XCTAssertEqual(count, 1)
        XCTAssertTrue(events.isEmpty)
    }

    func testQuittingInvalidatesTheLinkAndEndsTheActivity() async throws {
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        let event = update(.loading)
        status.receive(event)
        await status.finishPendingChanges()
        let link = try XCTUnwrap(ReplyActivityLink.url(for: event.turnID))
        let cleanup = status.prepareForTermination()
        XCTAssertNil(status.chatID(for: link))
        status.receive(update(.ready, replacing: event))
        await cleanup.value
        let sent = await recorder.events
        let count = await recorder.dismissals
        XCTAssertEqual(sent, [event])
        XCTAssertEqual(count, 1)
    }

    func testNativePreferenceDiscardingAndWebSwitchDismissActivities() async throws {
        guard #available(macOS 27.3, *) else { throw XCTSkip("Requires macOS 27.3") }
        let name = "Thinspace.Tests.Live." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(ChatMode.native.rawValue, forKey: ChatMode.key)
        defaults.set(false, forKey: UserDefaultsKeys.nativeLiveActivities.rawValue)
        let catalog = AgentCatalog(workspace: NativeWorkspace(root: root)) { _, _, _, _ in
            AgentInfo(availability: .missing)
        }
        let composer = NativeComposer(catalog: catalog, store: NativeHistory(directory: root), defaults: defaults)
        let coordinator = AppCoordinator(defaults: defaults, native: composer)
        let recorder = ReplyRecorder()
        let status = NativeReplyActivity(driver: recorder)
        coordinator.attachReplyActivity(status)
        let event = update(.loading)
        coordinator.testReplyActivity()
        composer.onReplyActivity?(event)
        XCTAssertNil(status.current)
        defaults.set(true, forKey: UserDefaultsKeys.nativeLiveActivities.rawValue)
        composer.onReplyActivity?(event)
        await status.finishPendingChanges()
        XCTAssertEqual(status.current, event)
        composer.onDiscardChat?(UUID())
        XCTAssertNotNil(status.current)
        composer.onDiscardChat?(event.chatID)
        await status.finishPendingChanges()
        XCTAssertFalse(status.needsCleanup)
        composer.onReplyActivity?(update(.loading))
        await status.finishPendingChanges()
        let web = coordinator.webViewModel
        web.navigationDidStart(web.wkWebView)
        coordinator.selectMode(.web)
        coordinator.testReplyActivity()
        composer.onReplyActivity?(update(.loading))
        await status.finishPendingChanges()
        XCTAssertNil(web.wkWebView.url)
        XCTAssertFalse(status.needsCleanup)
        let events = await recorder.events
        let count = await recorder.dismissals
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(count, 2)
    }

    func testUnavailableActivitiesNeverInterruptChatOrLeaveATappableReply() async {
        let recorder = ReplyRecorder()
        await recorder.setFailure(.conflictingBuild)
        let status = NativeReplyActivity(driver: recorder)
        let first = update(.loading)
        status.receive(first)
        await status.finishPendingChanges()
        status.receive(update(.ready, replacing: first))
        await status.finishPendingChanges()
        let attempts = await recorder.events
        XCTAssertEqual(attempts, [first])
        XCTAssertNil(status.current)
        XCTAssertEqual(status.problem, .conflictingBuild)
        await recorder.setFailure(nil)
        let second = update(.loading)
        status.receive(second)
        await status.finishPendingChanges()
        XCTAssertNil(status.problem)
        XCTAssertEqual(status.current, second)
        status.dismiss()
        await status.finishPendingChanges()
    }
}
