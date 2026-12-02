// A held change's diff as the card shows it (docs/behaviour/reviews.md, "The Proposals panel"), and
// what the user turned in it. A patch can be as large as git hands over, so the flow makes the
// diff off the main actor, a large change starts collapsed behind one line, files fold so a shown
// change never opens too much at once, and a very long line shows clipped with the full line kept
// for a click. It's all display: Apply pushes the held commit itself, so nothing here changes what
// goes.
import Foundation

package struct HeldDiff: Sendable, Equatable {
    // A patch over this many UTF-8 bytes starts collapsed, and the files that start open in a
    // shown change come to no more than this as they show. It's the most the card used to lay out
    // at once, so up to it a change shows as before.
    package static let largeOver = 200_000
    // A line longer than this many characters shows clipped until the user shows all of it, and
    // then it shows in pieces of this length.
    package static let lineLimit = 400
    // The most UTF-8 bytes a piece of lineLimit characters may hold, 16 a character, far more than
    // real text needs. A longer piece is one huge character, so it's cut on unicode scalars.
    package static let pieceBytes = 16 * lineLimit

    package let files: [HeldDiffFile]
    // The size of the patch, in UTF-8 bytes.
    package var bytes: Int
    // Whether each file starts folded once the change shows.
    private let folded: [Bool]

    package var startsCollapsed: Bool { bytes > Self.largeOver }

    // The diff of a patch, or nil when HeldPatch.files can't read it.
    package init?(_ patch: String) {
        guard let files = HeldPatch.files(patch) else { return nil }
        self.init(files: files, bytes: patch.utf8.count)
    }

    package init(files: [PatchFile], bytes: Int) {
        let files = files.map(HeldDiffFile.init)
        self.files = files
        self.bytes = bytes
        folded = Self.folded(files)
    }

    package func startsFolded(_ file: Int) -> Bool {
        folded.indices.contains(file) && folded[file]
    }

    // A file starts folded when it would take what the open files before it show past largeOver,
    // so a large file and the files after a lot of medium ones wait for a click. A change's only
    // file never folds, since showing the change is the click that asks for it.
    private static func folded(_ files: [HeldDiffFile]) -> [Bool] {
        guard files.count > 1 else { return files.map { _ in false } }
        var open = 0
        return files.map { file in
            if open + file.shownBytes > largeOver { return true }
            open += file.shownBytes
            return false
        }
    }
}

// One file of the diff: its path and the lines under it, which are git's lines after "diff --git"
// for a binary file, else each hunk's @@ line and its lines.
package struct HeldDiffFile: Sendable, Equatable {
    package var path: String
    package var lines: [HeldDiffLine]
    // The UTF-8 bytes its lines show while they're clipped.
    package var shownBytes: Int

    // A line of a file with CRLF ends keeps its \r, since the patch splits on \n only, so one
    // trailing \r is dropped for display, or it would show as a line break.
    package init(_ file: PatchFile) {
        var lines: [HeldDiffLine] = []
        var bytes = 0
        func add(_ text: String, _ kind: HeldDiffLine.Kind) {
            var shown = text
            if shown.hasSuffix("\r") { shown.removeLast() }
            let line = HeldDiffLine(id: lines.count, text: shown, kind: kind)
            bytes += line.shownBytes
            lines.append(line)
        }
        if file.binary {
            for header in file.header.dropFirst() { add(header, .context) }
        }
        for hunk in file.hunks {
            let heading = hunk.heading.isEmpty ? "" : " " + hunk.heading
            add(
                "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"
                    + heading, .context)
            for line in hunk.lines {
                if line.hasPrefix("+") {
                    add(line, .add)
                } else if line.hasPrefix("-") {
                    add(line, .remove)
                } else {
                    add(line, .context)
                }
            }
        }
        path = file.path
        self.lines = lines
        shownBytes = bytes
    }

    // The rows of the open file: one for each line, and one for each piece of a line the user
    // shows in full, so even a megabyte line lays out a row at a time.
    package func rows(full: Set<Int>) -> [HeldDiffRow] {
        var rows: [HeldDiffRow] = []
        rows.reserveCapacity(lines.count)
        for line in lines {
            let pieces = full.contains(line.id) ? line.pieces : 1
            for piece in 0..<pieces { rows.append(HeldDiffRow(line: line.id, piece: piece)) }
        }
        return rows
    }
}

// A row of an open file: a line, or one piece of a line shown in full.
package struct HeldDiffRow: Hashable, Sendable, Identifiable {
    package var line: Int
    package var piece: Int

    package var id: Self { self }

    package init(line: Int, piece: Int) {
        self.line = line
        self.piece = piece
    }
}

// One line of a file. A line longer than lineLimit characters breaks into pieces: the first one
// shows until the user asks for the full line, and then each piece is a row.
package struct HeldDiffLine: Sendable, Equatable, Identifiable {
    package enum Kind: Sendable {
        case add, remove, context
    }

    // Its place in the file.
    package var id: Int
    package var text: String
    package var kind: Kind
    // Where the text breaks into pieces, from its start to its end, or empty when it fits in one.
    private var breaks: [String.Index]

    package init(id: Int, text: String, kind: Kind) {
        self.id = id
        self.text = text
        self.kind = kind
        breaks = Self.breaks(text)
    }

    package var pieces: Int { breaks.isEmpty ? 1 : breaks.count - 1 }

    // It slices the scalars, since a break inside a huge character isn't a character boundary.
    package func piece(_ index: Int) -> String {
        guard !breaks.isEmpty else { return text }
        return String(text.unicodeScalars[breaks[index]..<breaks[index + 1]])
    }

    // The first piece of a line that doesn't fit, or nil when it does.
    package var clipped: String? { breaks.isEmpty ? nil : piece(0) }

    // The UTF-8 bytes of what shows while it's clipped.
    package var shownBytes: Int {
        breaks.isEmpty ? text.utf8.count : text.utf8.distance(from: breaks[0], to: breaks[1])
    }

    // A piece is lineLimit characters, so it never splits one. A line of no more UTF-8 bytes than
    // that can't have more characters, so most lines skip the count. A piece over pieceBytes is a
    // huge character, such as a letter with thousands of combining marks, so it's cut on unicode
    // scalars instead, and so is the rest of the line, since a cut inside a character leaves no
    // character boundary to count from.
    private static func breaks(_ text: String) -> [String.Index] {
        guard text.utf8.count > HeldDiff.lineLimit else { return [] }
        var breaks = [text.startIndex]
        var start = text.startIndex
        var onScalars = false
        while start < text.endIndex {
            var end = text.endIndex
            if !onScalars {
                end =
                    text.index(start, offsetBy: HeldDiff.lineLimit, limitedBy: text.endIndex)
                    ?? text.endIndex
                onScalars = text.utf8.distance(from: start, to: end) > HeldDiff.pieceBytes
            }
            if onScalars {
                end =
                    text.unicodeScalars.index(
                        start, offsetBy: HeldDiff.lineLimit, limitedBy: text.endIndex)
                    ?? text.endIndex
            }
            breaks.append(end)
            start = end
        }
        return breaks.count > 2 ? breaks : []
    }
}

// What the user turned in the cards' diffs. Each card's held commit has its own, so a rework's new
// commit starts as its own size says, another card with the same commit keeps its own, and a
// card's diff only lays out again for a click in it.
package struct DiffFolds: Sendable, Equatable {
    package struct Place: Hashable, Sendable {
        package var card: CardID
        package var commit: CommitID

        package init(card: CardID, commit: CommitID) {
            self.card = card
            self.commit = commit
        }
    }

    // What the user turned in one card's diff: whether they showed a large change, the files they
    // turned from how they start, and the lines they showed in full, by file.
    package struct Turns: Sendable, Equatable {
        package var shown = false
        package var files: Set<Int> = []
        package var full: [Int: Set<Int>] = [:]

        package init() {}

        // True when the change shows its files: a large one only once the user shows it.
        package func showsFiles(_ diff: HeldDiff) -> Bool {
            !diff.startsCollapsed || shown
        }

        // True when the file shows its lines: as it starts (HeldDiff.startsFolded) until a click
        // turns it.
        package func isOpen(_ file: Int, of diff: HeldDiff) -> Bool {
            guard diff.files.indices.contains(file) else { return false }
            let turned = files.contains(file)
            return diff.startsFolded(file) ? turned : !turned
        }

        package func fullLines(_ file: Int) -> Set<Int> {
            full[file] ?? []
        }
    }

    private var byPlace: [Place: Turns] = [:]

    package init() {}

    package func turns(at place: Place) -> Turns {
        byPlace[place] ?? Turns()
    }

    package func showsFiles(_ diff: HeldDiff, at place: Place) -> Bool {
        turns(at: place).showsFiles(diff)
    }

    package mutating func showFiles(at place: Place) {
        byPlace[place, default: Turns()].shown = true
    }

    package func isOpen(_ file: Int, of diff: HeldDiff, at place: Place) -> Bool {
        turns(at: place).isOpen(file, of: diff)
    }

    package mutating func toggle(_ file: Int, at place: Place) {
        var current = turns(at: place)
        if current.files.remove(file) == nil { current.files.insert(file) }
        byPlace[place] = current
    }

    package func showsFull(_ line: Int, of file: Int, at place: Place) -> Bool {
        turns(at: place).fullLines(file).contains(line)
    }

    package mutating func showFull(_ line: Int, of file: Int, at place: Place) {
        byPlace[place, default: Turns()].full[file, default: []].insert(line)
    }
}
