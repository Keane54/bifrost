// Where a reply has code, whose mentions stay as they are (ReplyText.breakMentions). GitHub sends
// nobody a notification from there, and a zero-width space in it would go along when somebody
// copies the code or takes a suggestion.
// Only what GitHub is sure to see as code counts: a closed fence, and a span that closes on its own
// line. With anything that can shift where code starts, which is HTML, a backtick without its pair,
// an escaped one or a pipe in a span, nothing in the text counts.
import Foundation

enum ReplyCode {
    private struct Fence {
        var mark: Unicode.Scalar
        var length: Int
        var indent: Int
        var start: Int
    }

    // The ranges with their backticks, in the order of the text.
    static func ranges(in text: [Unicode.Scalar]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var fence: Fence?
        var start = 0
        while start < text.count {
            let end = text[start...].firstIndex { $0 == "\n" || $0 == "\r" } ?? text.count
            let line = text[start..<end]
            defer { start = end + 1 }
            guard let open = fence else {
                fence = Self.fence(line)
                if fence != nil { continue }
                guard let spans = spans(line) else { return [] }
                ranges += spans
                continue
            }
            let rest = line.drop { $0 == " " }
            if rest.allSatisfy({ $0 == "\t" }) { continue }
            // In a list the fence ends with its item, and that's where a line further left is.
            let indent = rest.startIndex - line.startIndex
            if indent < open.indent { return [] }
            let run = rest.prefix { $0 == open.mark }.count
            guard run >= open.length, rest.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" })
            else { continue }
            if indent > 3 { return [] }
            ranges.append(open.start..<end)
            fence = nil
        }
        return fence == nil && !hasTag(text, outside: ranges) ? ranges : []
    }

    private static func fence(_ line: ArraySlice<Unicode.Scalar>) -> Fence? {
        let rest = line.drop { $0 == " " }
        guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
        let (length, indent) = (rest.prefix { $0 == mark }.count, rest.startIndex - line.startIndex)
        guard length >= 3, indent <= 3, mark == "~" || !rest.dropFirst(length).contains("`")
        else { return nil }
        return Fence(mark: mark, length: length, indent: indent, start: line.startIndex)
    }

    // nil: something in the line makes it unclear what's code.
    private static func spans(_ line: ArraySlice<Unicode.Scalar>) -> [Range<Int>]? {
        var spans: [Range<Int>] = []
        var open: Range<Int>?
        var at = line.startIndex
        while at < line.endIndex {
            guard line[at] == "`" else {
                at += 1
                continue
            }
            if at > line.startIndex, line[at - 1] == "\\" { return nil }
            let run = at..<at + line[at...].prefix { $0 == "`" }.count
            at = run.upperBound
            guard let first = open else {
                open = run
                continue
            }
            guard run.count == first.count else { continue }
            if line[first.upperBound..<run.lowerBound].contains("|") { return nil }
            spans.append(first.lowerBound..<run.upperBound)
            open = nil
        }
        return open == nil ? spans : nil
    }

    private static func hasTag(_ text: [Unicode.Scalar], outside code: [Range<Int>]) -> Bool {
        text.indices.dropLast().contains { at in
            guard text[at] == "<", !code.contains(where: { $0.contains(at) }) else { return false }
            let next = text[at + 1]
            return next.isASCII && next.properties.isAlphabetic
                || next == "/" || next == "!" || next == "?"
        }
    }
}
