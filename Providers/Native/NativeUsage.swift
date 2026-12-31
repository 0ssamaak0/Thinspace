import Foundation

/// Subscription windows only. No account IDs, model prompts, token counts,
/// or raw CLI output are retained.
struct NativeUsage: Sendable, Equatable {
    struct Window: Sendable, Equatable, Identifiable {
        let minutes: Int
        let remaining: Double
        let reset: Date?
        var id: Int { minutes }
        var label: String {
            switch minutes {
            case 300: "5h"
            case 1_440: "Day"
            case 10_080: "Week"
            case let n where n.isMultiple(of: 1_440): "\(n / 1_440)d"
            case let n where n.isMultiple(of: 60): "\(n / 60)h"
            default: "\(minutes)m"
            }
        }

        init?(minutes: Int, remaining: Double, reset: Date?) {
            guard minutes > 0, remaining.isFinite, (0...1).contains(remaining) else { return nil }
            self.minutes = minutes
            self.remaining = remaining
            self.reset = reset
        }
    }

    struct Group: Sendable, Equatable {
        let name: String
        let models: String
        let windows: [Window]

        init?(name: String, models: String = "", windows: [Window]) {
            guard !windows.isEmpty else { return nil }
            self.name = name
            self.models = models
            if zip(windows, windows.dropFirst()).allSatisfy({ $0.minutes < $1.minutes }) {
                self.windows = windows
            } else {
                var seen = Set<Int>()
                self.windows = windows.filter { seen.insert($0.minutes).inserted }.sorted { $0.minutes < $1.minutes }
            }
        }
    }

    let groups: [Group]

    func group(for model: AgentModel?) -> Group? {
        guard groups.count > 1, let model else { return groups.first }
        if let match = groups.first(where: { !$0.models.isEmpty && $0.models.localizedCaseInsensitiveContains(model.name) }) {
            return match
        }
        let family = model.name.split(separator: " ", maxSplits: 1).first.map(String.init) ?? model.id
        return groups.first { $0.name.localizedCaseInsensitiveContains(family) } ?? groups.first
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    private static func date(_ value: Any?) -> Date? {
        if let timestamp = number(value), timestamp > 0 {
            return Date(timeIntervalSince1970: timestamp)
        }
        guard let s = value as? String else { return nil }
        return (try? Date(s, strategy: .iso8601)) ?? (try? Date(s, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }

    static func codex(_ result: AgentJSON) -> Self {
        let byID = result["rateLimitsByLimitId"] as? AgentJSON
        let limits = byID?["codex"] as? AgentJSON ?? result["rateLimits"] as? AgentJSON ?? [:]
        let windows = ["primary", "secondary"].compactMap { key -> Window? in
            guard let item = limits[key] as? AgentJSON,
                  let duration = number(item["windowDurationMins"]), let minutes = Int(exactly: duration),
                  let used = number(item["usedPercent"]) else { return nil }
            return Window(minutes: minutes, remaining: 1 - used / 100, reset: date(item["resetsAt"]))
        }
        return NativeUsage(groups: [Group(name: "Codex", windows: windows)].compactMap { $0 })
    }

    static func claude(_ result: AgentJSON) -> Self {
        guard result["rate_limits_available"] as? Bool != false,
              let limits = result["rate_limits"] as? AgentJSON else { return NativeUsage(groups: []) }
        let windows = [("five_hour", 300), ("seven_day", 10_080)].compactMap { key, minutes -> Window? in
            guard let item = limits[key] as? AgentJSON,
                  let used = number(item["utilization"] ?? item["used_percentage"]) else { return nil }
            return Window(minutes: minutes, remaining: 1 - used / 100, reset: date(item["resets_at"]))
        }
        return NativeUsage(groups: [Group(name: "Claude Code", windows: windows)].compactMap { $0 })
    }

    static func agy(_ result: AgentJSON) -> Self {
        let command = result["command"] as? AgentJSON
        let data = command?["data"] as? AgentJSON
        let rows = data?["groups"] as? [AgentJSON] ?? []
        let groups = rows.compactMap { row -> Group? in
            guard let name = row["name"] as? String, let buckets = row["buckets"] as? [AgentJSON] else { return nil }
            var windows: [Window] = []
            for bucket in buckets {
                let minutes: Int
                switch bucket["window"] as? String {
                case "5h": minutes = 300
                case "daily": minutes = 1_440
                case "weekly": minutes = 10_080
                default: continue
                }
                // Keep the first valid bucket per duration, skipping redundant reset parsing.
                guard !windows.contains(where: { $0.minutes == minutes }),
                      let remaining = number(bucket["remaining_fraction"]),
                      let window = Window(minutes: minutes, remaining: remaining, reset: date(bucket["reset_time"]))
                else { continue }
                windows.append(window)
                if windows.count == 3 { break }
            }
            guard !windows.isEmpty else { return nil }
            return Group(name: String(name.prefix(80)), models: String((row["description"] as? String ?? "").prefix(2048)),
                         windows: windows)
        }
        return NativeUsage(groups: groups)
    }
}

/// Read-only commands. No prompt, chat session, interactive terminal or
/// credentials file is needed to retrieve the provider's own quota window.
enum NativeUsageReader {
    static func read(_ provider: LLMProvider, executable: URL, cwd: URL) async throws -> NativeUsage {
        let client = AgentProcess()
        return try await client.work {
            switch provider {
            case .gemini:
                let (code, text) = try client.capture(executable, ["usage", "--json"], cwd: cwd, timeout: 14)
                guard code == 0, let data = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? AgentJSON
                else { throw AgentFailure("Couldn’t read Antigravity usage.") }
                return .agy(data)
            case .chatgpt:
                var reply: NativeUsage?
                try client.run(executable, AgentProtocol.codexFlags, cwd: cwd, timeout: 14,
                               input: AgentProtocol.codexInitialize) { line, send in
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? AgentJSON,
                          let id = obj["id"] as? Int else { return false }
                    guard let response = obj["result"] as? AgentJSON else { return true }
                    if id == 1 {
                        try send(AgentProtocol.notification("initialized"))
                        try send(AgentProtocol.rpc(2, "account/rateLimits/read", [:]))
                    } else if id == 2 {
                        reply = .codex(response)
                        return true
                    }
                    return false
                }
                guard let reply else { throw AgentFailure("Couldn’t read Codex usage.") }
                return reply
            case .claude:
                func control(_ kind: String) -> AgentJSON {
                    ["type": "control_request", "request_id": kind, "request": ["subtype": kind]]
                }
                var reply: NativeUsage?
                try client.run(executable, AgentProtocol.claudeFlags + ["--no-session-persistence"], cwd: cwd,
                               timeout: 14, input: control("initialize")) { line, send in
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? AgentJSON,
                          obj["type"] as? String == "control_response",
                          let response = obj["response"] as? AgentJSON,
                          let id = response["request_id"] as? String else { return false }
                    guard let details = response["response"] as? AgentJSON else { return true }
                    if id == "initialize" { try send(control("get_usage")) }
                    if id == "get_usage" {
                        reply = .claude(details)
                        return true
                    }
                    return false
                }
                guard let reply else { throw AgentFailure("Couldn’t read Claude Code usage.") }
                return reply
            }
        }
    }
}
