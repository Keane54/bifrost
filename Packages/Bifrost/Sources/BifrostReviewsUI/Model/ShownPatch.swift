// The files of a fix as the sheet of Apply all draws them (docs/behaviour/review-window.md, "Apply
// all"). It's made from the patch of the held commit, and an Apply only pushes one that comes out
// the same (HeldPatch.same), so what you see is what goes.
import BifrostReviews
import Foundation

struct ShownPatch: Sendable, Equatable {
    struct Line: Sendable, Equatable {
        var kind: HunkLine.Kind
        // nil on what Git says about the end of the file.
        var number: Int?
        var text: String
        var colours: [CodeColour] = []
    }

    struct File: Sendable, Equatable, Identifiable {
        let id: Int
        let path: String
        // What no line shows, such as where it was moved from.
        let notes: [String]
        let hunks: [[Line]]

        var added: Int { hunks.joined().count { $0.kind == .added } }
        var removed: Int { hunks.joined().count { $0.kind == .removed } }
    }

    let files: [File]

    // nil: it can't be shown, and then it isn't applied either.
    init?(_ patch: String) {
        guard let files = HeldPatch.files(patch) else { return nil }
        self.files = files.enumerated().map { index, file in
            File(
                id: index, path: file.path, notes: Self.notes(file),
                hunks: file.hunks.map { Self.lines($0, path: file.path) })
        }
    }

    // A patch can be megabytes, so it's read off the main actor.
    @concurrent static func read(_ patch: String) async -> ShownPatch? { ShownPatch(patch) }

    private static func lines(_ hunk: PatchHunk, path: String) -> [Line] {
        var (old, new) = (hunk.oldStart, hunk.newStart)
        var lines = hunk.lines.map { line in
            let text = String(line.dropFirst())
            switch line.utf8.first {
            case UInt8(ascii: "+"):
                defer { new += 1 }
                return Line(kind: .added, number: new, text: text)
            case UInt8(ascii: "-"):
                defer { old += 1 }
                return Line(kind: .removed, number: old, text: text)
            case UInt8(ascii: "\\"): return Line(kind: .both, text: line)
            default:
                defer { (old, new) = (old + 1, new + 1) }
                return Line(kind: .both, number: new, text: text)
            }
        }
        // Each side is coloured as the code it is.
        for side in [HunkLine.Kind.removed, .added] {
            let mine = lines.indices.filter {
                lines[$0].number != nil && (lines[$0].kind == side || lines[$0].kind == .both)
            }
            let code = mine.map { lines[$0].text }.joined(separator: "\n")
            let colours = CodeColours(Data(code.utf8), path: path)
            for (number, index) in mine.enumerated() {
                lines[index].colours = colours.line(number + 1)
            }
        }
        return lines
    }

    private static func notes(_ file: PatchFile) -> [String] {
        func rest(_ start: String) -> String? {
            file.header.first { $0.hasPrefix(start) }.map { String($0.dropFirst(start.count)) }
        }
        var notes: [String] = []
        if let from = rest("rename from ") { notes.append("Moved from \(from)") }
        if let from = rest("copy from ") { notes.append("Copied from \(from)") }
        if rest("deleted file mode ") != nil { notes.append("Deleted") }
        if let mode = rest("new file mode ") {
            notes.append("New file")
            let mode = FileMode(rawValue: mode) ?? .file
            if mode != .file { notes.append(FilesText.mode(ModeChange(old: nil, new: mode))) }
        }
        if let old = rest("old mode "), let new = rest("new mode ") {
            notes.append(
                FilesText.mode(
                    ModeChange(
                        old: FileMode(rawValue: old) ?? .file, new: FileMode(rawValue: new) ?? .file
                    )))
        }
        if file.binary { notes.append("Binary file") }
        return notes
    }
}
