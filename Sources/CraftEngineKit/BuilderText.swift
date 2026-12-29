import Foundation

/// The builder writes Markdown. This is its text with the formatting drawn, for one `Text`: bold, italics and code in a
/// line, headings in bold, code blocks as they were written. Lists and tables stay as typed.
public enum BuilderText {
    public static func formatted(_ text: String) -> AttributedString {
        var blocks: [AttributedString] = []
        var paragraph: [Substring] = []
        /// The fence that closes the code block we're in, and its lines.
        var code: (fence: String, lines: [Substring])?

        func endParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(inline(paragraph.joined(separator: "\n")))
            paragraph = []
        }
        func endCode() {
            guard let block = code else { return }
            var text = AttributedString(block.lines.joined(separator: "\n"))
            text.inlinePresentationIntent = .code
            blocks.append(text)
            code = nil
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = code?.fence {
                if trimmed.hasPrefix(fence), trimmed.allSatisfy({ $0 == fence.first }) { endCode() } else { code?.lines.append(line) }
            } else if let fence = openingFence(trimmed) {
                endParagraph()
                code = (fence, [])
            } else if let heading = heading(trimmed) {
                endParagraph()
                blocks.append(heading)
            } else if trimmed.isEmpty {
                endParagraph()
                blocks.append(AttributedString())
            } else {
                paragraph.append(line)
            }
        }
        endParagraph()
        endCode()

        var result = AttributedString()
        for (i, block) in blocks.enumerated() {
            if i > 0 { result += AttributedString("\n") }
            result += block
        }
        return result
    }

    /// ``` or ~~~, three or more, with at most a language after it.
    private static func openingFence(_ line: String) -> String? {
        guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
        let fence = line.prefix { $0 == mark }
        guard fence.count >= 3, !(mark == "`" && line.dropFirst(fence.count).contains("`")) else { return nil }
        return String(fence)
    }

    private static func heading(_ line: String) -> AttributedString? {
        let marks = line.prefix { $0 == "#" }
        let rest = line.dropFirst(marks.count)
        guard (1...6).contains(marks.count), rest.first?.isWhitespace == true else { return nil }
        return inline(rest.trimmingCharacters(in: .whitespaces)).transformingAttributes(\.inlinePresentationIntent) {
            $0.value = ($0.value ?? []).union(.stronglyEmphasized)
        }
    }

    /// A paragraph's own formatting. Nothing in it opens with a click, because a label can hide where it goes: a link
    /// or a picture is its label with the address written out.
    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        var result = AttributedString()
        for (link, picture, range) in parsed.runs[\.link, \.imageURL] {
            var piece = AttributedString(parsed[range])
            guard let address = (picture ?? link)?.absoluteString else {
                result += piece
                continue
            }
            piece.link = nil
            piece.imageURL = nil
            result += piece
            let label = String(piece.characters)
            // A bare address is its own label, with or without its scheme.
            if label.isEmpty || !(address.hasSuffix(label) || address.removingPercentEncoding?.hasSuffix(label) == true) {
                result += AttributedString(label.isEmpty ? address : " (\(address))")
            }
        }
        return result
    }
}
