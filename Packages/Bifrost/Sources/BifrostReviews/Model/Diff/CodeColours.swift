// The colours of the code of one file (docs/behaviour/review-diff.md, "Colours"): which places of
// each line are a comment, a string, a number, a keyword, a type or a function. It's only ever
// ranges beside the text, so a mistake here is a wrong colour and never a wrong character.
import Foundation

package enum CodeKind: Sendable, Equatable {
    case comment, string, number, keyword, type
    // A name right before a bracket.
    case function
}

package struct CodeColour: Sendable, Equatable {
    // UTF-16 units in the text of the line, as AppKit counts them.
    package let range: Range<Int>
    package let kind: CodeKind
}

package struct CodeColours: Sendable, Equatable {
    // Nothing is read in a larger file, and a longer line stays plain.
    package static let maxBytes = 4 << 20
    package static let maxLine = 5000

    // One entry for each line, or none at all for a file that stays plain.
    private let lines: [[CodeColour]]

    package static let plain = CodeColours(lines: [])

    private init(lines: [[CodeColour]]) {
        self.lines = lines
    }

    // The colours of a whole file, by its name.
    package init(_ text: Data, path: String) {
        guard text.count <= Self.maxBytes,
            let language = CodeLanguage.of(path, start: text.prefix(80))
        else {
            self = .plain
            return
        }
        let bytes = [UInt8](text)
        self.init(lines: Self.split(language.scan(bytes), of: bytes))
    }

    // The colours of a line from 1, in order and never over each other.
    package func line(_ number: Int) -> [CodeColour] {
        lines.indices.contains(number - 1) ? lines[number - 1] : []
    }

    // The marks are places in the bytes of the file, and one can run over several lines.
    private static func split(_ marks: [CodeMark], of bytes: [UInt8]) -> [[CodeColour]] {
        var lines: [[CodeColour]] = []
        var (start, next) = (0, 0)
        while start < bytes.count {
            let newline = bytes[start...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.count
            var end = newline
            if end < bytes.count, end > start, bytes[end - 1] == UInt8(ascii: "\r") { end -= 1 }
            var here: [CodeMark] = []
            while next < marks.count, marks[next].start < newline {
                let mark = marks[next]
                let (from, to) = (max(mark.start, start), min(mark.end, end))
                if from < to { here.append(CodeMark(start: from, end: to, kind: mark.kind)) }
                if mark.end > newline { break }
                next += 1
            }
            lines.append(end - start > maxLine ? [] : units(here, in: bytes[start..<end]))
            start = newline + 1
        }
        return lines
    }

    // From bytes to UTF-16 units. A line with a bad byte stays plain, as its text has another
    // character there.
    private static func units(_ marks: [CodeMark], in line: ArraySlice<UInt8>) -> [CodeColour] {
        guard !marks.isEmpty else { return [] }
        let start = line.startIndex
        guard line.contains(where: { $0 >= 0x80 }) else {
            return marks.map {
                CodeColour(range: ($0.start - start)..<($0.end - start), kind: $0.kind)
            }
        }
        guard String(bytes: line, encoding: .utf8) != nil else { return [] }
        var (at, unit) = (start, 0)
        func units(to end: Int) -> Int {
            while at < end {
                // One for the first byte of each character, and two for one of four bytes.
                unit += line[at] & 0xC0 == 0x80 ? 0 : line[at] >= 0xF0 ? 2 : 1
                at += 1
            }
            return unit
        }
        return marks.map { mark in
            let from = units(to: mark.start)
            return CodeColour(range: from..<units(to: mark.end), kind: mark.kind)
        }
    }
}
