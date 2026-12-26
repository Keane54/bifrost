// The patch of a held change, as the card shows it and as Apply checks it (docs/behaviour/
// reviews.md, "The state"). When the PR head moves before the user applies a held change, Bifrost
// rebuilds it on the new head and pushes only when the rebuilt patch is the one the user saw: the
// same files and hunks with every line byte for byte, white space and line ends included, and
// only the line numbers in the hunk headers free to move.
import Foundation

// One hunk of a file: its "@@ -oldStart,oldCount +newStart,newCount @@ heading" line and the
// lines under it, each with its first character (" ", "+", "-", or "\" for a no-newline marker)
// and without its newline. The heading is what git writes after the second @@, without the space
// before it. Equatable compares text the Swift way, where canonically equal lines are equal, so
// HeldPatch.same compares bytes instead.
package struct PatchHunk: Sendable, Equatable {
    package var oldStart: Int
    package var oldCount: Int
    package var newStart: Int
    package var newCount: Int
    package var heading: String
    package var lines: [String]

    package init(
        oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, heading: String,
        lines: [String]
    ) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.heading = heading
        self.lines = lines
    }
}

// One file of a patch: its header lines from "diff --git" up to its first hunk, the path the
// card names it by (as DiffLines reads it), whether git shows it as binary, and its hunks.
package struct PatchFile: Sendable, Equatable {
    package var header: [String]
    package var path: String
    package var binary: Bool
    package var hunks: [PatchHunk]

    package init(header: [String], path: String, binary: Bool, hunks: [PatchHunk]) {
        self.header = header
        self.path = path
        self.binary = binary
        self.hunks = hunks
    }
}

package enum HeldPatch {
    // The files of a git diff, or nil when it isn't one Bifrost can show: it had a byte that isn't
    // UTF-8 (the runner turns one into U+FFFD, so the card would show something other than the
    // file), or it isn't a git diff at all (see scan). Size doesn't matter, as git's own output
    // limit caps it.
    package static func files(_ patch: String) -> [PatchFile]? {
        guard !lossy(patch), let scanned = scan(patch) else { return nil }
        return scanned.map { file in
            let header = file.header.map(text)
            return PatchFile(
                header: header,
                path: DiffLines.parse(header.joined(separator: "\n")).first?.path ?? "",
                binary: file.binary,
                hunks: file.hunks.map { hunk in
                    PatchHunk(
                        oldStart: hunk.oldStart, oldCount: hunk.oldCount, newStart: hunk.newStart,
                        newCount: hunk.newCount, heading: text(hunk.heading),
                        lines: hunk.lines.map(text))
                })
        }
    }

    // Whether Bifrost can show the patch. One it can't is never applied, since you have to be able
    // to see what goes.
    package static func canShow(_ patch: String) -> Bool { files(patch) != nil }

    // The files a git diff changes and the lines it adds and removes, or nil when it isn't a git
    // diff. It reads the raw output, so a patch with a byte that isn't UTF-8 still has its stat. A
    // binary file counts as a file with no lines.
    package static func stat(_ patch: String) -> DiffStat? {
        guard let scanned = scan(patch) else { return nil }
        var added = 0
        var removed = 0
        for line in scanned.lazy.flatMap(\.hunks).flatMap(\.lines) {
            if line.first == Byte.plus { added += 1 }
            if line.first == Byte.minus { removed += 1 }
        }
        return DiffStat(files: scanned.count, added: added, removed: removed)
    }

    // True when the rebuilt patch is the one the user saw. Both have to be git diffs with no lossy
    // byte, with the same files in the same order. A file's header lines have to match, except the
    // index line of a text file, whose old blob moves when the head changed the file outside the
    // hunks; a binary file shows no lines, so its index line has to match too. Each pair of hunks
    // has to have the same counts, heading and lines, compared as UTF-8 bytes since String ==
    // treats canonically equal text as equal, and only the start lines may differ. There's no size
    // limit here, so a large patch whose line numbers grow a digit still matches.
    package static func same(_ seen: String, _ rebuilt: String) -> Bool {
        guard !lossy(seen), !lossy(rebuilt), let seen = scan(seen), let rebuilt = scan(rebuilt),
            seen.count == rebuilt.count
        else { return false }
        return zip(seen, rebuilt).allSatisfy { seen, rebuilt in
            seen.binary == rebuilt.binary
                && bytesEqual(compared(seen), compared(rebuilt))
                && seen.hunks.count == rebuilt.hunks.count
                && zip(seen.hunks, rebuilt.hunks).allSatisfy { seen, rebuilt in
                    seen.oldCount == rebuilt.oldCount && seen.newCount == rebuilt.newCount
                        && seen.heading.elementsEqual(rebuilt.heading)
                        && bytesEqual(seen.lines, rebuilt.lines)
                }
        }
    }

    // True when another change to this one file left more places that look like where a hunk goes.
    // Git may then have put the hunk in the new one, and the patch looks the same in both. A copy
    // right next to the lines changes what's above or below them, so the context of one side is
    // enough, unless it's cut short by the end of the file and says too little.
    static func isCopied(_ patch: String, before: Data, after: Data) -> Bool {
        let hunks = (scan(patch) ?? []).flatMap(\.hunks)
        let (before, after) = (lines(before), lines(after))
        return hunks.contains { hunk in
            let shown = hunk.lines.filter { $0.first != Byte.backslash }
            let isContext = { (line: Line) in line.first == nil || line.first == Byte.space }
            let above = shown.prefix(while: isContext).count
            let below = shown.reversed().prefix(while: isContext).count
            let old = shown.filter { $0.first != Byte.plus }.map { ArraySlice($0.dropFirst()) }
            var parts = [old]
            if above >= 3 { parts.append(Array(old.dropLast(below))) }
            if below >= 3 { parts.append(Array(old.dropFirst(above))) }
            return parts.contains { places(of: $0, in: after) > places(of: $0, in: before) }
        }
    }

    private static func lines(_ file: Data) -> [ArraySlice<UInt8>] {
        Array(file).split(separator: Byte.newline, omittingEmptySubsequences: false)
    }

    private static func places(of part: [ArraySlice<UInt8>], in file: [ArraySlice<UInt8>]) -> Int {
        guard let first = part.first, file.count >= part.count else { return 0 }
        return (0...(file.count - part.count)).count { at in
            file[at] == first && file[at..<(at + part.count)].elementsEqual(part)
        }
    }

    // MARK: - The scan, which the review's own diff reads too (PatchSection)

    // One line of the text: its bytes up to the newline.
    typealias Line = Substring.UTF8View

    // A file as the scan finds it, with slices of the text's lines, so nothing is copied until
    // files needs the strings.
    struct ScannedFile {
        var header: ArraySlice<Line>
        var binary: Bool
        var hunks: [ScannedHunk]
    }

    struct ScannedHunk {
        var oldStart: Int
        var oldCount: Int
        var newStart: Int
        var newCount: Int
        var heading: Line
        var lines: ArraySlice<Line>
    }

    enum Byte {
        static let newline = UInt8(ascii: "\n")
        static let space = UInt8(ascii: " ")
        static let plus = UInt8(ascii: "+")
        static let minus = UInt8(ascii: "-")
        static let backslash = UInt8(ascii: "\\")
        static let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
    }

    // The lines git writes between "diff --git" and a file's first hunk. Without --binary, a
    // binary file gets one "Binary files" line.
    private static let headerStarts = [
        "old mode ", "new mode ", "deleted file mode ", "new file mode ", "copy from ", "copy to ",
        "rename from ", "rename to ", "similarity index ", "dissimilarity index ", "index ", "--- ",
        "+++ ", "Binary files ",
    ]

    // The files of a git diff. The text splits on the newline byte alone, so a "\r" stays at the
    // end of its line, where a split on Characters would keep "\r\n" together. Every line has to
    // belong to a file's header or to a hunk, so no byte goes unchecked: it's nil for a text that
    // doesn't end in a newline or start with "diff --git", a header line git doesn't write, a bad
    // @@ line, or a hunk whose lines don't add up to its counts. The scan only walks the lines
    // there are, so absurd counts can't make it loop.
    static func scan(_ patch: String) -> [ScannedFile]? {
        guard patch.utf8.last == Byte.newline else { return nil }
        var lines = patch.utf8.split(separator: Byte.newline, omittingEmptySubsequences: false)
        lines.removeLast()
        var files: [ScannedFile] = []
        var at = 0
        while at < lines.count {
            guard lines[at].starts(with: "diff --git ".utf8) else { return nil }
            let first = at
            at += 1
            while at < lines.count, !lines[at].starts(with: "diff --git ".utf8),
                !lines[at].starts(with: "@@".utf8)
            {
                guard headerStarts.contains(where: { lines[at].starts(with: $0.utf8) }) else {
                    return nil
                }
                at += 1
            }
            let header = lines[first..<at]
            var hunks: [ScannedHunk] = []
            while at < lines.count, lines[at].starts(with: "@@".utf8) {
                guard let hunk = scannedHunk(lines, &at) else { return nil }
                hunks.append(hunk)
            }
            guard let file = scannedFile(header, hunks) else { return nil }
            files.append(file)
        }
        return files.isEmpty ? nil : files
    }

    // A file from its header and hunks. A file with hunks has its "--- " and "+++ " lines last in
    // its header, and one without (a mode change, a rename, an empty or a binary file) has
    // neither, as git writes them.
    private static func scannedFile(_ header: ArraySlice<Line>, _ hunks: [ScannedHunk])
        -> ScannedFile?
    {
        let markers = header.filter { $0.starts(with: "--- ".utf8) || $0.starts(with: "+++ ".utf8) }
        let binary = header.contains { $0.starts(with: "Binary files ".utf8) }
        if hunks.isEmpty {
            guard markers.isEmpty else { return nil }
        } else {
            let last = Array(header.suffix(2))
            guard !binary, markers.count == 2, last.count == 2,
                last[0].starts(with: "--- ".utf8), last[1].starts(with: "+++ ".utf8)
            else { return nil }
        }
        return ScannedFile(header: header, binary: binary, hunks: hunks)
    }

    // The hunk whose @@ line is at `at`, which moves past its last line. A context line takes one
    // line of each side, a removed line one old line and an added line one new line, until both
    // counts are used up. A no-newline marker may follow any of those and counts for neither
    // side. An empty line is a blank context line, as git writes it with diff.suppressBlankEmpty.
    private static func scannedHunk(_ lines: [Line], _ at: inout Int) -> ScannedHunk? {
        guard var hunk = hunkHeader(lines[at]) else { return nil }
        at += 1
        let first = at
        var old = hunk.oldCount
        var new = hunk.newCount
        var afterLine = false
        while old > 0 || new > 0
            || (afterLine && at < lines.count && lines[at].first == Byte.backslash)
        {
            guard at < lines.count else { return nil }
            switch lines[at].first {
            case .some(Byte.space), .none:
                guard old > 0, new > 0 else { return nil }
                old -= 1
                new -= 1
                afterLine = true
            case .some(Byte.minus):
                guard old > 0 else { return nil }
                old -= 1
                afterLine = true
            case .some(Byte.plus):
                guard new > 0 else { return nil }
                new -= 1
                afterLine = true
            case .some(Byte.backslash):
                guard afterLine else { return nil }
                afterLine = false
            default:
                return nil
            }
            at += 1
        }
        hunk.lines = lines[first..<at]
        return hunk
    }

    // "@@ -<start>[,<count>] +<start>[,<count>] @@", then nothing or a space and the heading. A
    // missing count is 1, as git leaves it out for one line, and a hunk covers at least one line.
    // A number has at most 9 digits, so it can't overflow.
    private static func hunkHeader(_ line: Line) -> ScannedHunk? {
        var rest = line
        func take(_ text: String) -> Bool {
            guard rest.starts(with: text.utf8) else { return false }
            rest = rest.dropFirst(text.utf8.count)
            return true
        }
        func number() -> Int? {
            let digits = rest.prefix { Byte.digits.contains($0) }
            guard (1...9).contains(digits.count) else { return nil }
            rest = rest.dropFirst(digits.count)
            return digits.reduce(0) { $0 * 10 + Int($1 - Byte.digits.lowerBound) }
        }
        func count() -> Int? {
            take(",") ? number() : 1
        }
        guard take("@@ -"), let oldStart = number(), let oldCount = count(), take(" +"),
            let newStart = number(), let newCount = count(), take(" @@"),
            oldCount > 0 || newCount > 0,
            rest.isEmpty || (rest.first == Byte.space && rest.count > 1)
        else { return nil }
        return ScannedHunk(
            oldStart: oldStart, oldCount: oldCount, newStart: newStart, newCount: newCount,
            heading: rest.dropFirst(rest.isEmpty ? 0 : 1), lines: [])
    }

    // MARK: - Bytes

    // The header lines that have to match: all of a binary file's, and a text file's without its
    // index line.
    private static func compared(_ file: ScannedFile) -> [Line] {
        file.binary ? Array(file.header) : file.header.filter { !$0.starts(with: "index ".utf8) }
    }

    private static func bytesEqual(_ one: some Collection<Line>, _ other: some Collection<Line>)
        -> Bool
    {
        one.elementsEqual(other) { $0.elementsEqual($1) }
    }

    // True when the text holds U+FFFD, which is what the runner makes of a byte that isn't UTF-8.
    private static func lossy(_ text: String) -> Bool {
        text.unicodeScalars.contains("\u{FFFD}")
    }

    static func text(_ line: Line) -> String {
        String(decoding: line, as: UTF8.self)
    }
}
