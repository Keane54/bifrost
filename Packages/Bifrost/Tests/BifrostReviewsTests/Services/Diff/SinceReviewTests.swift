// "Since your review" against the histories of the trial that settled its rule (docs/behaviour/
// review-diff.md), and the cases the trial hadn't got. Each history is a text file that plain git
// builds, with the answer beside it.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("what changed since your last review", .testTimeLimit)
struct SinceReviewTests {
    // A history of the trial, as its file has it. A name stands for a commit, and for itself when
    // no commit has it.
    struct History: Decodable, CustomTestStringConvertible {
        struct Seen: Decodable {
            var commit, base: String
            var mergeBases: [String]
        }
        struct Now: Decodable {
            var head, base, tip: String
            var merged: String?
        }
        struct Target: Decodable {
            var name: Bool
            var diff: String
            var files: [String]
        }

        var name: String
        var seen: Seen
        var now: Now
        // The answer of the trial's rule. A new random history only has who changed what: the files
        // the author changed, and those with somebody else's work that's new in the diff.
        var step: Int?
        var shown, couldNotSeparate: [String]?
        var authorChanged, othersNew: [String]?
        var target: Target?
        var noLongerChanged, viewedMarksKept, allChanges: [String]?
        var words: String?
        var commits: [String: String]

        var testDescription: String { name }

        func commit(_ name: String) throws -> CommitID {
            try #require(CommitID(commits[name] ?? name))
        }

        var note: TargetNote? {
            let diffs: [String: TargetNote.Diff] = [
                "same": .same, "changed": .changed, "not compared": .notCompared,
                "unknown": .unknown,
            ]
            return target.map {
                TargetNote(
                    renamed: $0.name, diff: diffs[$0.diff] ?? .unknown, files: Set($0.files))
            }
        }

        var pr: PRNow {
            get throws {
                let merged: PRNow.Merged =
                    switch now.merged {
                    case nil: .no
                    case "unknown": .unknown
                    case .some(let parent): .into(try commit(parent))
                    }
                return PRNow(
                    key: try #require(PRKey(text: "owner-a/repo-a#7")), head: try commit(now.head),
                    target: now.base, tip: try commit(now.tip), merged: merged)
            }
        }

        var reviewed: ReviewedVersion {
            get throws {
                ReviewedVersion(
                    commit: try commit(seen.commit),
                    base: ReviewedBase(
                        branch: seen.base, mergeBases: try seen.mergeBases.map(commit)),
                    at: .distantPast)
            }
        }
    }

    // The folder of the trial's histories, or of random ones that somebody made
    // (scripts/since-review).
    private static let random = ProcessInfo.processInfo.environment["BIFROST_SINCE_HISTORIES"]
    private static let folder =
        random.map { URL(filePath: $0) }
        ?? Bundle.module.url(forResource: "Fixtures", withExtension: nil)?.appending(path: "Since")

    private static let histories: [History] = {
        let files = folder.flatMap {
            try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        }
        return (files ?? []).filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(History.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name < $1.name }
    }()

    // A git config that would change every answer, and run a program of the user's for each merge.
    private static let config = """
        [core]
            attributesFile = ~/attributes
        [diff]
            renames = copies
            noprefix = true
            algorithm = patience
            ignoreSubmodules = all
        [merge]
            default = mine
            renames = false
            directoryRenames = true
            renormalize = true
            conflictStyle = zdiff3
        [merge "mine"]
            driver = touch ~/ran && false
        """

    private static func build(_ history: History) async throws -> DiffRepo {
        let repo = try await DiffRepo(config: config)
        try "* merge=mine\n".write(
            toFile: repo.folder.realPath + "/attributes", atomically: false, encoding: .utf8)
        let text = try #require(folder?.appending(path: history.name + ".fi"))
        try await repo.run(["fast-import", "--quiet", "--done"], input: Data(contentsOf: text))
        try await repo.fetch("+refs/fixture/*:refs/fixture/*")
        return repo
    }

    @Test func everyHistoryOfTheTrialIsHere() {
        #expect(Self.random != nil || Self.histories.count == 46)
        #expect(!Self.histories.isEmpty)
    }

    // The same step, files and target as the rule of the trial, and then each file in one state.
    @Test(.tags(.realProcess), arguments: histories)
    func theTrialsAnswer(_ history: History) async throws {
        let repo = try await Self.build(history)
        defer { repo.folder.remove() }
        let (pr, seen, reader) = (try history.pr, try history.reviewed, repo.reader)
        let bases = try await reader.fullBases(pr)
        let answer = try await reader.sinceAnswer(seen, pr, bases)
        if let step = history.step {
            expectEqual(answer.step, step)
            expectEqual(answer.files, Set(history.shown ?? []))
            expectEqual(answer.notSeparated, Set(history.couldNotSeparate ?? []))
            expectEqual(answer.target, history.note)
        }
        #expect(!FileManager.default.fileExists(atPath: repo.folder.realPath + "/ran"))

        if pr.merged != .no, bases.base.mergeBases == [pr.head] {
            // It's in, and what it was can't be told, so there's no list to show.
            await #expect(throws: RepoError.self) {
                try await reader.compare(pr, .all, saved: SavedReview())
            }
            return
        }
        let all = try await reader.compare(pr, .all, saved: SavedReview())
        let since = try await reader.since(seen, pr, all)
        if let words = history.words { try Self.check(since, words, history) }
        guard let from = answer.from else {
            // It couldn't be compared, so what's there is the whole pull request.
            #expect(since.scope == .all && since.files == all.files && since.shown == all.shown)
            if let paths = history.allChanges { expectEqual(since.files.map(\.path), paths) }
            return
        }
        expectEqual(since.scope, .sinceReview)
        let states = Dictionary(grouping: since.files, by: \.path)
        #expect(states.values.allSatisfy { $0.count == 1 })
        func paths(_ isIn: (FileState) -> Bool) -> Set<String> {
            Set(since.files.filter { isIn($0.state) }.map(\.path))
        }
        // None is missing: each file of the pull request, now and at the review.
        let listed = Set(states.keys).union(since.shown.values.compactMap(\.oldPath))
            .union(all.files.compactMap(\.oldPath))
        #expect(listed.isSuperset(of: all.files.map(\.path)))
        if pr.merged != .unknown, let was = seen.base?.mergeBases.first {
            let then = try await repo.run(
                ["diff", "--no-renames", "--name-only", was.hex, seen.commit.hex])
            #expect(listed.isSuperset(of: then.split(separator: "\n").map(String.init)))
        }
        // Nothing of the author's is missing, and nothing new in the diff goes without a word.
        // Steps 3 and 5 show everything, or have nothing left to show.
        let authors = answer.files.union(answer.notSeparated)
        let others = Set(history.othersNew ?? [])
        let byTarget = answer.target?.files ?? []
        if answer.step != 3, answer.step != 5 {
            #expect(authors.isSuperset(of: history.authorChanged ?? []))
            #expect(authors.union(byTarget).isSuperset(of: others))
        }
        #expect(others.isEmpty || answer.target?.diff != .same)
        let quiet = paths { $0 == .unchanged }
        #expect(quiet.isDisjoint(with: authors))
        #expect(quiet.isDisjoint(with: byTarget))
        #expect(quiet.isDisjoint(with: others.union(history.authorChanged ?? [])))
        if let kept = history.viewedMarksKept { #expect(quiet.isSuperset(of: kept)) }
        if let left = history.noLongerChanged {
            #expect(paths { $0 == .noLongerChanged }.isSuperset(of: left))
        }
        for file in since.files {
            let shown = since.shown[file.path]
            switch file.state {
            case .unchanged:
                #expect(shown == nil)
                // The author did nothing to it. Only the clone has the tree git made.
                let command = GitCommand.patch(from: from, to: pr.head.hex, [file.path])
                let differs = await repo.git.run(command, in: .clone(repo.name))
                #expect(differs.succeeded && differs.stdout.isEmpty, "\(file.path)")
            case .fullDiff: expectEqual(shown, all.shown[file.path], "\(file.path)")
            case .changed: #expect(shown != nil, "\(file.path)")
            case .noLongerChanged:
                #expect(file.hunks.isEmpty && file.old == file.new, "\(file.path)")
            }
            _ = try await reader.diff(file, in: since)
        }
    }

    // The sentence the trial has for it, against what the window can say.
    private static func check(_ since: Comparison, _ words: String, _ history: History) throws {
        let starts: [(String, ComparisonSays)] = [
            ("Since last review, without changes from", .sinceWithoutTarget),
            ("Since last review", .since), ("No changes since your review", .noChanges),
            ("No new commits", .noNewCommits), ("Couldn't compare", .couldntCompare),
            ("The version you reviewed isn't available", .versionGone),
            ("This pull request has no changes now", .empty),
        ]
        // The window says that nothing's left before it says that nothing was pushed.
        let isEmpty = history.name == "head-already-in-the-target-nothing-pushed"
        expectEqual(since.says, (isEmpty ? .empty : starts.first { words.hasPrefix($0.0) }?.1))
        if words.contains("Target changed from") {
            let same = history.target?.diff == "same"
            expectEqual(since.target, .renamed(from: history.seen.base, sameDiff: same))
        } else if words.contains("was rewritten") {
            expectEqual(since.target, .rewritten)
        } else {
            #expect(since.target == .same || since.target == .unknown)
        }
    }

    // Why the clone is always whole: a --depth fetch into one cuts the history off for every
    // branch, and git then names an older merge base with no error.
    @Test(.tags(.realProcess)) func aShallowFetchBreaksAWholeClone() async throws {
        let folder = try #require(Self.folder)
        let text = folder.appending(path: "depth-in-a-whole-clone.fi")
        guard FileManager.default.fileExists(atPath: text.plainPath) else { return }
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try await repo.run(["fast-import", "--quiet", "--done"], input: Data(contentsOf: text))
        let copy = ["-C", repo.folder.realPath + "/copy", "-c", "protocol.file.allow=always"]
        try await repo.run(["init", "-q", "--bare", repo.folder.realPath + "/copy"])
        let source = "file://" + repo.work
        try await repo.run(copy + ["fetch", "-q", source, "+refs/fixture/*:refs/fixture/*"])
        func base() async throws -> String {
            try await repo.run(
                copy + ["merge-base", "--all", "refs/fixture/head", "refs/fixture/main"])
        }
        func commit(_ name: String) async throws -> String {
            try await repo.run(["rev-parse", "refs/fixture/" + name])
        }
        try await expectEqual(base(), commit("main-2"))
        try await repo.run(copy + ["fetch", "-q", "--depth=1", source, "refs/fixture/work"])
        try await expectEqual(base(), commit("start"))
    }

    // MARK: - What the trial hadn't got

    private static func numbered(_ lines: ClosedRange<Int>) -> String {
        lines.map { "line \($0)\n" }.joined()
    }

    private static func review(_ commit: CommitID, _ bases: [CommitID]) -> ReviewedVersion {
        ReviewedVersion(
            commit: commit, base: ReviewedBase(branch: "main", mergeBases: bases),
            at: .distantPast)
    }

    private static func since(_ seen: ReviewedVersion, _ pr: PRNow, in repo: DiffRepo)
        async throws -> (Comparison, [String: FileState])
    {
        let all = try await repo.reader.compare(pr, .all, saved: SavedReview())
        let since = try await repo.reader.since(seen, pr, all)
        return (since, Dictionary(uniqueKeysWithValues: since.files.map { ($0.path, $0.state) }))
    }

    // One more commit and then the merge, in each of the three ways GitHub has. The target from
    // just before is all it takes, as the head is never the same after a squash or a rebase.
    @Test(.tags(.realProcess), arguments: ["merge", "squash", "rebase"])
    func afterTheMerge(_ how: String) async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", Self.numbered(1...20))
        let start = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try repo.write("a.txt", "one\n" + Self.numbered(2...20))
        let seen = try await repo.commit()
        try repo.write("b.txt", "b\n")
        let head = try await repo.commit()
        try await repo.run(["checkout", "-q", "main"])
        try repo.write("c.txt", "c\n")
        let before = try await repo.commit()
        switch how {
        case "merge": try await repo.run(["merge", "-q", "--no-ff", "-m", "merge", "pr"])
        case "squash":
            try await repo.run(["merge", "-q", "--squash", "pr"])
            try await repo.run(["commit", "-q", "-m", "squash"])
        default: try await repo.run(["cherry-pick", "main..pr"])
        }
        try repo.write("later.txt", "later\n")
        let tip = try await repo.commit()
        try await repo.fetch()
        let (since, states) = try await Self.since(
            Self.review(seen, [start]), try repo.pr(head, tip, merged: .into(before)), in: repo)
        #expect(since.says == .since && since.target == .same)
        expectEqual(states, ["a.txt": .unchanged, "b.txt": .changed])
        // After a merge commit the head is in the target itself, and nothing's left to compare.
        let pr = try repo.pr(head, tip, merged: .unknown)
        if how == "merge" {
            await #expect(throws: RepoError.self) {
                try await Self.since(Self.review(seen, [start]), pr, in: repo)
            }
        } else {
            let unknown = try await Self.since(Self.review(seen, [start]), pr, in: repo).0
            #expect(unknown.says == .couldntCompare && unknown.scope == .all)
            #expect(!unknown.files.isEmpty)
        }
    }

    // An agent gets the author's change without the target's, and the full diff of a file where the
    // two can't be told apart.
    @Test(.tags(.realProcess)) func theTextForAnAgent() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        for name in ["own.txt", "both.txt"] { try repo.write(name, Self.numbered(1...30)) }
        let start = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try repo.write("both.txt", "seen\n" + Self.numbered(2...30))
        try repo.write("own.txt", Self.numbered(1...29) + "seen\n")
        let seen = try await repo.commit()
        try await repo.run(["checkout", "-q", "main"])
        try repo.write("both.txt", "target\n" + Self.numbered(2...30))
        try repo.write("own.txt", "target\n" + Self.numbered(2...30))
        let tip = try await repo.commit()
        try await repo.run(["checkout", "-q", "-B", "pr", "main"])
        try repo.write("both.txt", "seen and target\n" + Self.numbered(2...30))
        try repo.write("own.txt", "target\n" + Self.numbered(2...28) + "new\nseen\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let (since, states) = try await Self.since(
            Self.review(seen, [start]), try repo.pr(head, tip), in: repo)
        expectEqual(states, ["both.txt": .fullDiff(.notSeparated), "own.txt": .changed])
        let text = try #require(try await repo.reader.text(of: since))
        let parts = text.components(separatedBy: "diff --git ")
        let own = parts.filter { $0.hasPrefix("a/own.txt") }
        #expect(own.count == 1 && own[0].contains("\n-line 29\n+new\n"))
        #expect(!own[0].contains("+target") && !own[0].contains("+seen"))
        // The whole of it, against the merge base of now.
        #expect(parts.contains { $0.contains("\n-target\n+seen and target\n") })
    }

    // The author takes a mode back and renames a file that's new in the pull request. Against the
    // target there's nothing to say about either, but since the review it's all that happened.
    @Test(.tags(.realProcess)) func aChangeWithNoLinesHasItsReason() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        func mode(_ mode: Int) throws {
            try FileManager.default.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: repo.work + "/run.sh")
        }
        for name in ["run.sh", "same.sh"] { try repo.write(name, Self.numbered(1...20)) }
        let start = try await repo.commit()
        for name in ["run.sh", "same.sh"] { try repo.write(name, Self.numbered(1...21)) }
        try repo.write("first.txt", Self.numbered(30...60))
        try mode(0o755)
        let seen = try await repo.commit()
        try mode(0o644)
        try repo.remove("first.txt")
        try repo.write("then.txt", Self.numbered(30...60))
        let head = try await repo.commit()
        try await repo.fetch()

        let pr = try repo.pr(head, start)
        let (since, states) = try await Self.since(Self.review(seen, [start]), pr, in: repo)
        expectEqual(states, ["run.sh": .changed, "same.sh": .unchanged, "then.txt": .changed])
        let files = Dictionary(uniqueKeysWithValues: since.files.map { ($0.path, $0) })
        let (run, then) = (try #require(files["run.sh"]), try #require(files["then.txt"]))
        for file in [run, then] {
            #expect(try await repo.reader.diff(file, in: since).changes.isEmpty)
            #expect(file.mode == nil && file.oldPath == nil)
        }
        expectEqual(run.shownMode, ModeChange(old: .executable, new: .file))
        #expect(run.shownOldPath == nil)
        #expect(then.shownOldPath == "first.txt" && then.shownMode == nil)
        #expect(files["same.sh"]?.shownMode == nil)
        // In All changes the two are the pull request's own.
        let all = try await repo.all(head, start).files
        #expect(all.allSatisfy { $0.shownMode == $0.mode && $0.shownOldPath == $0.oldPath })
    }

    // A file that was too slow in the whole pull request has no hunks, also when the author left it
    // alone since the review, so it's named in this scope too.
    @Test(.tags(.realProcess)) func anUnreadFileIsNamedInEachScope() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        for name in ["a.txt", "slow.txt"] { try repo.write(name, "old\n") }
        let start = try await repo.commit()
        for name in ["a.txt", "slow.txt"] { try repo.write(name, "new\n") }
        let seen = try await repo.commit()
        try repo.write("a.txt", "newer\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let slow = RepoGit(
            path: testGit, environment: repo.env, layout: repo.git.layout,
            localRemotesForTestHome: true,
            runner: SlowOutput { arguments in
                arguments.contains("--patch") && arguments.contains(start.hex)
                    && (arguments.contains("slow.txt") || arguments.last == "--")
            })
        let reader = CloneReader(git: slow, repo: repo.name)
        let pr = try repo.pr(head, start)
        let all = try await reader.compare(pr, .all, saved: SavedReview())
        let since = try await reader.since(Self.review(seen, [start]), pr, all)
        #expect(since.scope == .sinceReview && all.unread == ["slow.txt"])
        expectEqual(since.unread, ["slow.txt"])
        expectEqual(since.files.map(\.state), [.changed, .unchanged])
        #expect(since.files[1].hunks.isEmpty && !since.files[0].hunks.isEmpty)
    }

    // Git was only too slow for what changed since your review, so the hunks of the whole pull
    // request are there. Nobody has seen those changes, so an approval names the file.
    @Test(.tags(.realProcess)) func aFileUnreadSinceYourReviewIsNamed() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "old\n")
        let start = try await repo.commit()
        try repo.write("a.txt", "new\n")
        let seen = try await repo.commit()
        try repo.write("a.txt", "newer\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let slow = RepoGit(
            path: testGit, environment: repo.env, layout: repo.git.layout,
            localRemotesForTestHome: true,
            runner: SlowOutput { $0.contains("--patch") && $0.contains(seen.hex) })
        let reader = CloneReader(git: slow, repo: repo.name)
        let pr = try repo.pr(head, start)
        let all = try await reader.compare(pr, .all, saved: SavedReview())
        let since = try await reader.since(Self.review(seen, [start]), pr, all)
        #expect(since.scope == .sinceReview && since.unread.isEmpty)
        #expect(since.notShown == ["a.txt"] && all.notShown.isEmpty)
        expectEqual(ComparisonShown(since)?.notRead, ["a.txt"])
        expectEqual(ComparisonShown(since, opened: ["a.txt"])?.notRead, [])
    }

    // The rule says nothing about a file that wasn't in the pull request at the review. It can't be
    // one you've seen, so it's shown whole and never called unchanged.
    @Test(.tags(.realProcess)) func aFileYouCannotHaveSeenIsShownWhole() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        for name in ["a.txt", "later.txt"] { try repo.write(name, "old\n") }
        let start = try await repo.commit()
        try repo.write("a.txt", "new\n")
        let seen = try await repo.commit()
        try repo.write("later.txt", "new\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let pr = try repo.pr(head, start)
        let all = try await repo.reader.compare(pr, .all, saved: SavedReview())
        let since = try await repo.reader.comparison(
            SinceAnswer(step: 4, from: seen.hex), Self.review(seen, [start]), pr, all)
        expectEqual(since.files.map(\.state), [.unchanged, .fullDiff(.targetChanged)])
        let diff = try await repo.reader.diff(since.files[1], in: since)
        expectEqual(diff.asPatch, "@@\n-old\n+new\n")
    }

    // Only a submodule moved, and the user's own attributes call each file binary. The agent still
    // gets both, and when git leaves a file out, there's no text at all.
    @Test(.tags(.realProcess)) func theTextForAnAgentHasEachFile() async throws {
        let repo = try await DiffRepo(config: "[core]\n    attributesFile = ~/attributes\n")
        defer { repo.folder.remove() }
        try "* binary\n".write(
            toFile: repo.folder.realPath + "/attributes", atomically: false, encoding: .utf8)
        let ids = ["1", "2", "3"].map { String(repeating: $0, count: 40) }
        try repo.write("a.txt", "old\n")
        let start = try await repo.commit(submodules: ["sub": ids[0]])
        try repo.write("a.txt", "new\n")
        let seen = try await repo.commit(submodules: ["sub": ids[1]])
        let moved = try await repo.commit(submodules: ["sub": ids[2]])
        try repo.write("a.txt", "newer\n")
        let head = try await repo.commit(submodules: ["sub": ids[2]])
        try await repo.fetch()
        func text(_ from: CommitID, _ to: CommitID) async throws -> String? {
            let since = try await Self.since(
                Self.review(from, [start]), try repo.pr(to, start), in: repo).0
            return try await repo.reader.text(of: since)
        }
        let sub = "-Subproject commit \(ids[1])\n+Subproject commit \(ids[2])\n"
        try await expectEqual(text(seen, moved)?.contains(sub), true)
        try await expectEqual(text(moved, head)?.contains("-new\n+newer\n"), true)
        try await expectEqual(text(seen, seen), "")

        // A file that's shown whole, whose name git can't be asked for.
        let name = "cafe\u{301}.txt"
        func commit(_ text: String, on parent: CommitID?) async throws -> CommitID {
            let blob = try await repo.run(["hash-object", "-w", "--stdin"], input: Data(text.utf8))
            let tree = try await repo.run(
                ["mktree", "-z"], input: Data("100644 blob \(blob.trimmed())\t\(name)\0".utf8))
            let made = try await repo.run(
                ["commit-tree", tree.trimmed(), "-m", "x"]
                    + (parent.map { ["-p", $0.hex] } ?? []))
            return try #require(CommitID(made.trimmed()))
        }
        let base = try await commit("old\n", on: nil)
        let apart = try await commit("new\n", on: base)
        for (branch, commit) in [("base", base), ("apart", apart)] {
            try await repo.run(["update-ref", "refs/heads/" + branch, commit.hex])
        }
        try await repo.fetch()
        var since = try await Self.since(
            Self.review(base, [base]), try repo.pr(apart, base), in: repo).0
        try await expectEqual(repo.reader.text(of: since)?.contains("+new\n"), true)
        since.files[0].state = .fullDiff(.targetChanged)
        #expect(try await repo.reader.text(of: since) == nil)
    }

    // After a rebase over a target that changed the same files elsewhere: a file that only became
    // executable, one that lost its last newline, a binary, a move, and one nobody touched again.
    @Test(.tags(.realProcess)) func everyKindOfChangeAfterARebase() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        let names = ["run.sh", "end.txt", "same.txt", "from.txt", "back.txt"]
        for name in names { try repo.write(name, Self.numbered(1...40)) }
        // Not like the others, or git could take it for the file that moved.
        try repo.write("drop.txt", "drop\n")
        try repo.write("logo.png", Data([0, 1]))
        let start = try await repo.commit()
        func change(_ top: String, _ names: [String]) throws {
            for name in names { try repo.write(name, top + Self.numbered(2...39) + "last\n") }
        }
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try change("line 1\n", names)
        try repo.write("drop.txt", "drop this\n")
        try repo.write("logo.png", Data([0, 2]))
        let seen = try await repo.commit()

        try await repo.run(["checkout", "-q", "main"])
        for name in names { try repo.write(name, "target\n" + Self.numbered(2...40)) }
        let tip = try await repo.commit()
        try await repo.run(["checkout", "-q", "-B", "pr", "main"])
        try change("target\n", names)
        try repo.write("end.txt", "target\n" + Self.numbered(2...39) + "last")
        try repo.write("back.txt", "target\n" + Self.numbered(2...40))
        try repo.write("logo.png", Data([0, 3]))
        try repo.remove("from.txt")
        try repo.write("to.txt", "target\n" + Self.numbered(2...39) + "last\n")
        try repo.remove("drop.txt")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: repo.work + "/run.sh")
        let head = try await repo.commit()
        try await repo.fetch()

        let pr = try repo.pr(head, tip)
        let (since, states) = try await Self.since(Self.review(seen, [start]), pr, in: repo)
        #expect(since.says == .sinceWithoutTarget && since.target == .same)
        expectEqual(
            states,
            [
                "run.sh": .changed, "end.txt": .changed, "same.txt": .unchanged,
                "to.txt": .changed, "back.txt": .noLongerChanged, "drop.txt": .changed,
                "logo.png": .changed,
            ])
        expectEqual(since.shown["to.txt"]?.oldPath, "from.txt")
        let run = try #require(since.files.first { $0.path == "run.sh" })
        expectEqual(run.shownMode, ModeChange(old: .file, new: .executable))
        func patch(_ path: String) async throws -> String {
            let file = try #require(since.files.first { $0.path == path })
            return try await repo.reader.diff(file, in: since).asPatch
        }
        // Only what the author did, and none of the target's line at the top.
        let context = "@@\n line 37\n line 38\n line 39\n"
        let end = "-last\n+last\n\\ No newline at end of file\n"
        try await expectEqual(patch("end.txt"), context + end)
        try await expectEqual(patch("back.txt"), context + "-last\n+line 40\n")
        #expect(try await patch("run.sh").isEmpty)
        #expect(try await patch("to.txt").isEmpty)
        #expect(try await patch("logo.png").isEmpty)
        // Find goes by the same lines.
        let found = try await repo.reader.find("LAST", in: since).matches
        #expect(found.contains { $0.at == LinePlace(path: "back.txt", side: .left, line: 40) })
        #expect(!found.contains { $0.at.path == "same.txt" })
    }

    // Two people changed the same line, so the file is shown whole, and find looks in that diff.
    // A change that only the merge commit has is the author's as well.
    @Test(.tags(.realProcess)) func aChangeInAMerge() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        for name in ["both.txt", "slipped.txt", "own.txt"] {
            try repo.write(name, Self.numbered(1...20))
        }
        let start = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try repo.write("both.txt", "author\n" + Self.numbered(2...20))
        try repo.write("own.txt", "author\n" + Self.numbered(2...20))
        let seen = try await repo.commit()
        try await repo.run(["checkout", "-q", "main"])
        try repo.write("both.txt", "target\n" + Self.numbered(2...20))
        try repo.write("slipped.txt", "target\n" + Self.numbered(2...20))
        let tip = try await repo.commit()
        try await repo.run(["checkout", "-q", "pr"])
        try await repo.run(["merge", "-q", "--no-commit", "main"], fails: true)
        try repo.write("both.txt", "author and target\n" + Self.numbered(2...20))
        try repo.write("slipped.txt", "target\n" + Self.numbered(2...19) + "slipped in\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let (since, states) = try await Self.since(
            Self.review(seen, [start]), try repo.pr(head, tip), in: repo)
        expectEqual(since.bases.base.mergeBases, [tip])
        expectEqual(
            states,
            [
                "both.txt": .fullDiff(.notSeparated), "slipped.txt": .changed,
                "own.txt": .unchanged,
            ])
        let found = try await repo.reader.find("target", in: since).matches.map(\.at)
        expectEqual(
            found,
            [
                LinePlace(path: "both.txt", side: .left, line: 1),
                LinePlace(path: "both.txt", side: .right, line: 1),
                LinePlace(path: "slipped.txt", side: .right, line: 1),
            ])
    }

    // A stack of three. The first goes into main as a squash, and the other two are rebased. The
    // third shows its own change and nothing of the two below it.
    @Test(.tags(.realProcess)) func aStackOfThree() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        func write(_ parts: Int...) throws {
            for part in parts { try repo.write("\(part).txt", "part \(part)\n") }
        }
        try repo.write("start.txt", "a\n")
        _ = try await repo.commit()
        try write(1)
        _ = try await repo.commit()
        try write(2)
        let second = try await repo.commit()
        try write(3)
        let seen = try await repo.commit()
        try await repo.run(["branch", "old"])
        try await repo.run(["reset", "-q", "--hard", "main~3"])
        try repo.write("main.txt", "main\n")
        try write(1)
        _ = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "two"])
        try write(2)
        let parent = try await repo.commit()
        try write(3)
        try repo.write("4.txt", "new\n")
        let head = try await repo.commit()
        try await repo.fetch()
        var pr = PRNow(
            key: try repo.pr(head, parent).key, head: head, target: "two", tip: parent)
        var reviewed = Self.review(seen, [second])
        reviewed.base?.branch = "two"
        var (since, states) = try await Self.since(reviewed, pr, in: repo)
        expectEqual(since.says, .sinceWithoutTarget)
        expectEqual(states, ["3.txt": .unchanged, "4.txt": .changed])
        // The second goes in too, and the third points at main now.
        let main = try #require(CommitID(try await repo.run(["rev-parse", "main"]).trimmed()))
        pr = PRNow(key: pr.key, head: head, target: "main", tip: main)
        (since, states) = try await Self.since(reviewed, pr, in: repo)
        expectEqual(since.target, .renamed(from: "two", sameDiff: false))
        expectEqual(
            states,
            [
                "2.txt": .fullDiff(.targetChanged), "3.txt": .unchanged, "4.txt": .changed,
            ])
    }

    // A folder in the place of a file that the pull request changed. git gives the file a name of
    // its own making, which nobody should see, and the file itself mustn't go missing.
    @Test(.tags(.realProcess)) func aFolderInThePlaceOfAFile() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("place", "a\n")
        try repo.write("b.txt", "b\n")
        let start = try await repo.commit()
        try await repo.run(["checkout", "-q", "-b", "pr"])
        try repo.write("place", "author\n")
        try repo.write("b.txt", "author\n")
        let seen = try await repo.commit()
        try await repo.run(["checkout", "-q", "main"])
        try repo.remove("place")
        try repo.write("place/inside.txt", "target\n")
        let tip = try await repo.commit()
        try await repo.run(["checkout", "-q", "-B", "pr", "main"])
        try repo.write("b.txt", "author\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let (_, states) = try await Self.since(
            Self.review(seen, [start]), try repo.pr(head, tip), in: repo)
        expectEqual(states, ["b.txt": .unchanged, "place": .noLongerChanged])
    }

    // The new commits are the author's own, so one that came in from the target doesn't count.
    @Test(.tags(.realProcess)) func theCommitsAfterYourReview() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        func commit(_ title: String) async throws -> CommitID {
            try await repo.run(["commit", "-q", "--allow-empty", "-m", title])
            return try #require(CommitID(try await repo.run(["rev-parse", "HEAD"]).trimmed()))
        }
        let start = try await commit("Start")
        try await repo.run(["checkout", "-q", "-b", "feature"])
        let seen = try await commit("Seen")
        _ = try await commit("First")
        _ = try await commit("Second \u{e9} | $(x)\n\nMore about it")
        try await repo.run(["checkout", "-q", "main"])
        let tip = try await commit("Somebody else's")
        try await repo.run(["checkout", "-q", "feature"])
        try await repo.run(["merge", "-q", "--no-ff", "-m", "Merge main", "main"])
        let head = try await commit("Last")
        try await repo.run(["checkout", "-q", "-b", "rewritten", start.hex])
        let rewritten = try await commit("Again")
        try await repo.fetch()
        func commits(_ seen: CommitID, _ head: CommitID) async throws -> NewCommits? {
            try await Self.since(Self.review(seen, [start]), try repo.pr(head, tip), in: repo)
                .0.commits
        }
        let new = try #require(try await commits(seen, head))
        #expect(new.count == 4 && new.at != nil && new.from == seen && new.to == head)
        expectEqual(
            new.list.map(\.title), ["First", "Second \u{e9} | $(x)", "Merge main", "Last"])
        expectEqual(new.list.map(\.isMerge), [false, false, true, false])
        // Each is compared with the one before it, and the merge with the branch.
        expectEqual(new.list.map(\.parent), [seen] + new.list.dropLast().map(\.id))
        #expect(new.list.allSatisfy { !$0.author.isEmpty && $0.at != nil })
        #expect(try await commits(head, head) == nil)
        // The branch was rewritten, so there's nothing to count from. The list has what's there.
        let replaced = try #require(try await commits(seen, rewritten))
        #expect(replaced.isReplaced && replaced.count == nil)
        expectEqual(replaced.list.map(\.title), ["Again"])
    }

    @Test(.tags(.realProcess)) func oneCommitByItself() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "a\n")
        let start = try await repo.commit()
        try repo.write("a.txt", "b\nc\n")
        let one = try await repo.commit()
        try repo.write("b.txt", "d\n")
        _ = try await repo.commit()
        try await repo.fetch()
        let commit = NewCommit(id: one, parent: start, title: "One", author: "user-a")
        try await expectEqual(
            repo.reader.size(of: commit), DiffStat(files: 1, added: 2, removed: 1))
        let comparison = try await repo.reader.compare(from: commit.parent, to: commit.id)
        expectEqual(comparison.files.map(\.path), ["a.txt"])
    }

    // The reviewed commit isn't in the clone. GitHub still has it, never had it, or can't be asked,
    // and those are three different answers.
    @Test(.tags(.realProcess)) func aReviewedCommitThatsMissing() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "a\n")
        let start = try await repo.commit()
        try repo.write("b.txt", "b\n")
        let head = try await repo.commit()
        try await repo.fetch()
        // A force-push took it away before the clone was made.
        try await repo.run(["checkout", "-q", "--detach", start.hex])
        try repo.write("b.txt", "first\n")
        let seen = try await repo.commit()
        try await repo.run(["checkout", "-q", "main"])
        let pr = try repo.pr(head, start)
        #expect(try await !repo.reader.isHere(seen))
        let (since, states) = try await Self.since(Self.review(seen, [start]), pr, in: repo)
        #expect(since.says == .since && states == ["b.txt": .changed])
        // It's kept from now on, like every commit you reviewed.
        let refs = await repo.git.run(.seenRefs(number: 7), in: .clone(repo.name)).stdout
        #expect(refs.contains(SeenRef(number: 7, commit: seen).name))

        let never = try #require(CommitID(String(repeating: "7", count: 40)))
        let (gone, _) = try await Self.since(Self.review(never, [start]), pr, in: repo)
        #expect(gone.says == .versionGone && gone.scope == .all && gone.target == .unknown)
        expectEqual(gone.files.map(\.path), ["b.txt"])
        expectEqual(gone.commits, NewCommits())

        try FileManager.default.moveItem(atPath: repo.work, toPath: repo.work + "-away")
        await #expect(throws: RepoError.self) {
            try await Self.since(Self.review(never, [start]), pr, in: repo)
        }
    }

    // A review that Bifrost 1.7 saved has no merge bases. It opens as before, and shows everything.
    // With nothing sent at all there's nothing to compare with either.
    @Test(.tags(.realProcess)) func aReviewWithNoBase() async throws {
        let repo = try await DiffRepo()
        defer { repo.folder.remove() }
        try repo.write("a.txt", "a\n")
        let start = try await repo.commit()
        try repo.write("b.txt", "b\n")
        let seen = try await repo.commit()
        try repo.write("c.txt", "c\n")
        let head = try await repo.commit()
        try await repo.fetch()
        let mark = RecommendationMark(
            value: .approve, why: "", headSHA: seen, reviewID: nil,
            at: Date(timeIntervalSince1970: 0), note: "")
        var saved = SavedReview()
        let none = try await repo.reader.compare(
            try repo.pr(head, start), .sinceReview, saved: saved)
        #expect(none.says == .all && none.scope == .all)
        var run = ReviewRun(mark)
        run.submitted([])
        saved.keep(run)
        let since = try await repo.reader.compare(
            try repo.pr(head, start), .sinceReview, saved: saved)
        #expect(since.says == .couldntCompare && since.scope == .all)
        expectEqual(since.files.map(\.path), ["b.txt", "c.txt"])
        #expect(since.files.allSatisfy { $0.state == .changed })
        // The head is what you reviewed, but the target can have changed its diff since.
        let same = try await repo.reader.compare(
            try repo.pr(seen, start), .sinceReview, saved: saved)
        #expect(same.says == .couldntCompare && same.scope == .all && same.target == .unknown)
        expectEqual(same.files.map(\.path), ["b.txt"])
    }
}
