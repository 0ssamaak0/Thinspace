import ActivityKit
import Foundation

/// The installed app, development builds and local previews may coexist.
/// A tap must return to the same build that requested the activity.
nonisolated enum ReplyActivityLink {
    static let scheme = Bundle.main.object(forInfoDictionaryKey: "ThinspaceReplyScheme") as? String ?? "thinspace"

    static func url(for turnID: UUID) -> URL? {
        URL(string: "\(scheme)://reply/\(turnID.uuidString)")
    }
}

nonisolated enum ReplyPhase: String, Codable, Hashable, Sendable {
    case loading, ready, failed, stopped
}

@available(macOS 27.3, *)
nonisolated struct ReplyActivityAttributes: ActivityAttributes, Sendable {
    let provider: String
    let turnID: UUID

    typealias Phase = ReplyPhase

    struct ContentState: Codable, Hashable, Sendable {
        let phase: Phase
    }
}
