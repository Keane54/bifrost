// Git's own list of what differs between two trees, joined with Git's own patch of it. The two are
// matched by their order and their blob IDs and never by the paths in the patch, which can be
// quoted, or read two ways when a folder's name ends in " b".
import Foundation

// One entry of git diff --raw -z.
struct RawEntry: Equatable {
    var path: String
    var oldPath: String?
    var old: String?
    var new: String?
    var oldMode: FileMode?
    var newMode: FileMode?
    // A file that became a link or a submodule. The patch has it twice: gone, then new.
    var changedType: Bool

    var isSubmodule: Bool { oldMode == .submodule || newMode == .submodule }

    // The entries in their order, or nil for a text that isn't such a list.
    static func parse(_ output: String) -> [RawEntry]? {
        var fields = output.nulFields[...]
        var entries: [RawEntry] = []
        while let head = fields.popFirst() {
            let parts = head.split(separator: " ")
            guard parts.count == 5, parts[0].first == ":", let status = parts[4].first,
                let first = fields.popFirst()
            else { return nil }
            var entry = RawEntry(
                path: first, old: blob(parts[2]), new: blob(parts[3]),
                oldMode: FileMode(git: parts[0].dropFirst()), newMode: FileMode(git: parts[1]),
                changedType: status == "T")
            if status == "R" || status == "C" {
                guard let second = fields.popFirst() else { return nil }
                (entry.oldPath, entry.path) = (first, second)
            }
            entries.append(entry)
        }
        return entries
    }

    // True when a part of the patch can be this file's. One that changed its type has a blob on one
    // side in each of its two parts.
    func has(_ part: PatchSection) -> Bool {
        !part.hasIDs
            || (part.old == old || changedType && part.old == nil)
                && (part.new == new || changedType && part.new == nil)
    }

    private static func blob(_ id: Substring) -> String? {
        id.allSatisfy { $0 == "0" } ? nil : String(id)
    }
}

// A stretch of lines that differs, in line numbers of each side. An empty range says where the
// lines of the other side go: before that line.
package struct LineChange: Sendable, Equatable {
    package var old: Range<Int>
    package var new: Range<Int>
    // What Git writes behind the second @@ of a hunk, such as the function the lines are in. The
    // first change of the hunk has it.
    package var heading: String?

    package init(old: Range<Int>, new: Range<Int>, heading: String? = nil) {
        self.old = old
        self.new = new
        self.heading = heading
    }
}

// What Git's patch says about one file.
struct PatchSection: Equatable {
    var old: String?
    var new: String?
    // False for a rename or a new mode by itself, which has no index line.
    var hasIDs = false
    var binary = false
    var hunks: [Hunk] = []
    var changes: [LineChange] = []
    // The size in the Git LFS pointer on each side, or nil when it isn't one.
    var oldPointer: Int?
    var newPointer: Int?
}

// One file of a diff, whatever the two sides are.
struct ComparedFile: Sendable, Equatable {
    var path: String
    var oldPath: String?
    var old: String?
    var new: String?
    var oldMode: FileMode?
    var newMode: FileMode?
    var kind: FileKind
    var hunks: [Hunk]
    var changes: [LineChange]
    // False when git took too long. The file is then read once somebody opens it.
    var isRead: Bool

    // tooLarge: the size of a file whose patch is over Git's limit by itself.
    init(
        _ entry: RawEntry, _ sections: ArraySlice<PatchSection>, tooLarge: Int? = nil,
        isRead: Bool = true
    ) {
        self.isRead = isRead
        path = entry.path
        oldPath = entry.oldPath
        (old, new) = (entry.old, entry.new)
        (oldMode, newMode) = (entry.oldMode, entry.newMode)
        kind = tooLarge.map { .tooLarge(size: $0) } ?? Self.kind(entry, sections)
        // Nothing but text has lines to show or to comment on.
        hunks = kind == .text ? sections.flatMap(\.hunks) : []
        changes = kind == .text ? sections.flatMap(\.changes) : []
        // Each part of a file that changed its type counts from line 1, and together they replace
        // all of it.
        if entry.changedType, !changes.isEmpty {
            changes = [
                LineChange(
                    old: 1..<(changes.map(\.old.upperBound).max() ?? 1),
                    new: 1..<(changes.map(\.new.upperBound).max() ?? 1))
            ]
        }
    }

    private static func kind(_ entry: RawEntry, _ sections: ArraySlice<PatchSection>) -> FileKind {
        if entry.isSubmodule { return .submodule }
        if sections.contains(where: \.binary) { return .binary }
        let old = sections.lazy.compactMap(\.oldPointer).first
        let new = sections.lazy.compactMap(\.newPointer).first
        // A pointer only stands for the file when there's no text beside it that it would hide.
        if let new, entry.old == nil || old != nil { return .lfs(size: new) }
        if entry.new == nil, let old { return .lfs(size: old) }
        return .text
    }

    // Each entry with its part of the patch, or nil when the two don't belong together. A patch of
    // some paths can have more than they ask for, as a path also names what's in the folder that
    // took its place. skipsOthers passes over those.
    static func join(
        _ entries: some Sequence<RawEntry>, _ patch: String, skipsOthers: Bool = false
    ) -> [ComparedFile]? {
        guard var rest = HeldPatch.sections(patch)?[...] else { return nil }
        var files: [ComparedFile] = []
        for entry in entries {
            if skipsOthers { rest = rest.drop { !entry.has($0) } }
            let own = rest.prefix(entry.changedType ? 2 : 1)
            guard own.count == (entry.changedType ? 2 : 1), own.allSatisfy(entry.has) else {
                return nil
            }
            files.append(ComparedFile(entry, own))
            rest = rest.dropFirst(own.count)
        }
        return rest.isEmpty || skipsOthers ? files : nil
    }
}

extension HeldPatch {
    // The files of a patch in its order, or nil when it isn't one. An empty text has none.
    static func sections(_ patch: String) -> [PatchSection]? {
        if patch.isEmpty { return [] }
        return scan(patch)?.map { file in
            var section = PatchSection(binary: file.binary)
            if let ids = file.header.lazy.compactMap(blobIDs).first {
                (section.old, section.new, section.hasIDs) = (ids.old, ids.new, true)
            }
            for hunk in file.hunks {
                // With no lines on a side, Git gives the line before.
                var old = hunk.oldStart + (hunk.oldCount == 0 ? 1 : 0)
                var new = hunk.newStart + (hunk.newCount == 0 ? 1 : 0)
                section.hunks.append(
                    Hunk(left: closed(old, hunk.oldCount), right: closed(new, hunk.newCount)))
                var change: LineChange?
                let first = section.changes.count
                for line in hunk.lines {
                    switch line.first {
                    case .some(Byte.backslash): continue
                    case .some(Byte.minus), .some(Byte.plus):
                        var open = change ?? LineChange(old: old..<old, new: new..<new)
                        if line.first == Byte.minus { old += 1 } else { new += 1 }
                        open.old = open.old.lowerBound..<old
                        open.new = open.new.lowerBound..<new
                        change = open
                    default:
                        if let done = change { section.changes.append(done) }
                        change = nil
                        old += 1
                        new += 1
                    }
                }
                if let done = change { section.changes.append(done) }
                if first < section.changes.count {
                    section.changes[first].heading = heading(hunk.heading)
                }
            }
            if file.hunks.count == 1, let hunk = file.hunks.first {
                func side(_ other: UInt8) -> [Substring.UTF8View] {
                    hunk.lines.filter { $0.first != other && $0.first != Byte.backslash }
                        .map { $0.dropFirst() }
                }
                if hunk.oldStart == 1 { section.oldPointer = LFSPointer.size(side(Byte.plus)) }
                if hunk.newStart == 1 { section.newPointer = LFSPointer.size(side(Byte.minus)) }
            }
            return section
        }
    }

    // Git cuts it after 80 bytes, which can be in the middle of a character.
    private static func heading(_ line: Line) -> String? {
        let text = text(line).trimmingCharacters(
            in: .whitespaces.union(CharacterSet(charactersIn: "\u{FFFD}")))
        return text.isEmpty ? nil : text
    }

    // The blobs of an "index <old>..<new>[ <mode>]" line.
    private static func blobIDs(_ line: Line) -> (old: String?, new: String?)? {
        guard line.starts(with: "index ".utf8) else { return nil }
        let parts = text(line).split(separator: " ")[1].split(separator: ".")
        guard parts.count == 2 else { return nil }
        let blobs = parts.map { id in id.allSatisfy { $0 == "0" } ? nil : String(id) }
        return (blobs[0], blobs[1])
    }

    private static func closed(_ start: Int, _ count: Int) -> ClosedRange<Int>? {
        count > 0 ? start...(start + count - 1) : nil
    }
}

// The few lines Git has in the place of a file that's stored with Git LFS.
enum LFSPointer {
    // The size of the file the pointer stands for, or nil when there's anything else in the lines,
    // so code under a pretended pointer still shows.
    static func size(_ lines: [Substring.UTF8View]) -> Int? {
        let lines = lines.map { String(decoding: $0, as: UTF8.self) }
        guard (3...20).contains(lines.count),
            lines[0] == "version https://git-lfs.github.com/spec/v1",
            let size = lines[lines.count - 1].wholeMatch(of: /size (\d{1,15})/),
            lines[lines.count - 2].wholeMatch(of: /oid sha256:[0-9a-f]{64}/) != nil,
            lines[1..<(lines.count - 2)].allSatisfy({
                $0.wholeMatch(of: /ext-\d-\S+ sha256:[0-9a-f]{64}/) != nil
            })
        else { return nil }
        return Int(size.output.1)
    }
}

extension String {
    // The parts of an output of git with -z. It splits on bytes, as a Character can hold a NUL and
    // the accent at the start of the next path.
    var nulFields: [String] {
        utf8.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }
}
