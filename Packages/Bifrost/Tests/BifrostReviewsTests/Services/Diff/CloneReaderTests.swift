// The diff's facts (docs/behaviour/review-diff.md) against the real git: the files, their lines
// and contents, find, and where a saved line went.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the diff of a pull request", .testTimeLimit)
struct CloneReaderTests {
    private static let one = String(repeating: "1", count: 40)
    private static let two = String(repeating: "2", count: 40)

    private static func pointer(_ digit: String, size: Int) -> String {
        """
        version https://git-lfs.github.com/spec/v1
        oid sha256:\(String(repeating: digit, count: 64))
        size \(size)

        """
    }

    private static func numbered(_ lines: ClosedRange<Int>) -> String {
        lines.map { "line \($0)\n" }.joined()
    }

    // A pull request with one of each kind of file, and a target that moved on by a commit.
    private static func everyKind(in repo: DiffRepo) async throws -> (CommitID, CommitID) {
        let start: [String: String] = [
            "a.txt": numbered(1...60), "crlf.txt": "one\r\ntwo\r\nthree\r\n",
            "old name.txt": numbered(1...40), "gone.txt": "gone\nfile\n", "run.sh": "echo\n",
            "type.txt": "one\ntwo\n", "no newline.txt": "a", "sp ace b/x.txt": "1\n",
            "t\tab.txt": "tab\n", "caf\u{e9}.txt": "caf\u{e9}\n",
            "model.bin": pointer("a", size: 10), "yarn.lock": "x\n", "made.txt": "x\n",
            "by hand/package-lock.json": "x\n",
            ".gitattributes": "made.txt linguist-generated\n"
                + "by[[:space:]]hand/* -linguist-generated\n",
        ]
        for (path, text) in start { try repo.write(path, text) }
        try repo.write("logo.png", Data([1, 0, 2]))
        try repo.write("latin.txt", Data([0x63, 0xE9, 0x0A]))
        _ = try await repo.commit(submodules: ["sub": one])

        try await repo.run(["checkout", "-q", "-b", "pr"])
        let lines = (1...60).filter { $0 != 50 }.map {
            $0 == 10 || $0 == 30 ? "new \($0)\n" : "line \($0)\n"
        }
        let now: [String: String] = [
            "a.txt": lines.joined(), "crlf.txt": "one\ntwo\r\nthree\r\nfour\r\n",
            "new name.txt": numbered(1...41), "no newline.txt": "a\n", "sp ace b/x.txt": "2\n",
            "t\tab.txt": "tub\n", "caf\u{e9}.txt": "caf\u{e9}s\n", "added.txt": "a\nb",
            "added empty.txt": "", "model.bin": pointer("b", size: 2000),
            "pretends.bin": pointer("c", size: 5) + "code()\n", "yarn.lock": "y\n",
            "made.txt": "y\n", "by hand/package-lock.json": "y\n", "mine.txt": "x\n",
            // The author calls their own file generated.
            ".gitattributes": "mine.txt linguist-generated\nmade.txt linguist-generated\n",
        ]
        for path in ["old name.txt", "gone.txt", "type.txt"] { try repo.remove(path) }
        for (path, text) in now { try repo.write(path, text) }
        try repo.write("logo.png", Data([1, 0, 3]))
        try repo.write("latin.txt", Data([0x63, 0xE8, 0x0A]))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: repo.work + "/run.sh")
        try FileManager.default.createSymbolicLink(
            atPath: repo.work + "/type.txt", withDestinationPath: "a.txt")
        let head = try await repo.commit(submodules: ["sub": two])

        try await repo.run(["checkout", "-q", "-f", "main"])
        try repo.write("a.txt", "the target's own\n" + numbered(1...60))
        let tip = try await repo.commit(submodules: ["sub": one])
        try await repo.fetch()
        return (head, tip)
    }

    // Each file once, with its kind, and with the lines and contents of git's own diff. That holds
    // with a git config that would change every diff, too.
    @Test(
        .tags(.realProcess),
        arguments: [
            "",
            """
            [core]
                attributesFile = ~/attributes
                bigFileThreshold = 1
                precomposeunicode = false
            [attr]
                tree = refs/remotes/origin/attributes
            [diff]
                context = 0
                interHunkContext = 40
                noprefix = true
                mnemonicPrefix = true
                algorithm = histogram
                renames = false
                submodule = log
                ignoreSubmodules = all
                suppressBlankEmpty = true
                orderFile = ~/order
            [grep]
                column = true
                patternType = perl
                fullName = false
            [color]
                ui = always
            """,
        ])
    func eachFileHasGitsOwnLines(_ config: String) async throws {
        let repo = try await DiffRepo(config: config)
        defer { repo.folder.remove() }
        for (name, text) in [("attributes", "*.txt binary\n"), ("order", "z*\n")] {
            try text.write(
                toFile: repo.folder.realPath + "/" + name, atomically: false, encoding: .utf8)
        }
        // A commit whose attributes call every file binary, for the user's attr.tree.
        let blob = try await repo.run(
            ["hash-object", "-w", "--stdin"], input: Data("* binary\n".utf8)
        ).trimmed()
        let tree = try await repo.run(
            ["mktree"], input: Data("100644 blob \(blob)\t.gitattributes\n".utf8)
        ).trimmed()
        let attributes = try await repo.run(["commit-tree", tree, "-m", "x"]).trimmed()
        try await repo.run(["update-ref", "refs/heads/attributes", attributes])
        let (head, tip) = try await Self.everyKind(in: repo)
        let comparison = try await repo.all(head, tip)
        expectEqual(comparison.says, .all)
        #expect(comparison.bases.head == head && comparison.bases.tip == tip)

        let files = Dictionary(uniqueKeysWithValues: comparison.files.map { ($0.path, $0) })
        let listed = try await repo.run(
            ["diff", "--name-only", "-z", "--find-renames", "main...pr"])
        expectEqual(comparison.files.map(\.path), listed.nulFields)
        expectEqual(files.count, 22)

        var kinds = files.filter { $0.value.kind != .text }.mapValues(\.kind)
        expectEqual(kinds.removeValue(forKey: "logo.png"), .binary)
        expectEqual(kinds.removeValue(forKey: "model.bin"), .lfs(size: 2000))
        expectEqual(kinds.removeValue(forKey: "sub"), .submodule)
        #expect(kinds.isEmpty)
        #expect(files["sub"]?.old == Self.one && files["sub"]?.new == Self.two)
        expectEqual(files["new name.txt"]?.oldPath, "old name.txt")
        expectEqual(files.values.filter { $0.oldPath != nil }.count, 1)
        expectEqual(files["run.sh"]?.mode, ModeChange(old: .file, new: .executable))
        expectEqual(files["type.txt"]?.mode, ModeChange(old: .file, new: .link))
        expectEqual(files.values.filter { $0.mode != nil }.count, 2)
        #expect(files["run.sh"]?.oldMode == "100644" && files["run.sh"]?.newMode == "100755")
        #expect(files["gone.txt"]?.oldMode == "100644" && files["gone.txt"]?.newMode == nil)
        #expect(files["added.txt"]?.oldMode == nil && files["added.txt"]?.newMode == "100644")
        expectEqual(files["sub"]?.newMode, "160000")
        expectEqual(
            files.compactMapValues(\.generated),
            [
                "yarn.lock": "Lockfile", "made.txt": "Set in .gitattributes",
            ])

        for file in comparison.files {
            let diff = try await repo.reader.diff(file, in: comparison)
            expectEqual(diff.kind, file.kind, "\(file.path)")
            guard file.kind == .text else {
                #expect(diff.rows(.unified) == [.message(file.kind)] && file.hunks.isEmpty)
                continue
            }
            // The patch of a new type has the file twice.
            if file.path == "type.txt" {
                expectEqual(diff.asPatch, "@@\n-one\n-two\n+a.txt\n\\ No newline at end of file\n")
                expectEqual(
                    file.hunks, [Hunk(left: 1...2, right: nil), Hunk(left: nil, right: 1...1)])
                continue
            }
            let plain = try await repo.plainDiff(file.old, file.new)
            expectEqual(diff.asPatch, plain, "\(file.path)")
            expectEqual(file.hunks, (plain.isEmpty ? [] : diff.asHunks), "\(file.path)")
        }
    }

    // Many random edits, with repeated lines, both kinds of ending, emoji and a last line with no
    // newline, so nothing here depends on the cases somebody thought of.
    @Test(.tags(.realProcess)) func randomEditsHaveGitsOwnLines() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        var numbers = SeededNumbers(state: 20_261_222)
        let words = ["}", "", "  return x", "\t// é", "😀 = \u{301}1", "--- a", "@@ -1 +1 @@", "+"]
        func line() -> String {
            let word = words.randomElement(using: &numbers) ?? ""
            let number = Bool.random(using: &numbers) ? Int.random(in: 0...9, using: &numbers) : nil
            return word + (number.map(String.init) ?? "")
                + (Int.random(in: 0...5, using: &numbers) == 0 ? "\r\n" : "\n")
        }
        func save(_ file: Int, _ lines: [String]) throws {
            let text = lines.joined()
            let cut = Int.random(in: 0...3, using: &numbers) == 0 && text.hasSuffix("\n")
            try repo.write("\(file).txt", cut ? String(text.dropLast()) : text)
        }
        var files = (0..<40).map { _ in
            (0..<Int.random(in: 0...120, using: &numbers)).map { _ in line() }
        }
        for (index, lines) in files.enumerated() { try save(index, lines) }
        let start = try await repo.commit()
        for index in files.indices {
            for _ in 0..<Int.random(in: 1...6, using: &numbers) {
                let at = Int.random(in: 0...files[index].count, using: &numbers)
                let end = min(at + Int.random(in: 0...4, using: &numbers), files[index].count)
                let new = (0..<Int.random(in: 0...4, using: &numbers)).map { _ in line() }
                files[index].replaceSubrange(at..<end, with: new)
            }
            try save(index, files[index])
        }
        let head = try await repo.commit()
        try await repo.fetch()
        let comparison = try await repo.all(head, start)
        #expect(comparison.files.count > 30)
        for file in comparison.files {
            let diff = try await repo.reader.diff(file, in: comparison)
            let plain = try await repo.plainDiff(file.old, file.new)
            expectEqual(diff.asPatch, plain, "\(file.path)")
            expectEqual(file.hunks, diff.asHunks, "\(file.path)")
            for side in [DiffSide.left, .right] {
                let shown = diff.rows(.sideBySide, opened: [1..<1000]).compactMap { row -> Int? in
                    guard case .line(let old, let new, _) = row else { return nil }
                    return side == .left ? old : new
                }
                expectEqual(shown, Array(1..<(diff.lineCount(side) + 1)), "\(file.path)")
            }
        }
    }

    // A patch over git's output limit is read some files at a time, with the same answer. Only a
    // file that's over it by itself is too large to show, with its size, and it stops nothing else.
    @Test(.tags(.realProcess)) func aPatchOverTheLimitComesInParts() async throws {
        let repo = try await DiffRepo(runner: ShortOutput(argument: "--patch", limit: 20_000))
        defer { repo.folder.remove() }
        for file in 0..<9 { try repo.write("\(file).txt", Self.numbered(1...900)) }
        for path in ["huge.txt", "z.txt"] { try repo.write(path, Self.numbered(1...3000)) }
        try repo.write("moved.txt", Self.numbered(5000...5200))
        try repo.write("place", "a file\n")
        let start = try await repo.commit()
        for file in 0..<9 { try repo.write("\(file).txt", Self.numbered(100...900)) }
        let huge = Self.numbered(4000...7000)
        for path in ["huge.txt", "z.txt"] { try repo.write(path, huge) }
        try repo.remove("moved.txt")
        try repo.write("now here.txt", Self.numbered(5000...5201))
        // A folder in the place of a file: a path names both.
        try repo.remove("place")
        try repo.write("place/inside.txt", "b\n")
        let head = try await repo.commit()
        try await repo.fetch()

        let inParts = try await repo.all(head, start)
        let whole = RepoGit(
            path: testGit, environment: repo.env, layout: repo.git.layout,
            localRemotesForTestHome: true, runner: ProcessRunner())
        let atOnce = try await CloneReader(git: whole, repo: repo.name).compare(
            try repo.pr(head, start), .all, saved: SavedReview())
        expectEqual(inParts.files.count, 14)
        for (part, one) in zip(inParts.files, atOnce.files) {
            if ["huge.txt", "z.txt"].contains(part.path) {
                #expect(part.kind == .tooLarge(size: huge.utf8.count) && part.hunks.isEmpty)
                try await expectEqual(repo.reader.diff(part, in: inParts).kind, part.kind)
                continue
            }
            expectEqual(part, one)
            expectEqual(inParts.shown[part.path], atOnce.shown[one.path])
        }
    }

    // A file with a small change can still be too large to show.
    @Test(.tags(.realProcess)) func aFileOverTheLimitSaysSo() async throws {
        let repo = try await DiffRepo(runner: ShortOutput(argument: "blob", limit: 5000))
        defer { repo.folder.remove() }
        try repo.write("a.txt", Self.numbered(1...900))
        try repo.write("b.txt", "a\n")
        let start = try await repo.commit()
        try repo.write("a.txt", Self.numbered(1...901))
        try repo.write("b.txt", "b\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let comparison = try await repo.all(head, start)
        let diffs = try await [
            repo.reader.diff(comparison.files[0], in: comparison),
            repo.reader.diff(comparison.files[1], in: comparison),
        ]
        expectEqual(diffs[0].kind, .tooLarge(size: Self.numbered(1...900).utf8.count))
        expectEqual(diffs[1].asPatch, "@@\n-a\n+b\n")
        expectEqual(comparison.files[0].hunks, [Hunk(left: 898...900, right: 898...901)])
    }

    // What the diff starts from: every merge base, the target before the merge for a pull request
    // that's in, and a plain word when there's nothing to compare.
    @Test(.tags(.realProcess)) func theBasesOfADiff() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "a\n")
        let start = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try repo.write("b.txt", "b\n")
        let head = try await repo.commit()
        try await repo.run(["checkout", "-q", "main"])
        try repo.write("c.txt", "c\n")
        let before = try await repo.commit()
        try await repo.run(["merge", "-q", "--no-ff", "-m", "merge", "pr"])
        let merged = try #require(CommitID(try await repo.run(["rev-parse", "HEAD"]).trimmed()))
        // Two branches that merged each other have two merge bases.
        try await repo.run(["checkout", "-q", "-b", "cross", head.hex])
        try await repo.run(["merge", "-q", "--no-ff", "-m", "cross", before.hex])
        let cross = try await repo.commit()
        try await repo.run(["checkout", "-q", "--orphan", "alone"])
        let alone = try await repo.commit()
        try await repo.fetch()

        let into = try await repo.reader.compare(
            try repo.pr(head, merged, merged: .into(before)), .all, saved: SavedReview())
        #expect(into.says == .all && into.files.map(\.path) == ["b.txt"])
        #expect(into.bases.tip == before && into.bases.base.mergeBases == [start])
        expectEqual(into.bases.base.branch, "main")

        let inside = try await repo.all(head, merged)
        #expect(inside.says == .empty && inside.files.isEmpty)
        // It's in, and nobody knows what the target was before that, or git was told wrong. That's
        // an error and never a pull request without files.
        for wrong in [PRNow.Merged.unknown, .into(merged)] {
            let pr = try repo.pr(head, merged, merged: wrong)
            await #expect(throws: RepoError.self) {
                try await repo.reader.compare(pr, .all, saved: SavedReview())
            }
            await #expect(throws: RepoError.self) {
                try await repo.reader.compare(pr, .sinceReview, saved: SavedReview())
            }
        }

        let both = try await repo.reader.fullBases(try repo.pr(cross, merged))
        expectEqual(Set(both.base.mergeBases), [head, before])
        #expect(try await repo.reader.fullBases(try repo.pr(alone, head)).base.mergeBases.isEmpty)
        await #expect(throws: RepoError.self) { try await repo.all(alone, head) }
    }

    // Every match, on the side it's shown on, in UTF-16 and from top to bottom.
    @Test(.tags(.realProcess)) func findGetsEveryMatch() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        let rest = Self.numbered(1...30) + "foo end"
        try repo.write("a.txt", "é😀 foo Foo\nkeep foo\r\nx\ny\n" + rest)
        try repo.write("old.txt", Self.numbered(1...30) + "foo\n")
        try repo.write("untouched.txt", "foo\n")
        try repo.write("b.bin", Data([0]) + Data("foo\n".utf8))
        let start = try await repo.commit()
        try repo.write("a.txt", "é😀 bar\nkeep foo\r\nfoofoo\ny\n" + rest)
        try repo.remove("old.txt")
        try repo.write("new.txt", Self.numbered(1...30) + "ÉTÉ\n")
        try repo.write("b.bin", Data([0]) + Data("foo foo\n".utf8))
        let head = try await repo.commit()
        try await repo.fetch()
        let comparison = try await repo.all(head, start)
        expectEqual(comparison.files.map(\.path), ["a.txt", "b.bin", "new.txt"])

        func found(_ text: String) async throws -> [String] {
            try await repo.reader.find(text, in: comparison).matches.map {
                "\($0.at.path) \($0.at.side == .left ? "-" : "+")\($0.at.line) \($0.columns)"
            }
        }
        try await expectEqual(
            found("fOO"),
            [
                "a.txt -1 4..<7", "a.txt -1 8..<11", "a.txt +2 5..<8", "a.txt +3 0..<3",
                "a.txt +3 3..<6", "a.txt +35 0..<3", "new.txt -31 0..<3",
            ])
        try await expectEqual(found("été"), ["new.txt +31 0..<3"])
        // It's text and never a pattern or an option.
        #expect(try await found(".*").isEmpty)
        #expect(try await found("--help").isEmpty)
        #expect(try await found("").isEmpty)
        #expect(try await found("x\ny").isEmpty)
    }

    // What changed in a file since you viewed it, also when it came or went.
    @Test(.tags(.realProcess)) func changedSinceViewed() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "a\nb\nc\n")
        let start = try await repo.commit()
        try repo.write("a.txt", "a\nB\nc\n")
        try repo.write("new.txt", "x\n")
        let first = try await repo.commit()
        try repo.write("a.txt", "a\nB\nC\n")
        let second = try await repo.commit()
        try repo.remove("a.txt")
        let third = try await repo.commit()
        try await repo.fetch()

        let viewed = try await repo.all(first, start).files[0]
        func diff(_ file: ChangedFile, since mark: ViewedMark) async throws -> String {
            let viewed = try await repo.reader.diff(file, since: mark)
            #expect(viewed.whole == nil)
            return viewed.diff.asPatch
        }
        let changed = try await repo.all(second, start).files[0]
        try await expectEqual(diff(changed, since: viewed.mark), "@@\n a\n B\n-c\n+C\n")
        #expect(try await diff(viewed, since: viewed.mark).isEmpty)
        let gone = try await repo.all(third, start).files[0]
        try await expectEqual(diff(gone, since: viewed.mark), "@@\n-a\n-B\n-c\n")
        try await expectEqual(diff(viewed, since: gone.mark), "@@\n+a\n+B\n+c\n")
    }

    // The contents are the ones you viewed, and the mark is still gone: the script became
    // executable, the file comes from another path, or the target changed it. You then see the
    // whole diff with the reason, and never an empty one.
    @Test(.tags(.realProcess)) func aMarkGoesWithTheSameContents() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        let text = Self.numbered(1...30)
        for path in ["run.sh", "one.txt", "two.txt"] { try repo.write(path, text) }
        try repo.write("both.txt", "a\nb\n")
        let start = try await repo.commit()
        try repo.write("both.txt", "A\nb\n")
        let later = try await repo.commit()

        // From the start: one.txt moves, and then two.txt does in its place.
        func head(from base: CommitID, moved: String, mode: Int) async throws -> CommitID {
            try await repo.run(["checkout", "-q", "-f", "--detach", base.hex])
            try repo.write("run.sh", text + "more\n")
            try repo.write("both.txt", "A\nB\n")
            try repo.remove(moved)
            try repo.write("now.txt", text + "moved\n")
            try FileManager.default.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: repo.work + "/run.sh")
            return try await repo.commit()
        }
        let first = try await head(from: start, moved: "one.txt", mode: 0o644)
        let second = try await head(from: later, moved: "two.txt", mode: 0o755)
        try await repo.run(["branch", "-f", "first", first.hex])
        try await repo.run(["branch", "-f", "second", second.hex])
        try await repo.fetch()

        let then = try await repo.all(first, start).files
        let now = try await repo.all(second, later).files
        let reasons: [String: ViewedDiff.WholeReason] = [
            "run.sh": .modeChanged, "now.txt": .movedFromElsewhere, "both.txt": .targetChanged,
        ]
        for (path, reason) in reasons {
            let was = try #require(then.first { $0.path == path })
            let file = try #require(now.first { $0.path == path })
            #expect(was.new == file.new && was.mark != file.mark, "\(path)")
            let viewed = try await repo.reader.diff(file, since: was.mark)
            expectEqual(viewed.whole, reason, "\(path)")
            #expect(!viewed.diff.changes.isEmpty, "\(path)")
            expectEqual(
                viewed.diff.asPatch, (try await repo.plainDiff(file.old, file.new)), "\(path)")
        }
    }

    // A new executable or link has no line that says so.
    @Test func theModeOfAFile() {
        func mode(_ old: String?, _ new: String?) -> ModeChange? {
            ChangedFile(path: "a", old: nil, new: nil, oldMode: old, newMode: new, kind: .text).mode
        }
        expectEqual(mode(nil, "100755"), ModeChange(old: nil, new: .executable))
        expectEqual(mode(nil, "120000"), ModeChange(old: nil, new: .link))
        expectEqual(mode("100755", "100644"), ModeChange(old: .executable, new: .file))
        let nothing: [(String?, String?)] = [
            (nil, "100644"), (nil, "160000"), ("100755", nil), ("100755", "100755"), (nil, nil),
        ]
        for (old, new) in nothing { #expect(mode(old, new) == nil) }
    }

    // The clone was made again after a force-push, so it hasn't got the commit you wrote your
    // comment on, and GitHub still has.
    @Test(.tags(.realProcess)) func aLineMovesFromACommitTheCloneLacks() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "one\ntwo\n")
        let start = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try repo.write("a.txt", "one\ntwo\nmine\n")
        let written = try await repo.commit()
        try await repo.run(["reset", "-q", "--hard", start.hex])
        try repo.write("a.txt", "zero\none\ntwo\nmine\n")
        let head = try await repo.commit()
        try await repo.fetch()
        #expect(try await !repo.reader.isHere(written))
        let place = FindingPlace(path: "a.txt", line: 3, side: .right)
        let comparison = try await repo.all(head, start)
        let moved = try await repo.reader.move(
            Anchor(commit: written, base: start, place: place, text: "mine"),
            of: repo.key, to: comparison)
        #expect(moved?.place.line == 4 && moved?.commit == head)
    }

    // A comparison that's out of time has all its files, each waiting until you open it.
    @Test(.tags(.realProcess)) func aComparisonOutOfTimeStillHasItsFiles() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        for name in ["a.txt", "b.txt"] { try repo.write(name, "old\n") }
        let start = try await repo.commit()
        for name in ["a.txt", "b.txt"] { try repo.write(name, "new\n") }
        let head = try await repo.commit()
        try await repo.fetch()
        var late = repo.reader
        late.end = .now
        let comparison = try await late.compare(
            try repo.pr(head, start), .all, saved: SavedReview())
        #expect(comparison.files.map(\.path) == ["a.txt", "b.txt"])
        expectEqual(comparison.unread, ["a.txt", "b.txt"])
        try await expectEqual(
            repo.reader.diff(comparison.files[0], in: comparison).asPatch, "@@\n-old\n+new\n")
    }

    // One file that takes too long is listed and says so when you open it. The rest is there.
    @Test(.tags(.realProcess)) func aSlowFileStopsNoOther() async throws {
        let slow = SlowOutput { arguments in
            // The patch of all of them, and each part that has the file.
            arguments.contains("--patch")
                && (arguments.contains("slow.txt") || !arguments.contains { $0.hasSuffix(".txt") })
        }
        let repo = try await DiffRepo(runner: slow)
        defer { repo.folder.remove() }
        let names = ["a.txt", "b.txt", "slow.txt", "z.txt"]
        for name in names { try repo.write(name, "old\n") }
        let start = try await repo.commit()
        for name in names { try repo.write(name, "new\n") }
        let head = try await repo.commit()
        try await repo.fetch()
        let comparison = try await repo.all(head, start)
        #expect(comparison.says == .all && comparison.files.map(\.path) == names)
        expectEqual(comparison.unread, ["slow.txt"])
        for file in comparison.files where file.path != "slow.txt" {
            expectEqual(file.hunks, [Hunk(left: 1...1, right: 1...1)], "\(file.path)")
            try await expectEqual(
                repo.reader.diff(file, in: comparison).asPatch, "@@\n-old\n+new\n")
        }
        let file = comparison.files[2]
        #expect(file.kind == .text && file.hunks.isEmpty)
        // Its new lines are found, and that its old ones weren't looked at is said.
        let found = try await repo.reader.find("e", in: comparison)
        #expect(found.matches.count == 4 && found.notSearched == ["slow.txt"])
        await #expect(throws: RepoError.self) {
            try await repo.reader.diff(file, in: comparison)
        }
    }

    // Two files whose names only differ in how an accent is stored. Bifrost would take one for the
    // other, so it says that it can't. One by itself shows, also in parts, and only find can't ask
    // for the one with its accent apart.
    @Test(.tags(.realProcess)) func namesThatDifferInTheirAccents() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        // Made without a disk or an argument, as a Mac would change the names in both.
        func commit(_ files: [(String, String)], on parent: CommitID?) async throws -> CommitID {
            var list = ""
            for (path, text) in files {
                let blob = try await repo.run(
                    ["hash-object", "-w", "--stdin"], input: Data(text.utf8)
                ).trimmed()
                list += "100644 blob \(blob)\t\(path)\0"
            }
            let tree = try await repo.run(["mktree", "-z"], input: Data(list.utf8)).trimmed()
            let above = parent.map { ["-p", $0.hex] } ?? []
            let made = try await repo.run(["commit-tree", tree, "-m", "x"] + above).trimmed()
            return try #require(CommitID(made))
        }
        let (short, long) = ("caf\u{e9}.txt", "cafe\u{301}.txt")
        let start = try await commit([(long, "a\n"), ("x.txt", "a\n")], on: nil)
        let apart = try await commit([(long, "b\n"), ("x.txt", "b\n")], on: start)
        let together = try await commit([(short, "b\n"), ("x.txt", "b\n")], on: nil)
        let next = try await commit([(short, "c\n"), ("x.txt", "c\n")], on: together)
        let both = try await commit([(long, "b\n"), (short, "c\n")], on: start)
        let many = Self.numbered(1...20)
        let before = try await commit([(long, "gone\n" + many)], on: nil)
        let moved = try await commit([("y.txt", many)], on: before)
        let heads = [start, apart, together, next, both, before, moved]
        for (index, commit) in heads.enumerated() {
            try await repo.run(["update-ref", "refs/heads/\(index)", commit.hex])
        }
        try await repo.fetch()

        // The whole patch, and the same in parts.
        let parts = RepoGit(
            path: testGit, environment: repo.env, layout: repo.git.layout,
            localRemotesForTestHome: true,
            runner: SlowOutput { $0.contains("--patch") && $0.contains("--find-renames") })
        for reader in [repo.reader, CloneReader(git: parts, repo: repo.name)] {
            let comparison = try await reader.compare(
                try repo.pr(apart, start), .all, saved: SavedReview())
            expectEqual(comparison.files.count, 2)
            let file = try #require(comparison.files.first)
            expectEqual(Array(file.path.utf8), Array(long.utf8))
            try await expectEqual(reader.diff(file, in: comparison).asPatch, "@@\n-a\n+b\n")
            // The other file is still searched, and this one is named.
            let found = try await reader.find("b", in: comparison)
            #expect(found.matches.map(\.at.path) == ["x.txt"] && found.notSearched == [long])
        }
        let comparison = try await repo.all(next, together)
        try await expectEqual(repo.reader.find("c", in: comparison).matches.count, 2)
        // Only the old name has its accent apart, and only the deleted lines are left out.
        let from = try await repo.all(moved, before)
        #expect(from.files.count == 1 && from.files[0].oldPath == long)
        let gone = try await repo.reader.find("gone", in: from)
        expectEqual(gone, FindAnswer(notSearched: ["y.txt"]))
        await #expect(throws: RepoError.self) { try await repo.all(both, start) }
    }

    // Fifty comments over a push, with the same line all over the file. Each is on its own line
    // afterwards or says that it changed, and none is on another one.
    @Test(.tags(.realProcess)) func aSavedLineMovesOrSaysItChanged() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        // Which line is which, beside the text, as every other line reads "}".
        var lines = (1...50).map { (id: $0, text: $0.isMultiple(of: 2) ? "}" : "call \($0)") }
        func save() throws {
            try repo.write("a.txt", lines.map { $0.text + "\r\n" }.joined())
        }
        try repo.write("target.txt", Self.numbered(1...20))
        let start = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try save()
        try repo.write("target.txt", Self.numbered(1...9) + Self.numbered(12...20))
        let reviewed = try await repo.commit()
        // Before the push takes the commit away, as Bifrost had it when you reviewed it.
        try await repo.fetch()
        let before = lines

        // The push: lines in front, one inside, one changed, three gone. The target moved as well.
        lines.insert(contentsOf: [(id: 0, text: "first"), (id: 0, text: "}")], at: 0)
        lines.removeAll { (20...22).contains($0.id) }
        lines[lines.firstIndex { $0.id == 31 } ?? 0].text = "call other"
        lines.insert((id: 0, text: "inside"), at: lines.firstIndex { $0.id == 41 } ?? 0)
        try await repo.run(["checkout", "-q", "main"])
        try repo.write("target.txt", "in front\n" + Self.numbered(1...20))
        let tip = try await repo.commit()
        try await repo.run(["checkout", "-q", "-B", "pr", "main"])
        try save()
        try repo.write("target.txt", "in front\n" + Self.numbered(1...9) + Self.numbered(12...20))
        let head = try await repo.commit()
        try await repo.fetch()
        let comparison = try await repo.all(head, tip)
        #expect(comparison.bases.base.mergeBases != [start])

        let base = try #require(comparison.bases.base.mergeBases.first)
        func anchor(_ place: FindingPlace, _ text: String) -> Anchor {
            Anchor(commit: reviewed, base: start, place: place, text: text)
        }
        // All of them at once, in their order, as the window asks after a push.
        let asked = before.map {
            anchor(FindingPlace(path: "a.txt", line: $0.id, side: .right), $0.text)
        }
        let answers = try await repo.reader.move(asked, of: repo.key, to: comparison)
        expectEqual(answers.count, before.count)
        for (line, moved) in zip(before, answers) {
            let now = lines.firstIndex { $0.id == line.id }.map { $0 + 1 }
            if [20, 21, 22, 31].contains(line.id) {
                #expect(moved == nil, "\(line)")
            } else {
                expectEqual(moved?.place.line, now, "\(line)")
                #expect(moved?.commit == head && moved?.base == base)
                expectEqual(moved?.text, line.text)
            }
        }
        // Several lines stay together, and not with something new between them.
        let range = FindingPlace(path: "a.txt", line: 12, side: .right, startLine: 11)
        let moved = try await repo.reader.move(
            anchor(range, "call 11\n}"), of: repo.key, to: comparison)
        expectEqual(
            moved?.place, FindingPlace(path: "a.txt", line: 14, side: .right, startLine: 13))
        let split = FindingPlace(path: "a.txt", line: 41, side: .right, startLine: 40)
        let apart = anchor(split, "}\ncall 41")
        #expect(try await repo.reader.move(apart, of: repo.key, to: comparison) == nil)
        // An old line is one of the merge base it was written against, which isn't today's.
        let old = FindingPlace(path: "target.txt", line: 10, side: .left)
        let oldNow = try await repo.reader.move(
            anchor(old, "line 10"), of: repo.key, to: comparison)
        expectEqual(oldNow?.place, FindingPlace(path: "target.txt", line: 11, side: .left))
        // The text never matched, or the file has left the pull request.
        let other = anchor(old, "line 11")
        #expect(try await repo.reader.move(other, of: repo.key, to: comparison) == nil)
        let away = FindingPlace(path: "b.txt", line: 1, side: .right)
        #expect(try await repo.reader.move(anchor(away, "x"), of: repo.key, to: comparison) == nil)
        // A commit the clone hasn't got, on either side.
        let gone = try #require(CommitID(Self.one))
        var lost = anchor(old, "line 10")
        lost.base = gone
        #expect(try await repo.reader.move(lost, of: repo.key, to: comparison) == nil)
        lost = anchor(range, "call 11\n}")
        lost.commit = gone
        #expect(try await repo.reader.move(lost, of: repo.key, to: comparison) == nil)
    }

    // The same block three times, with nothing in its text to tell the copies apart. A comment goes
    // to its own copy or nowhere, and never to another one.
    @Test(.tags(.realProcess)) func aCopyOfTheLinesIsNeverTheLines() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        let block = ["if x {", "  stop()", "}"]
        func file(_ parts: [[String]]) throws {
            try repo.write("a.txt", parts.joined().map { $0 + "\n" }.joined())
        }
        try repo.write("b.txt", "b\n")
        let base = try await repo.commit()
        // Where each copy is after the push, by its first line, or nil when it's gone or can't be
        // told. apart: with a line of its own between them.
        let (apart, beside) = ([block, ["one"], block, ["two"], block], [block, block, block])
        let pushes: [(name: String, before: [[String]], after: [[String]], now: [Int?])] = [
            // The new one touches the first, and either can be the new one.
            ("a copy is added above", apart, [["zero"], block] + apart, [nil, 9, 13]),
            ("the first goes", apart, Array(apart.dropFirst()), [nil, 2, 6]),
            ("the second goes", apart, [block, ["one", "two"], block], [1, nil, 6]),
            ("the last goes", apart, Array(apart.dropLast()), [1, 5, nil]),
            // Either of two copies can be the one that went with the line between them.
            ("the first or the second goes", apart, [block, ["two"], block], [nil, nil, 5]),
            ("one goes of three side by side", beside, [block, block], [nil, nil, nil]),
            ("one is added to three side by side", beside, beside + [block], [nil, nil, nil]),
            ("the first changes", beside, [["if y {", "  stop()", "}"], block, block], [nil, 4, 7]),
        ]
        for push in pushes {
            try file(push.before)
            let head = try await repo.commit()
            try file(push.after)
            let next = try await repo.commit()
            try await repo.fetch()
            let comparison = try await repo.all(next, base)
            let starts = push.before.indices.filter { push.before[$0] == block }.map { index in
                push.before[..<index].joined().count + 1
            }
            for (start, now) in zip(starts, push.now) {
                let place = FindingPlace(
                    path: "a.txt", line: start + 2, side: .right, startLine: start)
                let whole = Anchor(
                    commit: head, base: base, place: place, text: block.joined(separator: "\n"))
                let moved = try await repo.reader.move(whole, of: repo.key, to: comparison)
                expectEqual(moved?.place.startLine, now, "\(push.name), \(start)")
                let last = Anchor(
                    commit: head, base: base,
                    place: FindingPlace(path: "a.txt", line: start + 2, side: .right), text: "}")
                let end = try await repo.reader.move(last, of: repo.key, to: comparison)
                let line = end?.place.line
                // A copy whose first line changed still has its own last line.
                let own = now ?? (push.name == "the first changes" ? start : nil)
                #expect(line == nil || line == own.map { $0 + 2 }, "\(push.name), \(start)")
            }
        }
    }

    // The author pushed nothing and the target moved, so the old lines are other ones by number.
    // An old "}" is found from the merge base it was written against.
    @Test(.tags(.realProcess)) func anOldLineAfterTheTargetMoved() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        let old = ["a {", "}", "b {", "}", "c {", "}"]
        func text(_ lines: [String]) -> String { lines.map { $0 + "\n" }.joined() }
        try repo.write("a.txt", text(old))
        let first = try await repo.commit()
        try repo.write("a.txt", text(["zero {", "}"] + old))
        let second = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try repo.write("a.txt", text(["zero {", "}", "a {", "}", "c {", "}"]))
        let head = try await repo.commit()
        try await repo.fetch()
        // The same head against the target of then and of now.
        let comparison = try await repo.all(head, second)
        try await expectEqual(repo.all(head, first).bases.base.mergeBases, [first])
        for (line, now) in [(2, 4), (4, 6), (6, 8)] {
            let place = FindingPlace(path: "a.txt", line: line, side: .left)
            let anchor = Anchor(commit: head, base: first, place: place, text: "}")
            let moved = try await repo.reader.move(anchor, of: repo.key, to: comparison)
            // Only the "}" of b is still a deleted line. The others are there on both sides, so
            // nothing's shown at their old number.
            let isDeleted = now == 6
            expectEqual(
                moved?.place,
                (isDeleted ? FindingPlace(path: "a.txt", line: now, side: .left) : nil))
            expectEqual(moved?.base, (isDeleted ? second : nil))
        }
        // Written against the target of now, it stays where it is.
        let place = FindingPlace(path: "a.txt", line: 6, side: .left)
        let stays = Anchor(commit: head, base: second, place: place, text: "}")
        try await expectEqual(repo.reader.move(stays, of: repo.key, to: comparison), stays)
    }

    // Lines out of five texts, so nearly each has copies, and some of them go. What's left is a
    // best match of the two by the way it's made, so a line may never end up on a copy.
    @Test(.tags(.realProcess)) func linesWithManyCopies() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        var numbers = SeededNumbers(state: 7)
        try repo.write("b.txt", "b\n")
        let base = try await repo.commit()
        let files = (0..<60).map { _ in
            (0..<Int.random(in: 4...24, using: &numbers)).map { _ in
                ["}", "", "x", "y", "z"].randomElement(using: &numbers) ?? ""
            }
        }
        for (file, lines) in files.enumerated() {
            try repo.write("\(file).txt", lines.map { $0 + "\n" }.joined())
        }
        let head = try await repo.commit()
        let kept = files.map { lines in
            lines.indices.filter { _ in Int.random(in: 0..<4, using: &numbers) > 0 }
        }
        for (file, lines) in files.enumerated() {
            try repo.write("\(file).txt", kept[file].map { lines[$0] + "\n" }.joined())
        }
        let next = try await repo.commit()
        try await repo.fetch()
        let before = try await repo.all(head, base).files
        var placed = 0
        for (file, now) in zip(before, try await repo.all(next, base).files) {
            let diff = try await repo.reader.diff(now, since: file.mark).diff
            let number = try #require(Int(file.path.dropLast(4)))
            let lines = files[number].indices.map { ($0 + 1)...($0 + 1) }
            for (index, moved) in zip(files[number].indices, diff.moved(lines)) {
                // Asked by itself it's the same answer.
                expectEqual(diff.moved([lines[index]]), [moved])
                guard let moved else { continue }
                placed += 1
                let own = kept[number].firstIndex(of: index).map { $0 + 1 }
                expectEqual(moved.lowerBound, own, "\(file.path), line \(index + 1)")
            }
        }
        #expect(placed > 200)
    }

    // An answer nobody waits for any more is an error and never an empty pull request.
    @Test(.tags(.realProcess)) func aStoppedReadThrows() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "a\n")
        let start = try await repo.commit()
        try await repo.fetch()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await repo.all(start, start)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
