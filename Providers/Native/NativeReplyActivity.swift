import ActivityKit
import AppKit
import Foundation
import Observation
import OSLog

/// A UI-only signal. Keep prompts, file names, session identifiers and reply
/// text out of system status, even for an active temporary conversation.
struct NativeReplyEvent: Equatable, Sendable {
    let turnID: UUID
    let chatID: UUID
    let provider: LLMProvider
    let phase: ReplyPhase
}

extension ChatMode {
    var usesLiveActivities: Bool {
        if #available(macOS 27.3, *) { return self == .native }
        return false
    }
}

enum ReplyActivityProblem: Error, Equatable, Sendable {
    case disabled, conflictingBuild, visibility, limit, unavailable

    var message: String {
        switch self {
        case .disabled: "macOS has disabled Live Activities for Thinspace. Check System Settings and try again."
        case .conflictingBuild: "macOS selected another copy of Thinspace without Live Activity support. Open the separate preview build or update the installed copy."
        case .visibility: "macOS couldn’t start a Live Activity while Thinspace was in the background."
        case .limit: "macOS has reached its Live Activity limit. Dismiss an activity and try again."
        case .unavailable: "macOS couldn’t start the Live Activity. Reopen Thinspace and try again."
        }
    }

    @available(macOS 27.3, *)
    static func classify(_ error: Error, conflictingBuild: Bool) -> Self {
        if conflictingBuild { return .conflictingBuild }
        switch error as? ActivityAuthorizationError {
        case .denied: return .disabled
        case .visibility: return .visibility
        case .targetMaximumExceeded, .globalMaximumExceeded: return .limit
        default: return .unavailable
        }
    }
}

protocol ReplyActivityDriver: Sendable {
    func show(_ event: NativeReplyEvent) async throws -> Bool
    func dismiss() async
    func shutdown() async
}

extension ReplyActivityDriver {
    func shutdown() async { await dismiss() }
}

/// A turn can outlive several trips to the foreground. Keep the pending turn
/// separate from the short-lived ActivityKit presentation for each trip away.
@MainActor
@Observable
final class NativeReplyActivity {
    private let driver: any ReplyActivityDriver
    private let visibleDuration: Duration
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    private(set) var turn: NativeReplyEvent?
    private(set) var problem: ReplyActivityProblem?
    @ObservationIgnored private var chatVisible = false
    private var presentationID: UUID?
    private var ending: UUID?

    var current: NativeReplyEvent? { presentationID == nil ? nil : turn }
    var needsCleanup: Bool { presentationID != nil || ending != nil }

    init(driver: any ReplyActivityDriver, visibleDuration: Duration = .seconds(12)) {
        self.driver = driver
        self.visibleDuration = visibleDuration
    }

    func setChatVisible(_ visible: Bool) {
        guard chatVisible != visible else { return }
        chatVisible = visible
        guard let turn else { return }
        if visible {
            endPresentation()
            // A result seen in the app must never reappear on a later switch.
            if turn.phase != .loading { self.turn = nil }
        } else {
            present(turn)
        }
    }

    func receive(_ event: NativeReplyEvent) {
        if event.phase == .loading {
            guard turn?.turnID != event.turnID else { return }
            problem = nil
        } else {
            guard turn?.turnID == event.turnID, turn?.phase == .loading else { return }
        }
        expiry?.cancel()
        turn = chatVisible && event.phase != .loading ? nil : event
        if !chatVisible { present(event) }
    }

    private func present(_ event: NativeReplyEvent) {
        // A hide and immediate reshow can have the same turn ID. Invalidate
        // queued requests, errors and timers from the previous presentation.
        if event.phase == .loading { presentationID = UUID() }
        guard let id = presentationID else { return }
        let prior = operation
        operation = Task { [weak self, driver] in
            await prior?.value
            guard self?.presentationID == id else { return }
            let shown: Bool
            do {
                shown = try await driver.show(event)
            } catch {
                guard let self, self.presentationID == id else { return }
                self.problem = error as? ReplyActivityProblem ?? .unavailable
                self.dismiss()
                return
            }
            guard let self, self.presentationID == id else { return }
            guard shown else { self.dismiss(); return }
            if event.phase != .loading {
                self.expiry = Task { [weak self, visibleDuration] in
                    do { try await Task.sleep(for: visibleDuration) } catch { return }
                    if self?.presentationID == id { self?.dismiss() }
                }
            }
        }
    }

    /// Exercise the exact request and update path without creating a message,
    /// talking to a provider, or interrupting a real reply.
    func test(provider: LLMProvider, chatID: UUID, loadingDuration: Duration = .seconds(5)) {
        guard turn == nil else { return }
        let turnID = UUID()
        receive(.init(turnID: turnID, chatID: chatID, provider: provider, phase: .loading))
        Task { [weak self] in
            await self?.finishPendingChanges()
            guard self?.turn?.turnID == turnID else { return }
            do { try await Task.sleep(for: loadingDuration) } catch { return }
            // receive checks the turn ID again in case a real reply took over.
            self?.receive(.init(turnID: turnID, chatID: chatID, provider: provider, phase: .ready))
        }
    }

    func chatID(for url: URL) -> UUID? {
        guard let current, url.scheme == ReplyActivityLink.scheme, url.host == "reply",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              url.path == "/" + current.turnID.uuidString else { return nil }
        return current.chatID
    }

    func dismiss() {
        turn = nil
        endPresentation()
    }

    private func endPresentation() {
        guard let id = presentationID else { return }
        presentationID = nil
        ending = id
        expiry?.cancel()
        expiry = nil
        let prior = operation
        operation = Task { [weak self, driver] in
            await prior?.value
            await driver.dismiss()
            if self?.ending == id { self?.ending = nil }
        }
    }

    /// AppKit may enter a nested modal loop from a main-actor task. Ending a
    /// turn at Quit must be independent of that actor and its queued work.
    func prepareForTermination() -> Task<Void, Never> {
        expiry?.cancel()
        turn = nil
        presentationID = nil
        return Task.detached(priority: .userInitiated) { [driver] in
            await driver.shutdown()
        }
    }

    func finishPendingChanges() async { await operation?.value }
}

/// ActivityKit can make synchronous system calls. Keep these off the main
/// thread and never ask the application to steal focus to start an activity.
@available(macOS 27.3, *)
actor SystemReplyActivity: ReplyActivityDriver {
    typealias Reply = Activity<ReplyActivityAttributes>
    private var activity: Reply?
    private var cleanup: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var terminating = false
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Thinspace", category: "LiveActivity")

    init(clearInterrupted: Bool = false) {
        // Snapshot interrupted turns off the main thread. A new request
        // waits for this sweep, so it cannot be mistaken for an old reply.
        if clearInterrupted {
            cleanup = Task.detached {
                for entry in Reply.activities {
                    await entry.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }

    func show(_ event: NativeReplyEvent) async throws -> Bool {
        let state = ReplyActivityAttributes.ContentState(phase: event.phase)
        let content = ActivityContent(state: state, staleDate: nil)
        if event.phase == .loading {
            await cleanup?.value
            cleanup = nil
            if activity != nil { await dismiss() }
            guard !terminating else { return false }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw ReplyActivityProblem.disabled }
            let attributes = ReplyActivityAttributes(provider: event.provider.rawValue, turnID: event.turnID)
            do {
                activity = try Reply.request(attributes: attributes, content: content, pushType: nil)
                return true
            } catch {
                // ActivityKit resolves capabilities by bundle ID. An older
                // installed copy can shadow a correctly packaged local build.
                let problem = ReplyActivityProblem.classify(error, conflictingBuild: Self.hasConflictingBuild)
                let code = (error as NSError).code
                Self.logger.error("Activity request failed (\(code, privacy: .public)). \(problem.message, privacy: .public)")
                throw problem
            }
        }
        guard let activity, activity.attributes.turnID == event.turnID,
              activity.activityState == .active || activity.activityState == .stale else { return false }
        // A status update is visible in the menu bar without a sound or banner.
        await activity.update(content)
        return true
    }

    private static var hasConflictingBuild: Bool {
        guard let id = Bundle.main.bundleIdentifier,
              let selected = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              selected.resolvingSymlinksInPath() != Bundle.main.bundleURL.resolvingSymlinksInPath(),
              let bundle = Bundle(url: selected) else { return false }
        return bundle.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool != true
    }

    func shutdown() async {
        terminating = true
        await dismiss()
    }

    func dismiss() async {
        // A quit can overlap a tap or expiry while ActivityKit is ending
        // the record. Both paths wait for the same dismissal.
        if let dismissal { await dismissal.value; return }
        guard let activity else { return }
        self.activity = nil
        let pending = Task { await activity.end(nil, dismissalPolicy: .immediate) }
        dismissal = pending
        await pending.value
        dismissal = nil
    }
}
