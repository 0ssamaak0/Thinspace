import CoreGraphics
import Foundation
import ImageIO

/// Compile with Thinspace's native clients as described in docs/testing-2.0.md.
/// Only an explicit --live for one provider can send a pair of sample prompts.
@main
struct CheckNative {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let live = arguments.first == "--live"
        let providers: [LLMProvider]
        if arguments.isEmpty {
            providers = LLMProvider.allCases
        } else if live, arguments.count == 2,
                  let provider = LLMProvider.allCases.first(where: { $0.executableName == arguments[1] }) {
            providers = [provider]
        } else {
            print("Usage: check-native [--live claude|codex|agy]")
            exit(64)
        }

        var failed = false
        for provider in providers {
            do {
                let info = try AgentCatalog.inspect(provider, in: .home, client: AgentProcess(), includingModels: true)
                print(provider.cliName, info.version, "·", info.availability.label, "·", info.models.count, "models")
                if let error = info.modelError { throw AgentFailure(error) }
                if live { try await exercise(provider, info) }
            } catch {
                failed = true
                print(provider.cliName, (error as? AgentFailure)?.message ?? "Couldn’t complete the check.")
            }
        }
        if failed { exit(1) }
    }

    static func exercise(_ provider: LLMProvider, _ info: AgentInfo) async throws {
        guard info.availability == .ready, let executable = info.executable else {
            throw AgentFailure("No sample sent. Check installation and sign-in.")
        }
        let candidates = info.models.filter(\.supportsImages)
        guard let model = candidates.first(where: \.isDefault) ?? candidates.first else {
            throw AgentFailure("No model with image support was found.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let note = root.appendingPathComponent("Note.txt")
        let picture = root.appendingPathComponent("Sample.png")
        let code = "THIN-" + UUID().uuidString.prefix(6)
        try Data("Lookup code \(code)".utf8).write(to: note)
        try makeImage(picture)

        print("Testing", model.name, "with two synthetic messages. Provider quota applies.")
        var session: String?
        for step in 0...1 {
            let prompt = step == 0
                ? "Return a single CSV row containing the left color, right color and lookup code from the attachments. Use a fenced block with opening line ```artifact report.csv. No tools."
                : "Repeat only the lookup code from the previous message. No tools."
            let effort = step == 0 ? model.efforts.first : model.efforts.dropFirst().first ?? model.defaultEffort
            let request = AgentRequest(provider: provider, model: model, effort: effort, session: session,
                                       temporary: false, text: prompt, files: step == 0 ? [picture, note] : [])
            var answer = ""
            for try await event in AgentProtocol.stream(request, executable: executable, workspace: .home) {
                switch event {
                case .delta(let piece): answer += piece
                case .replace(let value): answer = value
                case .session(let id): session = id
                default: break
                }
            }
            if step == 0 {
                let result = try NativeArtifacts.render(ChatMessage(role: .assistant, text: answer),
                                                        workspace: NativeWorkspace(root: root), chatID: UUID())
                guard session?.isEmpty == false, let file = result.attachments.first,
                      file.pathExtension == "csv",
                      let csv = try? String(contentsOf: file, encoding: .utf8).lowercased(),
                      csv.range(of: "blue.*yellow.*" + code.lowercased(), options: .regularExpression) != nil else {
                    throw AgentFailure("The first turn lacked a session or the expected CSV contents.")
                }
                print("Verified image, note and CSV.")
            } else if !answer.contains(code) {
                throw AgentFailure("The follow-up did not recall the code.")
            }
        }
        print("Verified conversation resume.")
    }

    static func makeImage(_ url: URL) throws {
        guard let context = CGContext(data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw AgentFailure("Unable to create the test image.")
        }
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        context.setFillColor(red: 1, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 128, y: 0, width: 128, height: 128))
        guard let image = context.makeImage() else { throw AgentFailure("Unable to draw the test image.") }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw AgentFailure("Unable to write the test image.") }
    }
}
