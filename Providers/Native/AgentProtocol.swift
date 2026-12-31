import Foundation
import ImageIO

/// Each connection handles one user turn. Only the CLI's opaque conversation
/// ID is reused on the next turn. No terminal emulation or website scripts.
enum AgentProtocol {
    static let codexFlags = ["app-server", "--listen", "stdio://"]
    static let claudeFlags = [
        "-p", "--restricted", "--input-format", "stream-json", "--output-format", "stream-json",
        "--include-partial-messages", "--verbose", "--permission-mode", "dontAsk",
        "--tools", "WebSearch", "--strict-mcp-config", "--disable-slash-commands"
    ]
    static var codexInitialize: AgentJSON {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.1"
        return rpc(1, "initialize", ["clientInfo": ["name": "thinspace", "version": version],
                                     "capabilities": ["experimentalApi": false]])
    }
    static func rpc(_ id: Int, _ method: String, _ params: AgentJSON) -> AgentJSON {
        ["id": id, "jsonrpc": "2.0", "method": method, "params": params]
    }
    static func notification(_ method: String) -> AgentJSON {
        ["jsonrpc": "2.0", "method": method, "params": AgentJSON()]
    }
    static func stream(_ request: AgentRequest, executable: URL, workspace: NativeWorkspace)
        -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { stream in
            let client = AgentProcess()
            stream.onTermination = { _ in client.cancel() }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try workspace.prepare()
                    try client.check()
                    let input = try AgentInput(request)
                    if let reader = input.reader {
                        stream.onTermination = { _ in
                            reader.revoke()
                            client.cancel()
                        }
                    }
                    defer { input.reader?.revoke() }
                    let session = AgentTurn(request, input: input, workspace: workspace) { stream.yield($0) }
                    try client.run(executable, session.arguments, cwd: workspace.root, timeout: 240,
                                   input: session.initialMessage) { line, send in
                        try client.check()
                        return try session.receive(line, send: send)
                    }
                    guard session.completed else {
                        throw AgentFailure("\(request.provider.cliName) closed before answering. Check its installation and sign-in.")
                    }
                    // Only successful turns can grant access on a follow-up.
                    if !input.documents.isEmpty { stream.yield(.documents(input.documents)) }
                    stream.finish()
                } catch {
                    stream.finish(throwing: error)
                }
            }
        }
    }
}

final class AgentTurn {
    let request: AgentRequest
    let input: AgentInput
    let workspace: NativeWorkspace
    private let emit: (AgentEvent) -> Void
    private var sessionID: String?
    private var active = false
    private var receivedDeltas = false
    private var receivedImages = Set<Data>()
    private var imageBytes = 0
    private static let maxTextBytes = 4 * 1024 * 1024
    // An oversized fallback can still be superseded by a valid final answer.
    private var finalAnswer: String? = ""
    private var outputSize = 0
    private var currentMessage = ""
    private var attachmentCalls = Set<String>()
    private(set) var completed = false

    init(_ request: AgentRequest, input: AgentInput, workspace: NativeWorkspace,
         emit: @escaping (AgentEvent) -> Void) {
        self.request = request
        self.input = input
        self.workspace = workspace
        self.emit = emit
        sessionID = request.temporary ? nil : request.session
    }

    var arguments: [String] {
        switch request.provider {
        case .chatgpt: return AgentProtocol.codexFlags
        case .gemini: return ["acp", "--stdio", "--sandbox"]
        case .claude:
            var args = AgentProtocol.claudeFlags + ["--append-system-prompt", NativeWorkspace.instructions]
            if let reader = input.reader {
                args += ["--mcp-config", reader.claudeConfig,
                         "--allowedTools", "mcp__\(AgentAttachmentTool.server)__\(AgentAttachmentTool.name)"]
            }
            if request.temporary { args += ["--no-session-persistence"] }
            else if let sessionID { args += ["--resume", sessionID] }
            if let model = request.model { args += ["--model", model.id] }
            if let effort = request.effort { args += ["--effort", effort] }
            return args
        }
    }

    var initialMessage: AgentJSON {
        switch request.provider {
        case .chatgpt: return AgentProtocol.codexInitialize
        case .gemini: return AgentProtocol.rpc(1, "initialize", ["protocolVersion": 1, "clientCapabilities": AgentJSON()])
        case .claude:
            var blocks: [AgentJSON] = input.images.map {
                ["type": "image", "source": ["type": "base64", "media_type": $0.mime, "data": $0.base64]]
            }
            blocks.append(["type": "text", "text": input.text])
            return ["type": "user", "message": ["role": "user", "content": blocks] as AgentJSON]
        }
    }

    func receive(_ line: Data, send: AgentProcess.Write) throws -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? AgentJSON else { return false }
        if let error = json["error"], !(error is NSNull) {
            throw AgentFailure.reported(String(describing: error), provider: request.provider)
        }
        let method = json["method"] as? String ?? ""
        let params = json["params"] as? AgentJSON ?? [:]
        if let id = json["id"], !method.isEmpty {
            // Only our own read tool can be authorized. Decline all command,
            // terminal, directory and edit requests.
            var response: AgentJSON = ["jsonrpc": "2.0", "id": id]
            switch method {
            case "session/request_permission":
                var outcome = ["outcome": "cancelled"]
                if request.provider == .gemini, active, let sessionID,
                   params["sessionId"] as? String == sessionID,
                   let call = params["toolCall"] as? AgentJSON,
                   let callID = call["toolCallId"] as? String, !callID.isEmpty,
                   input.reader?.permits(call) == true,
                   let options = params["options"] as? [AgentJSON],
                   let option = options.first(where: { $0["kind"] as? String == "allow_once" }),
                   let key = option["optionId"] as? String, !key.isEmpty {
                    attachmentCalls.insert(callID)
                    emit(.activity("Reading attachment…"))
                    outcome = ["outcome": "selected", "optionId": key]
                }
                response["result"] = ["outcome": outcome]
            case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
                response["result"] = ["decision": "decline"]
            default: response["error"] = ["code": -32601, "message": "Unavailable in chat mode"] as AgentJSON
            }
            try send(response)
            return false
        }
        let id = json["id"] as? Int
        let result = json["result"] as? AgentJSON ?? [:]
        switch request.provider {
        case .chatgpt: try codex(id: id, result: result, method: method, params: params, send: send)
        case .gemini: try agy(id: id, result: result, method: method, params: params, send: send)
        case .claude: try claude(json)
        }
        return completed
    }

    private func delta(_ text: String?) throws {
        guard let text, !text.isEmpty else { return }
        outputSize += text.utf8.count
        guard outputSize <= Self.maxTextBytes else { throw AgentFailure("That response is too long to display.") }
        receivedDeltas = true
        emit(.delta(text))
    }

    private func finish(_ result: String? = nil) throws {
        guard let replacement = result ?? finalAnswer, replacement.utf8.count <= Self.maxTextBytes else {
            throw AgentFailure("That response is too long to display.")
        }
        if !replacement.isEmpty {
            emit(.replace(replacement))
        } else if !receivedDeltas && receivedImages.isEmpty {
            throw AgentFailure("The provider returned an empty response. Try a different model or prompt.")
        }
        if !request.temporary, let sessionID, UUID(uuidString: sessionID) != nil ||
            (sessionID.count < 150 && sessionID.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) })) {
            emit(.session(sessionID))
        }
        completed = true
    }

    private var remainingImageBytes: Int {
        guard receivedImages.count < 12 else { return 0 }
        return min(25 * 1024 * 1024, 50 * 1024 * 1024 - imageBytes)
    }

    private func acceptImage(_ data: Data?) {
        guard let data, !data.isEmpty, data.count <= remainingImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, receivedImages.insert(data).inserted else { return }
        imageBytes += data.count
        emit(.image(data))
    }

    private func decodeImage(_ encoded: String) {
        guard encoded.utf8.count <= ((remainingImageBytes + 2) / 3) * 4 else { return }
        acceptImage(Data(base64Encoded: encoded))
    }

    private func image(_ content: AgentJSON) {
        guard remainingImageBytes > 0 else { return }
        let value = content["data"] as? String ?? content["result"] as? String
        if let value, !value.isEmpty {
            let encoded = value.hasPrefix("data:image/") ? String(value.split(separator: ",").last ?? "") : value
            decodeImage(encoded)
        } else if request.provider == .chatgpt, let path = content["savedPath"] as? String {
            // Only a structured generation event may report a CLI-owned file.
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let generated = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex/generated_images").resolvingSymlinksInPath().path
            guard workspace.contains(url) || url.path.hasPrefix(generated + "/"),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= remainingImageBytes else { return }
            acceptImage(try? Data(contentsOf: url))
        }
    }

    private func codex(id: Int?, result: AgentJSON, method: String, params: AgentJSON, send: AgentProcess.Write) throws {
        if id == 1 {
            try send(AgentProtocol.notification("initialized"))
            var config: AgentJSON = ["web_search": "live", "features.shell_tool": false, "features.multi_agent": false]
            if let reader = input.reader {
                var server = reader.spec
                server["required"] = true
                config["mcp_servers"] = [AgentAttachmentTool.server: server]
            }
            var settings: AgentJSON = [
                "cwd": workspace.root.path, "approvalPolicy": "never", "sandbox": "read-only",
                "developerInstructions": NativeWorkspace.instructions,
                "config": config
            ]
            if let model = request.model { settings["model"] = model.id }
            if let sessionID {
                settings["threadId"] = sessionID
                try send(AgentProtocol.rpc(2, "thread/resume", settings))
            } else {
                settings["ephemeral"] = request.temporary
                try send(AgentProtocol.rpc(2, "thread/start", settings))
            }
        } else if id == 2 {
            guard let thread = result["thread"] as? AgentJSON, let key = thread["id"] as? String else {
                throw AgentFailure("Codex didn’t return a conversation.")
            }
            sessionID = key
            var content: [AgentJSON] = [["type": "text", "text": input.text]]
            content += input.imageParts.map { part -> AgentJSON in
                switch part {
                case .local(let path): ["type": "localImage", "path": path]
                case .inline(let image): ["type": "image", "url": "data:\(image.mime);base64,\(image.base64)"]
                }
            }
            var params: AgentJSON = ["threadId": key, "input": content]
            if let effort = request.effort { params["effort"] = effort }
            if let model = request.model { params["model"] = model.id }
            active = true
            try send(AgentProtocol.rpc(3, "turn/start", params))
        } else if active {
            if let other = params["threadId"] as? String, other != sessionID { return }
            let item = params["item"] as? AgentJSON ?? [:]
            switch method {
            case "item/agentMessage/delta":
                if let key = params["itemId"] as? String, key != currentMessage {
                    if receivedDeltas { try delta("\n\n") }
                    currentMessage = key
                }
                try delta(params["delta"] as? String)
            case "item/started":
                switch item["type"] as? String {
                case "webSearch": emit(.activity("Searching the web…"))
                case "mcpToolCall" where item["server"] as? String == AgentAttachmentTool.server:
                    emit(.activity("Reading attachment…"))
                case "imageGeneration": emit(.activity("Creating an image…"))
                case "agentMessage": emit(.activity("Replying…"))
                default: break
                }
            case "item/completed":
                if item["type"] as? String == "agentMessage", let text = item["text"] as? String {
                    if item["phase"] as? String == "final_answer" {
                        finalAnswer = text.utf8.count <= Self.maxTextBytes ? text : nil
                    } else if !receivedDeltas, let size = finalAnswer?.utf8.count {
                        if size + text.utf8.count <= Self.maxTextBytes { finalAnswer?.append(text) }
                        else { finalAnswer = nil }
                    }
                }
                if item["type"] as? String == "imageGeneration" { image(item) }
            case "turn/completed":
                let turn = params["turn"] as? AgentJSON
                guard turn?["status"] as? String == "completed" else {
                    throw AgentFailure.reported(String(describing: turn?["error"]), provider: request.provider)
                }
                try finish()
            case "error" where params["willRetry"] as? Bool != true:
                throw AgentFailure.reported(String(describing: params["error"]), provider: request.provider)
            default: break
            }
        }
    }

    private func agy(id: Int?, result: AgentJSON, method: String, params: AgentJSON, send: AgentProcess.Write) throws {
        switch id {
        case 1:
            var servers: [AgentJSON] = []
            if let reader = input.reader {
                var server = reader.spec
                server["name"] = AgentAttachmentTool.server
                server["env"] = [AgentJSON]()
                servers.append(server)
            }
            var setup: AgentJSON = ["cwd": workspace.root.path, "mcpServers": servers]
            if let sessionID {
                setup["sessionId"] = sessionID
                try send(AgentProtocol.rpc(2, "session/load", setup))
            } else { try send(AgentProtocol.rpc(2, "session/new", setup)) }
        case 2:
            sessionID = result["sessionId"] as? String ?? sessionID
            guard let sessionID else { throw AgentFailure("agy didn’t return a conversation.") }
            if let model = request.model {
                let key = model.requestID(effort: request.effort ?? model.defaultEffort)
                try send(AgentProtocol.rpc(3, "session/set_model", ["sessionId": sessionID, "modelId": key]))
            } else { try agyPrompt(sessionID, send) }
        case 3:
            if let sessionID { try agyPrompt(sessionID, send) }
        case 4:
            guard result["stopReason"] as? String == "end_turn" else {
                throw AgentFailure("agy ended the response early. Check your model and usage limits.")
            }
            try finish()
        default:
            // Loading an existing ACP session replays its transcript. Ignore
            // those updates until the new prompt has actually been sent.
            guard active, method == "session/update", params["sessionId"] as? String == sessionID,
                  let update = params["update"] as? AgentJSON else { return }
            switch update["sessionUpdate"] as? String {
            case "agent_message_chunk":
                guard let content = update["content"] as? AgentJSON else { return }
                if content["type"] as? String == "text" { try delta(content["text"] as? String) }
                else { agyMedia(content) }
            case "tool_call", "tool_call_update":
                if update["kind"] as? String == "search" { emit(.activity("Searching…")) }
                // A page read from a PDF is source material, not a new output.
                if let id = update["toolCallId"] as? String, attachmentCalls.contains(id) { return }
                // ACP tools can return an image inside a content block. Only
                // decode inline bytes, never fetch a model-supplied URI.
                for part in update["content"] as? [AgentJSON] ?? [] where part["type"] as? String == "content" {
                    if let block = part["content"] as? AgentJSON { agyMedia(block) }
                }
            default: break
            }
        }
    }

    private func agyMedia(_ content: AgentJSON) {
        switch content["type"] as? String {
        case "image":
            image(content)
        case "resource":
            guard let resource = content["resource"] as? AgentJSON,
                  let mime = resource["mimeType"] as? String, mime.hasPrefix("image/"),
                  let blob = resource["blob"] as? String else { return }
            decodeImage(blob)
        default: break
        }
    }

    private func agyPrompt(_ session: String, _ send: AgentProcess.Write) throws {
        var prompt: [AgentJSON] = [["type": "text", "text": input.text]]
        prompt += input.images.map { ["type": "image", "data": $0.base64, "mimeType": $0.mime] }
        active = true
        try send(AgentProtocol.rpc(4, "session/prompt", ["sessionId": session, "prompt": prompt]))
    }

    private func claude(_ json: AgentJSON) throws {
        if let key = json["session_id"] as? String { sessionID = key }
        switch json["type"] as? String {
        case "stream_event":
            guard let event = json["event"] as? AgentJSON else { return }
            if let part = event["delta"] as? AgentJSON, part["type"] as? String == "text_delta" {
                try delta(part["text"] as? String)
            } else if let part = event["content_block"] as? AgentJSON, part["name"] as? String == "WebSearch" {
                emit(.activity("Searching the web…"))
            } else if let part = event["content_block"] as? AgentJSON,
                      part["name"] as? String == "mcp__\(AgentAttachmentTool.server)__\(AgentAttachmentTool.name)" {
                emit(.activity("Reading attachment…"))
            }
        case "assistant":
            guard let message = json["message"] as? AgentJSON, let blocks = message["content"] as? [AgentJSON] else { return }
            for block in blocks {
                if block["type"] as? String == "image", let source = block["source"] as? AgentJSON { image(source) }
                if block["type"] as? String == "text", let text = block["text"] as? String {
                    finalAnswer = text.utf8.count <= Self.maxTextBytes ? text : nil
                }
            }
        case "result":
            let answer = json["result"] as? String
            if json["is_error"] as? Bool == true || json["subtype"] as? String != "success" {
                throw AgentFailure.reported(answer ?? "", provider: request.provider)
            }
            try finish(answer)
        default: break
        }
    }
}
