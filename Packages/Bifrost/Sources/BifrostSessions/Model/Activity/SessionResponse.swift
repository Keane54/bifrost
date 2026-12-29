import BifrostFoundation

// What's kept of a session's last response: how it starts, as Markdown, and how it ends, as that's
// where a question in ordinary words is. The secrets are masked before anything is cut
// (ActivityText). It lives in memory only and never goes in a log.
package struct SessionResponse: Sendable, Equatable {
    // The whole response, or the start of a long one up to the end of a line.
    package let text: String
    // There's more of it in the session.
    package let isCut: Bool
    // The question that a turn ended on, and the text without it.
    package let question: String
    package let beforeQuestion: String

    // message has the first characters of the response, and end the last ones when that isn't all
    // of it. nil for a response with nothing in it.
    package init?(_ message: String?, end: String?) {
        guard let message, let start = Self.shown(message) else { return nil }
        // A session with an older mod doesn't say that there's more.
        isCut = end != nil || message.count >= ActivityText.responseMax
        text = isCut ? Self.cut(start) : start
        question = Self.question(end.flatMap(Self.shown) ?? start)
        beforeQuestion = Self.without(question, start) ?? text
    }

    private static func shown(_ text: String) -> String? {
        let clean = cleanText(ActivityText.masked(text, isCommand: false), lines: true).trimmed()
        return clean.isEmpty ? nil : clean
    }

    // MARK: - The start

    // Up to the end of a line, with the block of code it ends in closed. A last line that has most
    // of the text is cut between two words instead. Either way half a token goes with it.
    private static func cut(_ text: String) -> String {
        var end = text.lastIndex(of: "\n") ?? text.startIndex
        var mark = ""
        if text[..<end].count < text.count / 2 {
            end = text.lastIndex(where: \.isWhitespace) ?? text.endIndex
            mark = "…"
        }
        var lines = text[..<end].split(separator: "\n", omittingEmptySubsequences: false)
        guard let fence = openFence(lines) else { return String(text[..<end]).trimmed() + mark }
        // A block with nothing in it yet isn't worth showing.
        if fence.line == lines.count - 1 {
            lines.removeLast()
            return lines.joined(separator: "\n").trimmed()
        }
        return lines.joined(separator: "\n") + mark + "\n" + fence.closing
    }

    private struct Fence {
        var line: Int
        var closing: String
    }

    // The block of code that's open after these lines, if any.
    private static func openFence(_ lines: [Substring]) -> Fence? {
        var open: Fence?
        for (index, line) in lines.enumerated() { open = fence(after: line, index, open) }
        return open
    }

    private static func fence(after line: Substring, _ index: Int, _ open: Fence?) -> Fence? {
        let indent = line.prefix(while: \.isWhitespace)
        let own = line.dropFirst(indent.count)
        guard let letter = own.first, letter == "`" || letter == "~" else { return open }
        let marks = own.prefix { $0 == letter }
        let rest = own.dropFirst(marks.count)
        if let open {
            let closes = String(open.closing.drop(while: \.isWhitespace))
            let isEnd = marks.hasPrefix(closes) && rest.allSatisfy(\.isWhitespace)
            return isEnd ? nil : open
        }
        // ```one``` in a line isn't a block.
        guard marks.count >= 3, letter == "~" || !rest.contains("`") else { return nil }
        return Fence(line: index, closing: String(indent + marks))
    }

    // MARK: - The question

    // The last paragraph that asks something, with what's after it, such as a list to choose from.
    // Without one it's the last paragraph, as Claude Code also takes an offer for a question.
    private static func question(_ text: String) -> String {
        let starts = paragraphs(text)
        let near = starts.enumerated().filter { _, start in
            text[start...].count <= ActivityText.questionMax
        }
        let asking = near.last { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : text.endIndex
            return text[start..<end].contains { "?？؟".contains($0) }
        }
        guard let start = (asking ?? near.last)?.element else {
            return ActivityText.end(of: text, max: ActivityText.questionMax)
        }
        return String(text[start...])
    }

    // Where each paragraph starts. An empty line in a block of code doesn't end one.
    private static func paragraphs(_ text: String) -> [String.Index] {
        var starts: [String.Index] = []
        var (open, isAfterEmpty) = (Fence?.none, true)
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
        {
            let isEmpty = line.allSatisfy(\.isWhitespace)
            if isAfterEmpty, !isEmpty, open == nil { starts.append(line.startIndex) }
            isAfterEmpty = isEmpty
            open = fence(after: line, index, open)
        }
        return starts
    }

    // The text up to the question, or nil when it isn't in there. The start of a long response can
    // end in the middle of it.
    private static func without(_ question: String, _ text: String) -> String? {
        let isPart = question.hasPrefix("…")
        let question = isPart ? question.dropFirst() : question[...]
        let first = question.prefix { $0 != "\n" }
        guard let place = text.ranges(of: first).last,
            question.hasPrefix(text[place.lowerBound...])
        else { return nil }
        let rest = String(text[..<place.lowerBound]).trimmed()
        return isPart && !rest.isEmpty ? rest + "…" : rest
    }
}
