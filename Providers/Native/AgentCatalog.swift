import Foundation
import Observation

enum AgentAvailability: Equatable, Sendable {
    case checking, missing, signedOut, ready, failed(String)

    var label: String {
        switch self {
        case .checking: return "Checking…"
        case .missing: return "Not installed"
        case .signedOut: return "Sign in required"
        case .ready: return "Ready"
        case .failed(let reason): return reason
        }
    }
}

struct AgentInfo: Sendable, Equatable {
    var executable: URL?
    var version = ""
    var availability = AgentAvailability.checking
    var models: [AgentModel] = []
    var modelError: String?
}

@MainActor
@Observable
final class AgentCatalog {
    private(set) var clients: [LLMProvider: AgentInfo] = [:]
    @ObservationIgnored private var checks: [LLMProvider: Task<Void, Never>] = [:]
    typealias Inspector = @Sendable (LLMProvider, NativeWorkspace, AgentProcess, Bool) throws -> AgentInfo
    private let inspectClient: Inspector
    let workspace: NativeWorkspace

    init(workspace: NativeWorkspace = .home, inspector: @escaping Inspector = { provider, workspace, client, models in
        try AgentCatalog.inspect(provider, in: workspace, client: client, includingModels: models)
    }) {
        self.workspace = workspace
        self.inspectClient = inspector
    }

    subscript(provider: LLMProvider) -> AgentInfo { clients[provider] ?? AgentInfo() }

    deinit {
        for check in checks.values { check.cancel() }
    }

    func refreshAll() {
        // Opening setup can overlap startup. Let ongoing model discovery finish.
        for provider in LLMProvider.allCases where checks[provider] == nil { refresh(provider) }
    }

    func refresh(_ provider: LLMProvider, includingModels: Bool = false) {
        checks[provider]?.cancel()
        let previous = clients[provider]
        if previous?.availability != .checking {
            clients[provider] = AgentInfo(executable: previous?.executable, version: previous?.version ?? "",
                                          models: previous?.models ?? [])
        }
        let workspace = workspace, inspectClient = inspectClient
        checks[provider] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let client = AgentProcess()
            var displayed: AgentInfo
            do {
                let info = try await client.work {
                    try inspectClient(provider, workspace, client, includingModels)
                }
                displayed = info
                if !includingModels, info.availability == .ready, info.executable == previous?.executable {
                    displayed.models = previous?.models ?? []
                    displayed.modelError = previous?.modelError
                }
            } catch {
                displayed = AgentInfo(availability: .failed("Couldn’t check CLI"))
            }
            guard !Task.isCancelled, let self else { return }
            self.checks[provider] = nil
            self.clients[provider] = displayed
        }
    }

    nonisolated static func inspect(_ provider: LLMProvider, in workspace: NativeWorkspace,
                                    client: AgentProcess, includingModels: Bool) throws -> AgentInfo {
        guard let executable = AgentProcess.executable(provider) else { return AgentInfo(availability: .missing) }
        let cwd = workspace.root
        try workspace.prepare()
        let (versionStatus, versionText) = try client.capture(executable, ["--version"], cwd: cwd)
        guard versionStatus == 0 else { return AgentInfo(executable: executable, availability: .failed("Cannot run")) }
        let version = versionText.split(whereSeparator: \.isWhitespace).first(where: { $0.first?.isNumber == true })
        var info = AgentInfo(executable: executable, version: String((version ?? "").prefix(22)))
        let check: [String]
        switch provider {
        case .chatgpt: check = ["login", "status"]
        case .claude: check = ["auth", "status", "--json"]
        case .gemini: check = ["login", "--status"]
        }
        let (authStatus, authText) = try client.capture(executable, check, cwd: cwd)
        let authenticated: Bool
        if provider == .claude {
            let response = try? JSONSerialization.jsonObject(with: Data(authText.utf8)) as? AgentJSON
            authenticated = response?["loggedIn"] as? Bool ?? (authStatus == 0)
        } else { authenticated = authStatus == 0 }
        info.availability = authenticated ? .ready : .signedOut
        guard includingModels, authenticated || provider == .claude else { return info }
        do {
            info.models = try AgentCatalog.loadModels(provider, executable: executable, cwd: cwd, client: client)
            if info.models.isEmpty { info.modelError = "No model list was returned. Using the CLI default." }
        } catch {
            if error is CancellationError { throw error }
            info.modelError = "Models couldn’t be loaded. Using the CLI default."
        }
        return info
    }

    nonisolated static func loadModels(_ provider: LLMProvider, executable: URL, cwd: URL,
                                        client: AgentProcess) throws -> [AgentModel] {
        switch provider {
        case .gemini:
            let (status, list) = try client.capture(executable, ["models"], cwd: cwd, timeout: 18)
            return status == 0 ? agyModels(list) : []
        case .claude:
            var models: [AgentModel] = []
            let input: AgentJSON = ["type": "control_request", "request_id": "models", "request": ["subtype": "initialize"]]
            try client.run(executable, AgentProtocol.claudeFlags + ["--no-session-persistence"], cwd: cwd,
                           timeout: 15, input: input) { line, _ in
                guard let object = try? JSONSerialization.jsonObject(with: line) as? AgentJSON,
                      let result = object["response"] as? AgentJSON,
                      let response = result["response"] as? AgentJSON,
                      let rows = response["models"] as? [AgentJSON] else { return false }
                models = claudeModels(rows)
                return true
            }
            return models
        case .chatgpt:
            var models: [AgentModel] = []
            var cursors = Set<String>()
            try client.run(executable, AgentProtocol.codexFlags, cwd: cwd, timeout: 16,
                           input: AgentProtocol.codexInitialize) { line, send in
                guard let object = try? JSONSerialization.jsonObject(with: line) as? AgentJSON else { return false }
                if object["error"] != nil { throw AgentFailure("Unable to load Codex models.") }
                if object["id"] as? Int == 1 {
                    try send(AgentProtocol.notification("initialized"))
                    try send(AgentProtocol.rpc(2, "model/list", [:]))
                } else if object["id"] as? Int == 2, let response = object["result"] as? AgentJSON,
                          let rows = response["data"] as? [AgentJSON] {
                    models += codexModels(rows)
                    if let cursor = response["nextCursor"] as? String, cursors.count < 10, cursors.insert(cursor).inserted {
                        try send(AgentProtocol.rpc(2, "model/list", ["cursor": cursor]))
                    } else { return true }
                }
                return false
            }
            var seen = Set<String>()
            return models.filter { seen.insert($0.id).inserted }
        }
    }

    nonisolated static func codexModels(_ rows: [AgentJSON]) -> [AgentModel] {
        rows.compactMap { row -> AgentModel? in
            guard row["hidden"] as? Bool != true, let id = row["model"] as? String, !id.isEmpty else { return nil }
            let efforts = (row["supportedReasoningEfforts"] as? [AgentJSON] ?? []).compactMap { $0["reasoningEffort"] as? String }
            let name = (row["displayName"] as? String ?? id).replacingOccurrences(of: "-", with: " ")
            return AgentModel(id: id, name: name, efforts: efforts, defaultEffort: row["defaultReasoningEffort"] as? String,
                              isDefault: row["isDefault"] as? Bool == true,
                              supportsImages: (row["inputModalities"] as? [String])?.contains("image") ?? true)
        }
    }

    nonisolated static func claudeModels(_ rows: [AgentJSON]) -> [AgentModel] {
        var seen = Set<String>()
        return rows.compactMap { row -> AgentModel? in
            guard let value = row["value"] as? String, !value.isEmpty else { return nil }
            let resolved = row["resolvedModel"] as? String ?? value
            guard seen.insert(resolved).inserted else { return nil }
            let title = row["displayName"] as? String ?? value
            let pieces = resolved.lowercased().split(separator: "-")
            var name = title
            if pieces.count >= 4, pieces[0] == "claude", Int(pieces[2]) != nil,
               Int(pieces[3]) != nil, pieces[3].count < 3 {
                name = "\(pieces[1].capitalized) \(pieces[2]).\(pieces[3])"
            }
            let levels = row["supportedEffortLevels"] as? [String] ?? []
            return AgentModel(id: value == "default" ? resolved : value, name: name, efforts: levels,
                              defaultEffort: levels.contains("medium") ? "medium" : levels.first,
                              isDefault: value == "default")
        }
    }

    nonisolated static func agyModels(_ output: String) -> [AgentModel] {
        let levels = ["none", "low", "medium", "high", "xhigh", "max"]
        var result: [AgentModel] = []
        var indices: [String: Int] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, !parts[0].isEmpty, !parts[0].contains(where: \.isWhitespace) else { continue }
            let id = String(parts[0]), name = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let level = levels.first { id.hasSuffix("-" + $0) && name.lowercased().hasSuffix("(\($0))") }
            let base = level.map { String(id.dropLast($0.count + 1)) } ?? id
            let index = indices[base] ?? result.count
            if index == result.count {
                indices[base] = index
                let label = level.map { String(name.dropLast($0.count + 2)).trimmingCharacters(in: .whitespaces) } ?? name
                result.append(AgentModel(id: base, name: label, isDefault: result.isEmpty))
            }
            guard let level else { continue }
            result[index].variants[level] = id
            if result[index].defaultEffort == nil { result[index].defaultEffort = level }
        }
        for index in result.indices where !result[index].variants.isEmpty {
            result[index].efforts = levels.filter { result[index].variants[$0] != nil }
        }
        return result
    }
}
