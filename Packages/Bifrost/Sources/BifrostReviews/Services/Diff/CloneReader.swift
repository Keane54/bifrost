// Reads a pull request out of Bifrost's clone for the review window (docs/behaviour/
// review-diff.md): what it changes, the text of each file, find, and where a saved line is now.
// It only reads. Everything comes from Git and never from GitHub's list of files, so the numbers
// on the screen are the ones a comment is sent with. Each call runs off the main thread, and one
// that's cancelled throws.
import BifrostFoundation
import Foundation

package struct CloneReader: Sendable {
    let git: RepoGit
    let repo: RepoName
    // When the time for the comparison this reads is up. nil: git's own limit counts.
    var end: ContinuousClock.Instant?

    package init(git: RepoGit, repo: RepoName) {
        self.git = git
        self.repo = repo
    }

    // MARK: - The comparison

    @concurrent package func fullBases(_ pr: PRNow) async throws -> FullBases {
        // Once it's merged, the head is in the target itself, and the diff with that is empty.
        let tip = if case .into(let parent) = pr.merged { parent } else { pr.tip }
        return FullBases(
            head: pr.head, tip: tip,
            base: ReviewedBase(branch: pr.target, mergeBases: try await mergeBases(pr.head, tip)))
    }

    @concurrent package func compare(
        _ pr: PRNow, _ scope: ReviewScope, saved: SavedReview
    ) async throws -> Comparison {
        // One limit for all of it, as since your review reads the changes twice.
        guard end != nil else { return try await limited.compare(pr, scope, saved: saved) }
        let bases = try await fullBases(pr)
        guard let start = bases.base.mergeBases.first else {
            throw RepoError.git(Self.failed + "it has no commit in common with \(pr.target).")
        }
        // The head is in what it was merged into, and the empty list would look like an answer.
        if start == pr.head, pr.merged != .no {
            throw RepoError.git(
                Self.failed + "it's merged, and git can't tell any more what was in it.")
        }
        let compared = try await compared(from: start.hex, to: pr.head.hex)
        // From before the pull request, so its author can't call their own work generated.
        let marks = try await generatedMarks(compared.map(\.path), in: start)
        let files = Self.files(compared, marks: marks)
        let says: ComparisonSays =
            switch pr.merged {
            case .unknown: .couldntCompare
            case .no where bases.base.mergeBases == [pr.head]: .empty
            default: .all
            }
        let all = Comparison(
            scope: .all, bases: bases, files: files, says: says, target: .unknown,
            from: start.hex,
            shown: Dictionary(compared.map { ($0.path, $0) }) { first, _ in first },
            unread: Set(compared.filter { !$0.isRead }.map(\.path)))
        if scope == .all { return all }
        switch saved.reviewed {
        case .none: return all
        case .known(let seen): return try await since(seen, pr, all)
        case .unknown:
            return Comparison(
                scope: .all, bases: bases, files: files,
                says: says == .all ? .couldntCompare : says, target: .unknown,
                from: all.from, shown: all.shown, unread: all.unread)
        }
    }

    // Since a version that's given, which can be one that only Huginn has read.
    @concurrent func compare(_ pr: PRNow, since seen: ReviewedVersion) async throws -> Comparison {
        guard end != nil else { return try await limited.compare(pr, since: seen) }
        return try await since(seen, pr, compare(pr, .all, saved: SavedReview()))
    }

    // What a push of Bifrost's own changes: its one commit or its merge against the head it goes
    // on.
    @concurrent package func compare(from: CommitID, to: CommitID) async throws -> Comparison {
        let compared = try await limited.compared(from: from.hex, to: to.hex)
        return Comparison(
            scope: .all,
            bases: FullBases(
                head: to, tip: from,
                base: ReviewedBase(branch: "", mergeBases: [from])),
            files: Self.files(compared), says: .all, target: .same, from: from.hex,
            shown: Dictionary(compared.map { ($0.path, $0) }) { first, _ in first },
            unread: Set(compared.filter { !$0.isRead }.map(\.path)))
    }

    // Each half of a part that took too long can take as long again. After this, what's left waits
    // until somebody opens it (Comparison.unread).
    private static let patience = Duration.seconds(180)

    private var limited: CloneReader {
        var reader = self
        reader.end = .now + Self.patience
        return reader
    }

    private var isLate: Bool { end.map { ContinuousClock.now >= $0 } ?? false }
    private var left: Duration? { end.map { max($0 - .now, .zero) } }

    private static func files(
        _ compared: [ComparedFile], marks: [String: Bool] = [:]
    ) -> [ChangedFile] {
        compared.map { file in
            ChangedFile(
                path: file.path, oldPath: file.oldPath, old: file.old, new: file.new,
                oldMode: file.oldMode?.rawValue, newMode: file.newMode?.rawValue,
                kind: file.kind, hunks: file.hunks,
                generated: GeneratedFile.reason(file.path, marked: marks[file.path]))
        }
    }

    // Every file that differs between two commits or trees, with its lines.
    func compared(from: String, to: String) async throws -> [ComparedFile] {
        let listed = try await mustRun(.fileList(from: from, to: to, renames: true))
        let entries = try Self.entries(listed)
        if entries.isEmpty { return [] }
        let patch =
            isLate
            ? ExecResult(.timedOut)
            : await git.run(.patch(from: from, to: to, []), in: .clone(repo), within: left)
        if patch.end == .overflow || patch.end == .timedOut {
            return try await inParts(entries, from: from, to: to)
        }
        guard let files = ComparedFile.join(entries, try Self.checked(patch).stdout) else {
            throw Self.unreadable
        }
        return files
    }

    // Swift takes two spellings of an accent for the same name, while git can have a file of each.
    // One of the two would be left out or shown as the other, so the comparison says it can't.
    static func entries(_ listed: ExecResult) throws -> [RawEntry] {
        guard let entries = RawEntry.parse(listed.stdout) else { throw unreadable }
        var paths: Set<String> = []
        for entry in entries where !paths.insert(entry.path).inserted {
            throw RepoError.git(
                failed + "the name “\(entry.path)” is there twice, with its accents stored in two "
                    + "ways. Review it on GitHub.")
        }
        return entries
    }

    // The same for a patch that's over the output limit of git, or that takes too long: some files
    // at a time, so one of them can't stop the rest. A file that moved goes by its two blobs, as
    // git can only tell a move with both paths in view.
    private func inParts(_ entries: [RawEntry], from: String, to: String) async throws
        -> [ComparedFile]
    {
        let asked = entries.filter { $0.oldPath == nil && Self.canAsk(for: $0.path) }
        var files: [String: ComparedFile] = [:]
        for part in Self.parts(asked, path: \.path) {
            for file in try await compared(part, from: from, to: to) {
                files[file.path] = file
            }
        }
        for entry in entries where entry.oldPath != nil {
            files[entry.path] =
                isLate
                ? ComparedFile(entry, [], isRead: false) : try await compared(entry)
        }
        // Git can't be asked for these by name, and opening one goes by its blobs.
        for entry in entries where entry.oldPath == nil && !Self.canAsk(for: entry.path) {
            files[entry.path] = ComparedFile(entry, [], isRead: false)
        }
        return entries.compactMap { files[$0.path] }
    }

    // False for a path whose accents are stored apart from their letters. In a command they always
    // reach git together (GitCommand), so it'd miss this file or find its twin.
    private static func canAsk(for path: String) -> Bool {
        path.utf8.elementsEqual(path.precomposedStringWithCanonicalMapping.utf8)
    }

    func compared(
        _ entries: ArraySlice<RawEntry>, from: String, to: String
    ) async throws -> [ComparedFile] {
        if isLate { return entries.map { ComparedFile($0, [], isRead: false) } }
        let command = GitCommand.patch(from: from, to: to, entries.map(\.path))
        let patch = await git.run(command, in: .clone(repo), within: left)
        if patch.end == .timedOut, entries.count == 1, let entry = entries.first {
            return [ComparedFile(entry, [], isRead: false)]
        }
        guard patch.end == .overflow || patch.end == .timedOut else {
            let text = try Self.checked(patch).stdout
            guard let files = ComparedFile.join(entries, text, skipsOthers: true) else {
                throw Self.unreadable
            }
            return files
        }
        if entries.count == 1, let entry = entries.first { return [try await tooLarge(entry)] }
        let middle = entries.startIndex + entries.count / 2
        return try await compared(entries[..<middle], from: from, to: to)
            + compared(entries[middle...], from: from, to: to)
    }

    // A file by its two blobs, when it's there on both sides. waits: a file that takes too long is
    // an error and not one for later.
    private func compared(_ entry: RawEntry, waits: Bool = false) async throws -> ComparedFile {
        guard let old = entry.old, let new = entry.new, old != new else {
            return ComparedFile(entry, [])
        }
        let patch = await git.run(.blobPatch(old, new), in: .clone(repo), within: left)
        if patch.end == .overflow { return try await tooLarge(entry) }
        if patch.end == .timedOut, !waits { return ComparedFile(entry, [], isRead: false) }
        guard let files = ComparedFile.join([entry], try Self.checked(patch).stdout) else {
            throw Self.unreadable
        }
        return files[0]
    }

    private func tooLarge(_ entry: RawEntry) async throws -> ComparedFile {
        ComparedFile(entry, [], tooLarge: try await size(entry.new ?? entry.old ?? ""))
    }

    func mergeBases(_ first: CommitID, _ second: CommitID) async throws -> [CommitID] {
        let found = await git.run(.mergeBase(first, second), in: .clone(repo))
        // Two histories with nothing in common, which isn't a failure.
        if found.end == .exited(1), found.stderr.isEmpty { return [] }
        return try Self.checked(found).stdout.split(separator: "\n").compactMap {
            CommitID(String($0))
        }
    }

    // What .gitattributes in the commit says about each file. A git too old to read it from a
    // commit says nothing, and the names still tell most of them.
    private func generatedMarks(_ paths: [String], in commit: CommitID) async throws
        -> [String: Bool]
    {
        var marks: [String: Bool] = [:]
        for part in Self.parts(paths, path: \.self) {
            let command = GitCommand.generatedMarks(in: commit.hex, Array(part))
            let result = await git.run(command, in: .clone(repo))
            if result.end == .cancelled { throw CancellationError() }
            guard result.succeeded else { return [:] }
            for (path, value) in GitCommand.attributes(result.stdout) {
                switch value {
                case "set", "true": marks[path] = true
                case "unset", "false": marks[path] = false
                default: break
                }
            }
        }
        return marks
    }

    // MARK: - The text of a file

    @concurrent package func diff(_ file: ChangedFile, in comparison: Comparison) async throws
        -> FileDiff
    {
        // A file that's the same in this scope still opens, as one long gap.
        guard let shown = comparison.shown[file.path] else {
            guard file.state == .unchanged || file.state == .noLongerChanged else {
                throw Self.unreadable
            }
            guard file.kind == .text else { return FileDiff(file.kind) }
            return try await diff(file.new, file.new, [])
        }
        if !shown.isRead { return try await diff(from: shown.old, to: shown.new) }
        guard shown.kind == .text else { return FileDiff(shown.kind) }
        return try await diff(shown.old, shown.new, shown.changes)
    }

    // The file as you viewed it against the file of now. When its contents are the same, something
    // else took your mark away. That comparison would be empty, so it's the whole diff of the file
    // and the reason.
    @concurrent package func diff(_ file: ChangedFile, since mark: ViewedMark) async throws
        -> ViewedDiff
    {
        var (from, whole): (String?, ViewedDiff.WholeReason?) = (mark.new, nil)
        if mark.new == file.new, mark != file.mark {
            from = file.old
            whole =
                if mark.old != file.old {
                    .targetChanged
                } else if mark.oldPath != file.oldPath {
                    .movedFromElsewhere
                } else {
                    .modeChanged
                }
        }
        let diff =
            file.kind == .text ? try await diff(from: from, to: file.new) : FileDiff(file.kind)
        return ViewedDiff(diff: diff, whole: whole)
    }

    // Two blobs with git's own changes between them. nil: the file isn't there.
    private func diff(from old: String?, to new: String?) async throws -> FileDiff {
        guard old != nil, new != nil else {
            // One side is all there is.
            guard case .text(let text) = try await contents(old ?? new) else {
                return FileDiff(.tooLarge(size: try await size(old ?? new ?? "")))
            }
            let (all, none) = (1..<(text.count + 1), 1..<1)
            let gone = new == nil
            guard
                let diff = FileDiff(
                    old: gone ? text : FileText(), new: gone ? FileText() : text,
                    changes: all.isEmpty
                        ? [] : [LineChange(old: gone ? all : none, new: gone ? none : all)])
            else { throw Self.unreadable }
            return diff
        }
        let compared = try await compared(
            RawEntry(
                path: "", old: old, new: new, oldMode: .file, newMode: .file, changedType: false),
            waits: true)
        guard compared.kind == .text else { return FileDiff(compared.kind) }
        return try await diff(old, new, compared.changes)
    }

    private func diff(_ old: String?, _ new: String?, _ changes: [LineChange]) async throws
        -> FileDiff
    {
        async let before = contents(old)
        let after = try await contents(new)
        switch (try await before, after) {
        case (.tooLarge, _): return FileDiff(.tooLarge(size: try await size(old ?? "")))
        case (_, .tooLarge): return FileDiff(.tooLarge(size: try await size(new ?? "")))
        case (.text(let before), .text(let after)):
            guard let diff = FileDiff(old: before, new: after, changes: changes) else {
                throw Self.unreadable
            }
            return diff
        }
    }

    private enum Contents: Sendable {
        case text(FileText), tooLarge
    }

    private func contents(_ blob: String?) async throws -> Contents {
        guard let blob else { return .text(FileText()) }
        let read = await git.run(.blob(blob), in: .clone(repo))
        if read.end == .overflow { return .tooLarge }
        guard let bytes = try Self.checked(read).stdoutBytes else { throw Self.unreadable }
        return .text(FileText(bytes))
    }

    private func size(_ blob: String) async throws -> Int {
        guard let size = Int(try await mustRun(.blobSize(blob)).stdout.trimmed()) else {
            throw Self.unreadable
        }
        return size
    }

    // MARK: - Find

    // Every match in the files of the comparison, whatever the case, from top to bottom. On the old
    // side only the deleted lines count, as the others are on the new side already. A file that git
    // can't be asked for, or that nobody could read, is named in the answer.
    @concurrent package func find(_ text: String, in comparison: Comparison) async throws
        -> FindAnswer
    {
        guard !text.isEmpty, !text.utf8.contains(where: { $0 == 0 || $0 == 10 }) else {
            return FindAnswer()
        }
        var texts = [text]
        // Without a UTF-8 locale, which an app from the Finder may not have, git only knows the
        // case of ASCII letters.
        if !text.utf8.allSatisfy({ $0 < 0x80 }) { texts += [text.lowercased(), text.uppercased()] }
        var new: [String: Int] = [:]
        // The old lines are in the tree each file is compared with: for one that's shown whole
        // that's the merge base, whatever the rest is compared with.
        var old: [String: [String: Int]] = [:]
        let base = comparison.bases.base.mergeBases.first?.hex ?? comparison.from
        // The deletions of each file, in order.
        var deletions: [Int: [LineChange]] = [:]
        var notSearched: [String] = []
        for (index, file) in comparison.files.enumerated() {
            guard let shown = comparison.shown[file.path] else { continue }
            let oldPath = shown.oldPath ?? shown.path
            let gone = shown.changes.filter { !$0.old.isEmpty }
            let isTooLarge = if case .tooLarge = shown.kind { true } else { false }
            if isTooLarge || !shown.isRead || shown.new != nil && !Self.canAsk(for: shown.path)
                || !gone.isEmpty && !Self.canAsk(for: oldPath)
            {
                notSearched.append(file.path)
            }
            guard shown.kind == .text else { continue }
            if shown.new != nil, Self.canAsk(for: shown.path) { new[shown.path] = index }
            if gone.isEmpty || !Self.canAsk(for: oldPath) { continue }
            deletions[index] = gone
            let isWhole = if case .fullDiff = file.state { true } else { false }
            old[isWhole ? base : comparison.from, default: [:]][oldPath] = index
        }
        // Each match with its place from the top: the file, the new line it's at or above, and the
        // old lines before the new ones.
        var found: [(place: [Int], match: LineMatch)] = []
        func add(_ line: FoundLine, _ index: Int, _ side: DiffSide, at row: Int) {
            let at = LinePlace(path: comparison.files[index].path, side: side, line: line.number)
            for columns in Self.columns(of: text, in: line.text) {
                let place = [
                    index, row, side == .left ? 0 : 1, line.number, columns.lowerBound,
                ]
                found.append((place, LineMatch(at: at, columns: columns)))
            }
        }
        for line in try await lines(texts, in: comparison.bases.head.hex, new.keys.sorted()) {
            if let index = new[line.path] { add(line, index, .right, at: line.number) }
        }
        for (tree, old) in old {
            for line in try await lines(texts, in: tree, old.keys.sorted()) {
                guard let index = old[line.path],
                    let deletion = Self.deletion(of: line.number, deletions[index] ?? [])
                else { continue }
                add(line, index, .left, at: deletion.new.lowerBound)
            }
        }
        let matches = found.sorted { $0.place.lexicographicallyPrecedes($1.place) }.map(\.match)
        return FindAnswer(matches: matches, notSearched: notSearched)
    }

    // The deletion the old line is in, found by halving, as a generated file can have thousands.
    private static func deletion(of line: Int, _ all: [LineChange]) -> LineChange? {
        var (low, high) = (0, all.count)
        while low < high {
            let middle = (low + high) / 2
            if all[middle].old.contains(line) { return all[middle] }
            if all[middle].old.lowerBound > line { high = middle } else { low = middle + 1 }
        }
        return nil
    }

    private struct FoundLine {
        var path: String
        var number: Int
        var text: String
    }

    private func lines(_ texts: [String], in tree: String, _ paths: [String]) async throws
        -> [FoundLine]
    {
        var found: [FoundLine] = []
        for part in Self.parts(paths, path: \.self) {
            found += try await lines(texts, in: tree, part: part)
        }
        return found
    }

    private func lines(_ texts: [String], in tree: String, part: ArraySlice<String>) async throws
        -> [FoundLine]
    {
        let result = await git.run(.find(texts, in: tree, Array(part)), in: .clone(repo))
        if result.end == .exited(1), result.stderr.isEmpty { return [] }
        if result.end == .overflow {
            guard part.count > 1 else {
                throw RepoError.git("Too many lines match. Try a longer text.")
            }
            let middle = part.startIndex + part.count / 2
            return try await lines(texts, in: tree, part: part[..<middle])
                + lines(texts, in: tree, part: part[middle...])
        }
        guard let bytes = try Self.checked(result).stdoutBytes else { throw Self.unreadable }
        // <tree>:<path> NUL <number> NUL <line>
        return try bytes.split(separator: UInt8(ascii: "\n")).map { line in
            let fields = line.split(separator: 0, maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, let number = Int(String(decoding: fields[1], as: UTF8.self))
            else { throw Self.unreadable }
            let path = fields[0].dropFirst(tree.utf8.count + 1)
            let ending = fields[2].last == UInt8(ascii: "\r") ? 1 : 0
            return FoundLine(
                path: String(decoding: path, as: UTF8.self), number: number,
                text: String(decoding: fields[2].dropLast(ending), as: UTF8.self))
        }
    }

    // git gives a column for the first match of a line only, and in bytes, so they're looked for
    // here, in UTF-16.
    private static func columns(of text: String, in line: String) -> [Range<Int>] {
        let line = line as NSString
        var found: [Range<Int>] = []
        var from = 0
        while from < line.length {
            let match = line.range(
                of: text, options: [.caseInsensitive, .literal],
                range: NSRange(location: from, length: line.length - from))
            guard match.location != NSNotFound, match.length > 0 else { break }
            from = match.location + match.length
            found.append(match.location..<from)
        }
        return found
    }

    // MARK: - A saved line

    // Where the lines of a saved comment are now, or nil when they changed or nobody can tell.
    // They have to read the same before and after, so a comment never lands on another line.
    @concurrent package func move(
        _ anchor: Anchor, of pr: PRKey, to comparison: Comparison
    ) async throws -> Anchor? {
        try await move([anchor], of: pr, to: comparison)[0]
    }

    // The same for all of them at once, in their order. The comments on one file share the work.
    @concurrent package func move(
        _ anchors: [Anchor], of pr: PRKey, to comparison: Comparison
    ) async throws -> [Anchor?] {
        struct Text: Hashable { var commit: CommitID, path: String, side: DiffSide }
        let texts = Dictionary(grouping: anchors.indices) { at in
            let (anchor, place) = (anchors[at], anchors[at].place)
            return Text(
                commit: place.side == .left ? anchor.base : anchor.commit, path: place.path,
                side: place.side)
        }
        var moved = [Anchor?](repeating: nil, count: anchors.count)
        for (text, group) in texts {
            // A clone that was made again hasn't got a commit from before a force-push.
            guard try await has(text.commit, pr) else { continue }
            let now = try await move(
                group.map { anchors[$0] }, of: text.path, text.side, in: text.commit,
                to: comparison)
            for (at, anchor) in zip(group, now) { moved[at] = anchor }
        }
        return moved
    }

    // Comments on one side of one file, all written on the same commit, which the clone has.
    private func move(
        _ anchors: [Anchor], of saved: String, _ side: DiffSide, in commit: CommitID,
        to comparison: Comparison
    ) async throws -> [Anchor?] {
        let none = [Anchor?](repeating: nil, count: anchors.count)
        let files = comparison.files.filter { $0.state != .noLongerChanged && $0.kind == .text }
        guard
            let file = files.first(where: { $0.path == saved })
                ?? files.first(where: { $0.oldPath == saved }),
            let now = side == .left ? file.old : file.new,
            let base = comparison.bases.base.mergeBases.first,
            let before = try await blob(side == .left ? file.oldPath ?? saved : saved, in: commit)
        else { return none }
        let diff = try await diff(from: before, to: now)
        guard diff.kind == .text else { return none }
        // An old line that isn't deleted any more goes by its new side, so nothing's at its place.
        let deleted = side == .left ? try await self.diff(from: file.old, to: file.new).changes : []
        let lines = anchors.map { anchor in
            let place = anchor.place
            return min(place.startLine ?? place.line, place.line)...place.line
        }
        return zip(anchors, zip(lines, diff.moved(lines))).map { anchor, lines in
            let (was, now) = lines
            guard let now, was.lowerBound == anchor.place.startLine ?? anchor.place.line,
                Self.reads(anchor.text, diff, was, .left),
                Self.reads(anchor.text, diff, now, .right),
                side == .right || now.allSatisfy({ n in deleted.contains { $0.old.contains(n) } })
            else { return nil }
            return Anchor(
                commit: comparison.bases.head, base: base,
                place: FindingPlace(
                    path: file.path, line: now.upperBound, side: side,
                    startLine: anchor.place.startLine.map { _ in now.lowerBound }),
                text: anchor.text)
        }
    }

    // True when the clone has the commit. It doesn't ask GitHub for one that's missing.
    func isHere(_ commit: CommitID) async throws -> Bool {
        let found = await git.run(.isHere(commit), in: .clone(repo))
        if found.end == .cancelled { throw CancellationError() }
        return found.succeeded && found.stdout.trimmed() == commit.hex
    }

    // By bytes, as Swift takes two spellings of an accent for the same text.
    private static func reads(
        _ text: String, _ diff: FileDiff, _ lines: ClosedRange<Int>, _ side: DiffSide
    ) -> Bool {
        text.utf8.elementsEqual(lines.map { diff.line($0, side) }.joined(separator: "\n").utf8)
    }

    // The blob of the file in the commit, or nil when it has none there.
    private func blob(_ path: String, in commit: CommitID) async throws -> String? {
        let version = try await versions([path], in: commit)[path]
        return version?.mode == .submodule ? nil : version?.id
    }

    // What each path is in the commit: a blob, or the commit of a submodule. A path that isn't
    // there, or that's a folder, has none.
    func versions(_ paths: [String], in commit: CommitID) async throws
        -> [String: (id: String, mode: FileMode)]
    {
        let asked = Set(paths)
        var versions: [String: (id: String, mode: FileMode)] = [:]
        for part in Self.parts(paths.filter(Self.canAsk), path: \.self) {
            // <mode> <type> <id>, a tab and the path
            let listed = try await mustRun(.treeEntries(commit, Array(part)))
            for entry in listed.stdout.nulFields {
                let sides = entry.split(separator: "\t", maxSplits: 1)
                let fields = sides[0].split(separator: " ")
                guard sides.count == 2, fields.count == 3, asked.contains(String(sides[1])),
                    let mode = FileMode(git: fields[0])
                else { continue }
                versions[String(sides[1])] = (String(fields[2]), mode)
            }
        }
        return versions
    }

    // MARK: - Running git

    private static let failed = "Bifrost couldn't read the changes: "
    static let unreadable = RepoError.git(failed + "git's answer didn't make sense.")

    func mustRun(_ command: GitCommand) async throws -> ExecResult {
        try Self.checked(await git.run(command, in: .clone(repo)))
    }

    static func checked(_ result: ExecResult) throws -> ExecResult {
        if result.end == .cancelled { throw CancellationError() }
        guard result.succeeded else { throw RepoError.git(failed + result.gitReason) }
        return result
    }

    // The items in parts whose paths fit on one command line, which macOS limits to 1 MiB with the
    // environment.
    static func parts<Item>(_ items: [Item], path: (Item) -> String) -> [ArraySlice<Item>] {
        var parts: [ArraySlice<Item>] = []
        var (start, bytes) = (0, 0)
        for (index, item) in items.enumerated() {
            let size = path(item).utf8.count + 9
            if bytes + size > 262_144, index > start {
                parts.append(items[start..<index])
                (start, bytes) = (index, 0)
            }
            bytes += size
        }
        if start < items.count { parts.append(items[start...]) }
        return parts
    }
}
