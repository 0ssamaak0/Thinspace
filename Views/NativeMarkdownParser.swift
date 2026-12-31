import SwiftUI
import Textual
@_spi(Textual) import SwiftUIMath

/// Foundation normally consumes Markdown escapes and emphasis *before* Textual
/// looks for math. Protect complete equations first so TeX such as a_i, \{, and
/// matrix row breaks reaches the typesetter intact.
final class NativeMarkdownParser: MarkupParser, Equatable {
    nonisolated static func == (lhs: NativeMarkdownParser, rhs: NativeMarkdownParser) -> Bool { lhs === rhs }

    // Reuse Textual's inline attachments while a paragraph is growing. Keep
    // this bounded cache per transcript, including for temporary chats.
    private final class CachedMath {
        let value: AnyAttachment?
        init(_ value: AnyAttachment?) { self.value = value }
    }
    private let cache = NSCache<NSString, CachedMath>()

    init() {
        cache.countLimit = 256
        cache.totalCostLimit = 512 * 1024
    }

    private struct Equation {
        let original: String
        let latex: String
        let display: Bool
    }

    // Skip inline code, Markdown destinations and escaped delimiters. A dollar
    // pair needs non-space inner edges and must not end before a price digit.
    private static let patterns = try! NSRegularExpression(pattern: #"""
        (?xs)
          (`++|~{3,}+).*?\1 | \]\([^\r\n)]*\) | \\[\\$]
        | \\\((.+?)\\\) | \\\[(.+?)\\\]
        | \$\$(.+?)\$\$
        | (?<!\$)\$(?![\s$])((?:\\[^\r\n]|[^$`\\\r\n])++)(?<!\s)\$(?![0-9])
        """#)

    func attributedString(for input: String) throws -> AttributedString {
        var equations: [Unicode.Scalar: Equation] = [:]
        let source = Self.protectMath(in: input, equations: &equations)
        guard var parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)),
              !parsed.characters.isEmpty else { return AttributedString(input) }

        // A provider can suggest any URL. Only actual local attachment cards
        // get to load images. Keep the Markdown alt text and never issue a fetch.
        parsed.imageURL = nil
        guard !equations.isEmpty else { return parsed }

        var output = AttributedString()
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let scalars = text.unicodeScalars
            var start = scalars.startIndex
            for index in scalars.indices {
                let scalar = scalars[index]
                guard (0xe000...0xf8ff).contains(scalar.value), let equation = equations[scalar] else { continue }
                if index > start {
                    output.append(AttributedString(String(scalars[start..<index]), attributes: run.attributes))
                }
                var attributes = run.attributes
                if !Self.isLiteral(run), let math = attachment(for: equation) {
                    attributes.textual.attachment = math
                    output.append(AttributedString("\u{fffc}", attributes: attributes))
                } else {
                    output.append(AttributedString(equation.original, attributes: attributes))
                }
                start = scalars.index(after: index)
            }
            output.append(AttributedString(String(scalars[start...]), attributes: run.attributes))
        }
        return output
    }

    private static func isLiteral(_ run: AttributedString.Runs.Run) -> Bool {
        if case .codeBlock = run.presentationIntent?.components.first?.kind { return true }
        return run.inlinePresentationIntent?.intersection([.code, .inlineHTML, .blockHTML]).isEmpty == false
    }

    private static func protectMath(in input: String, equations: inout [Unicode.Scalar: Equation]) -> String {
        // Most paragraphs have no delimiters. Skip the Unicode substring searches in that case.
        guard input.utf8.contains(where: { $0 == UInt8(ascii: "$") || $0 == UInt8(ascii: "\\") }) else { return input }
        guard input.contains("$") || input.contains(#"\("#) || input.contains(#"\["#) else { return input }
        var result = ""
        var start = input.startIndex
        var token: UInt32 = 0xe000
        let reserved = Set(input.unicodeScalars.filter { (0xe000...0xf8ff).contains($0.value) })
        let range = NSRange(input.startIndex..., in: input)
        for match in patterns.matches(in: input, range: range) {
            guard let group = (2...5).first(where: { match.range(at: $0).location != NSNotFound }),
                  let body = Range(match.range(at: group), in: input),
                  let whole = Range(match.range, in: input) else { continue }
            // Single-scalar placeholders preserve surrounding emphasis and links.
            while token <= 0xf8ff, reserved.contains(Unicode.Scalar(token)!) { token += 1 }
            guard token <= 0xf8ff, let marker = Unicode.Scalar(token) else { break }
            let display = group == 3 || group == 4
            let latex = input[body].trimmingCharacters(in: .whitespacesAndNewlines)
            equations[marker] = Equation(original: String(input[whole]), latex: latex, display: display)
            result += input[start..<whole.lowerBound]
            if display, result.last?.isNewline == true { result += "\n" }
            result.unicodeScalars.append(marker)
            if display, input[whole.upperBound...].first?.isNewline == true { result += "\n" }
            start = whole.upperBound
            token += 1
        }
        if equations.isEmpty { return input }
        result += input[start...]
        return result
    }

    private func attachment(for equation: Equation) -> AnyAttachment? {
        let key = ((equation.display ? "D" : "I") + equation.latex) as NSString
        if let cached = cache.object(forKey: key) { return cached.value }
        let attachment = Self.makeAttachment(for: equation)
        cache.setObject(CachedMath(attachment), forKey: key, cost: 256 + key.length * 4)
        return attachment
    }

    private static func makeAttachment(for equation: Equation) -> AnyAttachment? {
        let latex = equation.latex
        guard !latex.isEmpty, latex.utf8.count <= 8192, isBalanced(latex) else { return nil }

        // SwiftUIMath returns zero bounds for unsupported commands. Use the same
        // measurement API as Textual so a failed typeset remains readable TeX.
        let bounds = Math.typographicBounds(for: latex, fitting: .unspecified,
                                            font: .init(name: .latinModern, size: 17),
                                            style: equation.display ? .display : .text)
        guard bounds.width.isFinite, bounds.width > 0, bounds.size.height > 0 else { return nil }

        let delimiter = equation.display ? "$$" : "$"
        var protected = delimiter
        for scalar in latex.unicodeScalars {
            if scalar.isASCII && !CharacterSet.alphanumerics.contains(scalar) && scalar != " " {
                protected += "&#\(scalar.value);"
            } else {
                protected.unicodeScalars.append(scalar)
            }
        }
        protected += delimiter
        let parser = AttributedStringMarkdownParser.inlineMarkdown(syntaxExtensions: [.math])
        return (try? parser.attributedString(for: protected))?.textual.attachment
    }

    private static func isBalanced(_ latex: String) -> Bool {
        var depth = 0
        var escaped = false
        for character in latex {
            if escaped { escaped = false; continue }
            if character == "\\" { escaped = true }
            if character == "{" { depth += 1 }
            if character == "}" { depth -= 1 }
            if depth < 0 || depth > 64 { return false }
        }
        return depth == 0 && !escaped
    }
}
