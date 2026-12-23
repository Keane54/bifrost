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

    init(_ data: Data = Data()) {
        // A slice of another Data would count from somewhere else.
        bytes = data.startIndex == 0 ? data : Data(data)
        var starts: [Int] = bytes.isEmpty ? [] : [0]
        bytes.withUnsafeBytes { raw in
            for at in 0..<max(raw.count - 1, 0) where raw[at] == UInt8(ascii: "\n") {
                starts.append(at + 1)
            }
        }
        self.starts = starts
    }

    var count: Int { starts.count }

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

    package func lineCount(_ side: DiffSide) -> Int { text(side).count }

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
