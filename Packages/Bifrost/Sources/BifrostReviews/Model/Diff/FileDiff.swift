// The text and the rows of one file (docs/behaviour/review-diff.md). A row holds line numbers and
// never text, so a line keeps its identity when the layout, the folds or the scope change.
import Foundation

package enum DiffLayout: Sendable, Equatable {
    case unified, sideBySide
}

package enum DiffRow: Sendable, Equatable {
    // Side by side, a changed one can have both.
    case line(old: Int?, new: Int?, changed: Bool)
    // Lines left out, the same number on each side.
    case gap(old: Range<Int>, new: Range<Int>)
    // There's nothing to draw.
    case message(FileKind)
}

// The bytes of a file and where its lines start. Only "\n" ends a line, as in Git.
struct FileText: Sendable, Equatable {
    private let bytes: Data
    private let starts: [Int]
    let hasCRLF: Bool

    init(_ data: Data = Data()) {
        // A slice of another Data would count from somewhere else.
        bytes = data.startIndex == 0 ? data : Data(data)
        var starts: [Int] = bytes.isEmpty ? [] : [0]
        var hasCRLF = false
        bytes.withUnsafeBytes { raw in
            for at in raw.indices where raw[at] == UInt8(ascii: "\n") {
                if at + 1 < raw.count { starts.append(at + 1) }
                if at > 0, raw[at - 1] == UInt8(ascii: "\r") { hasCRLF = true }
            }
        }
        self.starts = starts
        self.hasCRLF = hasCRLF
    }

    // The last line has no ending.
    var isCutShort: Bool { !bytes.isEmpty && bytes.last != UInt8(ascii: "\n") }

    var count: Int { starts.count }

    func colours(_ path: String) -> CodeColours { CodeColours(bytes, path: path) }

    // Git's own rule: a NUL in the first 8,000 bytes.
    var isBinary: Bool { bytes.prefix(8000).contains(0) }

    // The size in it when it's a Git LFS pointer. A pointer is under 1,024 bytes.
    var pointerSize: Int? {
        guard bytes.count < 1024 else { return nil }
        return LFSPointer.size((0..<count).map { Substring(text($0 + 1)).utf8 })
    }

    func text(_ line: Int) -> String {
        String(decoding: parts(line).text, as: UTF8.self)
    }

    func ending(_ line: Int) -> String {
        String(decoding: parts(line).ending, as: UTF8.self)
    }

    // The line with its ending, as git compares it.
    // A line the file doesn't have is empty.
    func whole(_ line: Int) -> Data {
        guard starts.indices.contains(line - 1) else { return Data() }
        return bytes[starts[line - 1]..<(line < starts.count ? starts[line] : bytes.count)]
    }

    // How many columns each line takes in a font with one width, or nil for a line with a character
    // that font may not have. One pass over the bytes, so a million lines take no time to speak of.
    func columns(tab: Int) -> [Int?] {
        bytes.withUnsafeBytes { raw in
            starts.indices.map { index -> Int? in
                let end = index + 1 < starts.count ? starts[index + 1] : raw.count
                var columns = 0
                for at in starts[index]..<end {
                    switch raw[at] {
                    case 0x20..<0x7F: columns += 1
                    case UInt8(ascii: "\t"): columns += tab - columns % tab
                    case UInt8(ascii: "\n") where at == end - 1: break
                    case UInt8(ascii: "\r")
                    where at == end - 2 && raw[end - 1] == UInt8(ascii: "\n"):
                        break
                    default: return nil
                    }
                }
                return columns
            }
        }
    }

    private func parts(_ line: Int) -> (text: Data, ending: Data) {
        let whole = whole(line)
        let ending = Self.ending(whole)
        return (whole.dropLast(ending), whole.suffix(ending))
    }

    // How many bytes at the end of a line are its ending. A "\r" is part of it only before "\n".
    private static func ending(_ line: Data) -> Int {
        guard line.last == UInt8(ascii: "\n") else { return 0 }
        return line.dropLast().last == UInt8(ascii: "\r") ? 2 : 1
    }
}

// What there's to say about the end of a line, as two of them can read the same and still differ.
package enum LineEnd: Sendable, Equatable {
    // The last line of a file that doesn't end with a newline.
    case missing
    case crlf, lf
}

package struct FileDiff: Sendable, Equatable {
    package let kind: FileKind
    // What Git says differs. Every other line is the same on both sides.
    package let changes: [LineChange]
    private let old: FileText
    private let new: FileText

    // How many unchanged lines show around a change, as in Git's diff and on GitHub.
    private static let context = 3

    // A file with nothing to draw, such as a binary one.
    package init(_ kind: FileKind) {
        self.init(kind, [], old: FileText(), new: FileText())
    }

    // A made-up one, for a test or a stand-in. The rows come from the changes, as in a real one, so
    // it's nil when the lines between those aren't as many on both sides.
    package init?(old: [String], new: [String], changes: [LineChange]) {
        func text(_ lines: [String]) -> FileText {
            FileText(Data(lines.map { $0 + "\n" }.joined().utf8))
        }
        self.init(old: text(old), new: text(new), changes: changes)
    }

    private init(_ kind: FileKind, _ changes: [LineChange], old: FileText, new: FileText) {
        self.kind = kind
        self.changes = changes
        self.old = old
        self.new = new
    }

    // The two versions with Git's changes between them, or nil when those don't fit the texts, as
    // every number after that would be wrong.
    init?(old: FileText, new: FileText, changes: [LineChange]) {
        // A move or a new mode has no patch that says what the file is.
        if old.isBinary || new.isBinary {
            self.init(.binary)
            return
        }
        if changes.isEmpty, let size = new.pointerSize {
            self.init(.lfs(size: size))
            return
        }
        var (nextOld, nextNew) = (1, 1)
        for change in changes {
            let same = change.old.lowerBound - nextOld
            guard same >= 0, change.new.lowerBound - nextNew == same else { return nil }
            (nextOld, nextNew) = (change.old.upperBound, change.new.upperBound)
        }
        let rest = old.count + 1 - nextOld
        guard rest >= 0, new.count + 1 - nextNew == rest else { return nil }
        self.init(.text, changes, old: old, new: new)
    }

    // The line without its ending. A byte that isn't UTF-8 becomes U+FFFD.
    package func line(_ number: Int, _ side: DiffSide) -> String { text(side).text(number) }

    // The ending of the line as it is in the file: "\n", "\r\n", or "" at the end of a file that
    // has none. Two lines that read the same can differ in only this.
    package func ending(_ number: Int, _ side: DiffSide) -> String { text(side).ending(number) }

    // What to say about the end of a line: that it has none, or which one it has when that's all
    // that changed. nil for nearly every line. It's asked for every line, so it looks at the text
    // only where it has to.
    package func lineEnd(_ number: Int, _ side: DiffSide) -> LineEnd? {
        let own = text(side)
        if own.isCutShort, number == own.count { return .missing }
        guard old.hasCRLF || new.hasCRLF || old.isCutShort || new.isCutShort,
            let partner = partner(number, side)
        else { return nil }
        let other = side == .left ? new : old
        let (mine, its) = (own.whole(number), other.whole(partner))
        guard mine != its, own.text(number) == other.text(partner) else { return nil }
        return own.ending(number) == "\r\n" ? .crlf : .lf
    }

    package func lineCount(_ side: DiffSide) -> Int { text(side).count }

    // How many columns each line takes when every character is as wide as the next and a tab goes
    // to the next multiple of tab, or nil for a line with anything but plain ASCII. In the order
    // of the lines, so line 1 is the first.
    package func columns(_ side: DiffSide, tab: Int) -> [Int?] { text(side).columns(tab: tab) }

    // The line on the other side that stands next to a changed one, first with first. nil when it
    // has none.
    package func partner(_ number: Int, _ side: DiffSide) -> Int? {
        func own(_ change: LineChange) -> Range<Int> { side == .left ? change.old : change.new }
        // The first change that isn't wholly before the line.
        var (low, high) = (0, changes.count)
        while low < high {
            let middle = (low + high) / 2
            if own(changes[middle]).upperBound <= number { low = middle + 1 } else { high = middle }
        }
        guard low < changes.count, own(changes[low]).contains(number) else { return nil }
        let other = side == .left ? changes[low].new : changes[low].old
        let line = other.lowerBound + number - own(changes[low]).lowerBound
        return other.contains(line) ? line : nil
    }

    // The colours of one side by the path it has there, off the main thread. The text shows without
    // them and gets them when they're there.
    @concurrent package func colours(_ side: DiffSide, path: String) async -> CodeColours {
        text(side).colours(path)
    }

    private func text(_ side: DiffSide) -> FileText { side == .left ? old : new }

    // The rows from top to bottom. opened: the lines of gaps that somebody opened, in new lines.
    package func rows(_ layout: DiffLayout, opened: [Range<Int>] = []) -> [DiffRow] {
        guard kind == .text else { return [.message(kind)] }
        var rows: [DiffRow] = []
        var (nextOld, nextNew) = (1, 1)
        for (index, change) in changes.enumerated() {
            unchanged(
                nextNew..<change.new.lowerBound, old: nextOld, after: index > 0, before: true,
                opened, &rows)
            switch layout {
            case .unified:
                rows += change.old.map { .line(old: $0, new: nil, changed: true) }
                rows += change.new.map { .line(old: nil, new: $0, changed: true) }
            case .sideBySide:
                for at in 0..<max(change.old.count, change.new.count) {
                    rows.append(
                        .line(
                            old: at < change.old.count ? change.old.lowerBound + at : nil,
                            new: at < change.new.count ? change.new.lowerBound + at : nil,
                            changed: true))
                }
            }
            (nextOld, nextNew) = (change.old.upperBound, change.new.upperBound)
        }
        unchanged(
            nextNew..<(new.count + 1), old: nextOld, after: !changes.isEmpty, before: false,
            opened, &rows)
        return rows
    }

    // Git's heading of the hunk that starts below a gap, for a gap that ends before this new line.
    // nil when Git has none, and when only opened lines are below it.
    package func heading(under line: Int) -> String? {
        guard let next = changes.first(where: { $0.new.lowerBound >= line }),
            next.new.lowerBound - line <= Self.context
        else { return nil }
        return next.heading
    }

    // A stretch of unchanged lines: the ones next to a change, the opened ones, and gaps for the
    // rest. old is the old number of its first line.
    private func unchanged(
        _ lines: Range<Int>, old: Int, after: Bool, before: Bool, _ opened: [Range<Int>],
        _ rows: inout [DiffRow]
    ) {
        guard !lines.isEmpty else { return }
        let (start, end) = (lines.lowerBound, lines.upperBound)
        var visible = opened.map { $0.clamped(to: lines) }
        if after { visible.append(start..<min(start + Self.context, end)) }
        if before { visible.append(max(end - Self.context, start)..<end) }
        let toOld = old - start
        var next = start
        // The end counts as a last, empty stretch, so what's left before it becomes a gap.
        for range in visible.sorted(by: { $0.lowerBound < $1.lowerBound }) + [end..<end]
        where range.upperBound > next {
            if range.lowerBound > next {
                let left = next..<range.lowerBound
                rows.append(
                    .gap(old: (left.lowerBound + toOld)..<(left.upperBound + toOld), new: left))
                next = range.lowerBound
            }
            for line in next..<range.upperBound {
                rows.append(.line(old: line + toOld, new: line, changed: false))
            }
            next = range.upperBound
        }
    }

    // The new lines that these old ones are, or nil when one of them changed, when something came
    // in between them, or when they could as well be a copy of them (LineTwins).
    // It's for all the lines somebody asks about at once, as they share the work.
    func moved(_ lines: [ClosedRange<Int>]) -> [ClosedRange<Int>?] {
        var moved = lines.map(shifted)
        let asked = moved.indices.compactMap { at in
            moved[at].map { (at: at, move: (lines: lines[at], now: $0)) }
        }
        if asked.isEmpty { return moved }
        let sure = LineTwins(old, new, changes).rulesOut(asked.map(\.move))
        for (one, isSure) in zip(asked, sure) where !isSure { moved[one.at] = nil }
        return moved
    }

    private func shifted(_ lines: ClosedRange<Int>) -> ClosedRange<Int>? {
        guard lines.lowerBound >= 1, lines.upperBound <= old.count else { return nil }
        var shift = 0
        for change in changes where change.old.lowerBound <= lines.upperBound {
            // New lines before the first one only push it down.
            let touches =
                change.old.isEmpty
                ? change.old.lowerBound > lines.lowerBound
                : change.old.upperBound > lines.lowerBound
            if touches { return nil }
            shift = change.new.upperBound - change.old.upperBound
        }
        return (lines.lowerBound + shift)...(lines.upperBound + shift)
    }
}
