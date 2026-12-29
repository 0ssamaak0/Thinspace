import Foundation

/// Runs CLI work on a worker queue, including pipe reads, JSON and image
/// conversions. No shell is involved, and prompts are never command arguments.
final class AgentProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var running: Process?
    private var cancelled = false
    private var timedOut = false

    static var searchPaths: [String] {
        let user = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return (["/opt/homebrew/bin", "/usr/local/bin", user + "/.local/bin", user + "/.npm-global/bin",
                 user + "/.volta/bin", user + "/.bun/bin", "/usr/bin", "/bin"] + paths)
            .filter { $0.hasPrefix("/") }
    }

    static func executable(_ provider: LLMProvider) -> URL? {
        for directory in searchPaths {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(provider.executableName)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    func cancel(timeout: Bool = false) {
        let child = lock.withLock {
            cancelled = true
            timedOut = timedOut || timeout
            return running
        }
        guard let child, child.isRunning else { return }
        child.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    func check() throws {
        try lock.withLock {
            if timedOut { throw AgentFailure("The CLI took too long to respond. Try again.") }
            if cancelled { throw CancellationError() }
        }
    }

    func work<T>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try self.check()
                        continuation.resume(returning: try operation())
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { self.cancel() }
    }

    typealias Write = (AgentJSON) throws -> Void
    typealias Receive = (Data, Write) throws -> Bool

    /// A callback returning true ends a request even when the CLI is a server.
    /// stderr is deliberately discarded. The structured response is the source
    /// of errors, and a full stderr pipe must never block the agent.
    @discardableResult
    func run(_ executable: URL, _ args: [String], cwd: URL, timeout: TimeInterval,
             input: AgentJSON? = nil, receive: Receive) throws -> Int32 {
        try check()
        let child = Process()
        child.executableURL = executable
        child.arguments = args
        child.currentDirectoryURL = cwd
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = Self.searchPaths.joined(separator: ":")
        environment["NO_COLOR"] = "1"
        child.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        let writer = stdin.fileHandleForWriting, reader = stdout.fileHandleForReading
        // A disappearing CLI must fail the write, never terminate Thinspace.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        func send(_ object: AgentJSON) throws {
            var bytes = try JSONSerialization.data(withJSONObject: object)
            bytes.append(10)
            try writer.write(contentsOf: bytes)
        }
        let watchdog = DispatchWorkItem { [weak self, weak child] in
            guard let self, let child, self.lock.withLock({ self.running === child }) else { return }
            self.cancel(timeout: true)
        }
        try child.run()
        lock.withLock { running = child }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer {
            watchdog.cancel()
            try? reader.close()
            try? writer.close()
            lock.withLock { running = nil }
            if child.isRunning {
                child.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                    if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                }
            }
        }
        try check()
        if let input { try send(input) } else { try writer.close() }
        var pending = Data()
        while true {
            try check()
            let data = reader.availableData
            if data.isEmpty { break }
            pending.append(data)
            guard pending.count <= 40 * 1024 * 1024 else { throw AgentFailure("The CLI returned an oversized response.") }
            while let end = pending.firstIndex(of: 10) {
                let line = pending.prefix(upTo: end)
                pending.removeSubrange(...end)
                if !line.isEmpty, try receive(Data(line), send) { try check(); return 0 }
            }
        }
        try check()
        if !pending.isEmpty, try receive(Data(pending), send) { return 0 }
        child.waitUntilExit()
        try check()
        return child.terminationStatus
    }

    func capture(_ executable: URL, _ args: [String], cwd: URL, timeout: TimeInterval = 10) throws -> (Int32, String) {
        var output = Data()
        let status = try run(executable, args, cwd: cwd, timeout: timeout) { line, _ in
            if output.count < 1024 * 1024 { output.append(line); output.append(10) }
            return false
        }
        return (status, String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
