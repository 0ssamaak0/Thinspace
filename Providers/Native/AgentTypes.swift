import Foundation

enum ChatMode: String, CaseIterable {
    // Keep the stored identifiers stable across the 2.0 rename.
    case native, web
    var title: String { self == .native ? "Default view" : "Web [Legacy]" }
    var switchTitle: String { "Switch to " + title }
    static let key = "chatInterface"
}

extension LLMProvider: Codable {
    var executableName: String {
        switch self {
        case .chatgpt: "codex"
        case .claude: "claude"
        case .gemini: "agy"
        }
    }

    var cliName: String {
        switch self {
        case .chatgpt: "Codex"
        case .claude: "Claude Code"
        case .gemini: "agy"
        }
    }

    var loginCommand: String {
        switch self {
        case .chatgpt: "codex login"
        case .claude: "claude auth login"
        case .gemini: "agy login"
        }
    }
}

struct AgentModel: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    var efforts: [String] = []
    var defaultEffort: String?
    var isDefault = false
    var supportsImages = true
    // agy offers a different model ID for each effort level.
    var variants: [String: String] = [:]

    func requestID(effort: String?) -> String {
        effort.flatMap { variants[$0] } ?? id
    }

    static func title(_ level: String) -> String {
        switch level {
        case "xhigh": "Extra High"
        case "none": "Off"
        default: level.capitalized
        }
    }
}

enum ChatRole: String, Codable, Sendable { case user, assistant }

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let role: ChatRole
    var text: String
    var attachments: [URL] = []
    var documents: [AgentDocument]?
    /// Earlier generated files stay in the original conversation's directory after an edit.
    var artifactChatID: UUID?
    var isError = false
}

struct NativeChat: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let provider: LLMProvider
    var updated = Date()
    var session: String?
    var messages: [ChatMessage] = []
    var titleMessageID: UUID?
    var title: String {
        let revised = titleMessageID.flatMap { id in messages.first { $0.id == id } }
        guard let first = revised ?? messages.first else { return "New Chat" }
        let content = first.text.drop(while: \.isNewline)
        guard !content.isEmpty else {
            return String((first.attachments.first?.lastPathComponent ?? "New Chat").prefix(65))
        }
        return String(content.prefix(65).prefix { !$0.isNewline })
    }
}

struct AgentRequest: Sendable {
    var provider: LLMProvider
    var model: AgentModel?
    var effort: String?
    var session: String?
    var temporary: Bool
    var text: String
    var files: [URL]
    var history: [ChatMessage] = []
}

enum AgentEvent: Sendable {
    case documents([AgentDocument])
    case activity(String)
    case delta(String)
    case replace(String)
    case image(Data)
    case session(String)
}

struct AgentFailure: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static func reported(_ detail: String, provider: LLMProvider) -> AgentFailure {
        let lower = detail.lowercased()
        if ["authenticat", "not logged", "sign in", "unauthorized", "api key", "401", "login required"]
            .contains(where: lower.contains) {
            return AgentFailure("Sign in to \(provider.cliName) in Terminal with \(provider.loginCommand), then check again.")
        }
        if lower.contains("quota") || lower.contains("rate limit") || lower.contains("429") || lower.contains("usage limit") {
            return AgentFailure("\(provider.cliName) reached a usage limit. Try another model or try again later.")
        }
        if lower.contains("model") && (lower.contains("support") || lower.contains("available") || lower.contains("access")) {
            return AgentFailure("This model or effort is unavailable. Choose a different option in \(provider.cliName).")
        }
        if lower.contains("session") || lower.contains("thread") || lower.contains("conversation not found") {
            return AgentFailure("\(provider.cliName) couldn’t resume this chat. Start a new chat or try again.")
        }
        // Provider errors can contain prompts, tokens and local paths. Never
        // put the raw process output in a transcript or telemetry.
        return AgentFailure("\(provider.cliName) couldn’t complete the request. Check the connection and CLI sign-in.")
    }
}

typealias AgentJSON = [String: Any]
