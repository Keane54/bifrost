import BifrostFoundation
import Foundation

// Changes a draft that the user may have changed, one sentence at a time, and leaves every other
// character as it is. A sentence is found by its own words, so one that the user edited isn't found
// and nothing can overwrite it.
struct DraftText {
    var text: String
    let template: DraftTemplate

    init(_ text: String, _ template: DraftTemplate) {
        self.text = text
        self.template = template
    }

    // Under its own heading only: a "Nothing" somewhere else is another sentence.
    func has(_ sentence: DraftSentence) -> Bool { range(of: sentence) != nil }

    func hasHeading(_ heading: Int) -> Bool { section(heading) != nil }

    // What the user wrote themselves under the heading: all that isn't one of the sentences.
    func ownWords(_ heading: Int, besides sentences: [DraftSentence]) -> String {
        guard hasHeading(heading) else { return "" }
        var own = String(text[span(heading)])
        // The longest first, as a short one can be inside another.
        for sentence in sentences.sorted(by: { $0.text.count > $1.text.count })
        where sentence.heading == heading {
            if let range = Self.find(sentence.text, in: own, own.startIndex..<own.endIndex) {
                own.removeSubrange(range)
            }
        }
        return own.replacing(/(?m)^\s*[-•]\s*/, with: "").trimmed()
    }

    mutating func replace(_ sentence: DraftSentence, with words: String) {
        guard let range = range(of: sentence) else { return }
        text.replaceSubrange(range, with: words)
    }

    // Other words in place of the user's own, where they stand in one piece.
    mutating func replaceOwn(_ words: String, under heading: Int, with new: String) -> Bool {
        guard !words.isEmpty, let range = Self.find(words, in: text, span(heading)) else {
            return false
        }
        text.replaceSubrange(range, with: new)
        return true
    }

    // Its line goes too when nothing else is on it.
    mutating func remove(_ sentence: DraftSentence) {
        guard let range = range(of: sentence) else { return }
        let line = text.lineRange(for: range)
        let before = text[line.lowerBound..<range.lowerBound].trimmed()
        let after = text[range.upperBound..<line.upperBound].trimmed()
        if (before.isEmpty || before == "-" || before == "•") && after.isEmpty {
            // Asked first, as the index is an old one once the line has gone.
            let isLast = line.upperBound == text.endIndex
            text.removeSubrange(line)
            if isLast, text.hasSuffix("\n") { text.removeLast() }
        } else {
            let end = text[line].hasSuffix("\n") ? "\n" : ""
            let rest = [before, after].filter { !$0.isEmpty }.joined(separator: " ")
            text.replaceSubrange(line, with: rest + end)
        }
    }

    private func range(of sentence: DraftSentence) -> Range<String.Index>? {
        Self.find(sentence.text, in: text, span(sentence.heading))
    }

    // Whole words only: "Yes" isn't in "Yesterday".
    private static func find(
        _ words: String, in text: String, _ span: Range<String.Index>
    ) -> Range<String.Index>? {
        var start = span.lowerBound
        while let range = text.range(of: words, range: start..<span.upperBound) {
            let before = range.lowerBound == text.startIndex
                ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if ![before, after].contains(where: { $0?.isLetter == true || $0?.isNumber == true }) {
                return range
            }
            start = text.index(after: range.lowerBound)
        }
        return nil
    }

    // The text under the heading, or all of it when the heading's gone.
    private func span(_ heading: Int) -> Range<String.Index> {
        guard let section = section(heading) else { return text.startIndex..<text.endIndex }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = section.first, let last = section.last else {
            return text.endIndex..<text.endIndex
        }
        return lines[first].startIndex..<lines[last].endIndex
    }

    // At the end of what's under the heading, or of the draft when the user took the heading out.
    mutating func add(_ sentence: DraftSentence) {
        var lines = lines
        guard let section = section(sentence.heading) else {
            text += (text.isEmpty ? "" : "\n") + DraftTemplate.lines(of: [sentence])[0]
            return
        }
        let last = section.last { !lines[$0].trimmed().isEmpty }
        if let last, !sentence.isItem, !Self.isItem(lines[last]) {
            lines[last] += " " + sentence.text
        } else {
            let isItem = sentence.isItem || last.map { Self.isItem(lines[$0]) } ?? false
            lines.insert(
                (isItem ? "- " : "") + sentence.text, at: last.map { $0 + 1 } ?? section.lowerBound)
        }
        text = lines.joined(separator: "\n")
    }

    // Other sentences in place of all that's under the heading.
    mutating func set(_ sentences: [DraftSentence], under heading: Int) {
        guard let section = section(heading) else {
            for sentence in sentences { add(sentence) }
            return
        }
        var lines = lines
        let last = section.last { !lines[$0].trimmed().isEmpty }
        let end = last.map { $0 + 1 } ?? section.lowerBound
        lines.replaceSubrange(section.lowerBound..<end, with: DraftTemplate.lines(of: sentences))
        text = lines.joined(separator: "\n")
    }

    // MARK: - The lines

    private var lines: [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func isItem(_ line: String) -> Bool {
        line.trimmed().hasPrefix("- ") || line.trimmed().hasPrefix("• ")
    }

    // The lines under the heading, up to the next line of the format. nil when it's gone.
    private func section(_ heading: Int) -> Range<Int>? {
        let lines = lines.map { $0.trimmed() }
        var ends = Set<String>()
        var own: String?
        for line in template.lines {
            switch line {
            case .heading(heading, let text): own = text.trimmed()
            case .heading(_, let text), .fixed(let text): ends.insert(text.trimmed())
            }
        }
        ends.remove("")
        guard let own else { return nil }
        var start = 0
        if own.isEmpty {
            // A format with no headings: all that comes after its fixed lines.
            start = (lines.lastIndex { ends.contains($0) } ?? -1) + 1
        } else {
            guard let index = lines.firstIndex(of: own) else { return nil }
            start = index + 1
        }
        let end = lines[start...].firstIndex { ends.contains($0) } ?? lines.count
        return start..<end
    }
}
