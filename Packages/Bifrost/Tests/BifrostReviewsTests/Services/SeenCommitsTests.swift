// The commits you reviewed (docs/behaviour/reviews.md, "Running git"): that they outlive a rewrite
// and a real gc, that there's a whole ref or none, and when the refs come and go. The first half
// runs real git on made-up repositories, the second has a git that only answers.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the commits you reviewed", .testTimeLimit)
struct SeenCommitsTests {
    // A PR whose head has two merge bases with its target, in a clone from before both.
    @MainActor
    private struct Reviewed {
        let f: RepoFixture
        let name: RepoName
        let pr: PRKey
        let first: String
        let fetched: FetchedPR

        var work: String { f.root + "/work/" + name.key }

        init() async throws {
            f = try RepoFixture()
            name = try #require(RepoName("owner-a/repo-a"))
            pr = try #require(PRKey(text: "owner-a/repo-a#7"))
            first = try await f.source(name).hex
            // The clones of Bifrost are partial, and git 2.98 never clears away what came from the
            // origin of one. That's git's choice and not a promise, so this one is an ordinary
            // clone.
            try FileManager.default.createDirectory(
                atPath: f.clone(name), withIntermediateDirectories: true)
            let source = f.root + "/sources/" + name.key + ".git"
            try await f.setup(["clone", "-q", "--no-checkout", source, "."], in: f.clone(name))
            let (f, name, first) = (f, name, first)
            func commit(_ text: String, _ parents: String...) async throws -> String {
                try await Self.commit(f, name, text, parents)
            }
            let left = try await commit("left", first)
            let right = try await commit("right", first)
            try await Self.push(
                f, name, base: try await commit("base", left, right),
                head: try await commit("head", right, left))
            fetched = try await f.store.fetchPR(pr, base: try #require(BranchName("main")))
            #expect(Set(fetched.mergeBases.map(\.hex)) == [left, right])
        }

        // Somebody rewrites the PR and its target from the first commit, Bifrost fetches both, and
        // git clears away everything that nothing names.
        func rewriteAndClear() async throws {
            let base = try await Self.commit(f, name, "other base", [first])
            let head = try await Self.commit(f, name, "other head", [base])
            try await Self.push(f, name, base: base, head: head)
            _ = try await f.store.fetchPR(pr, base: try #require(BranchName("main")))
            try await f.setup(["reflog", "expire", "--expire=now", "--all"], in: f.clone(name))
            try await f.setup(["gc", "-q", "--prune=now"], in: f.clone(name))
        }

        func has(_ commit: CommitID) async -> Bool {
            await f.gitOutput(["cat-file", "-t", commit.hex], in: f.clone(name)) == "commit"
        }

        func refs() async -> [String] {
            await f.gitOutput(
                ["for-each-ref", "--format=%(objectname) %(refname)", "refs/bifrost/seen/"],
                in: f.clone(name)
            ).split(separator: "\n").map(String.init)
        }

        func line(_ commit: CommitID, number: Int = 7) -> String {
            "\(commit.hex) refs/bifrost/seen/\(number)/\(commit.hex)"
        }

        // A commit with a file of its own.
        private static func commit(
            _ f: RepoFixture, _ name: RepoName, _ text: String, _ parents: [String]
        ) async throws -> String {
            let work = f.root + "/work/" + name.key
            try text.write(toFile: work + "/a.txt", atomically: false, encoding: .utf8)
            try await f.setup(["add", "-A"], in: work)
            let tree = await f.gitOutput(["write-tree"], in: work)
            return await f.gitOutput(
                [
                    "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                    "commit-tree", tree, "-m", text,
                ] + parents.flatMap { ["-p", $0] }, in: work)
        }

        private static func push(
            _ f: RepoFixture, _ name: RepoName, base: String, head: String
        ) async throws {
            try await f.setup(
                [
                    "push", "-q", f.root + "/sources/" + name.key + ".git",
                    "+\(base):refs/heads/main", "+\(head):refs/pull/7/head",
                ], in: f.root + "/work/" + name.key)
        }
    }

    // The reviewed commit and both of its merge bases are still there, and still compare, after the
    // PR and its target were rewritten and a gc ran. Without the ref all three are gone.
    @Test(.tags(.realProcess), arguments: [true, false])
    func aReviewedCommitOutlivesARewriteAndAClearUp(_ kept: Bool) async throws {
        let r = try await Reviewed()
        defer { r.f.folder.remove() }
        let seen = SeenCommits(git: r.f.git)
        if kept { seen.sent(r.fetched.head, r.pr) }
        await seen.idle()
        try await r.rewriteAndClear()
        #expect(await r.has(r.fetched.head) == kept)
        for base in r.fetched.mergeBases {
            #expect(await r.has(base) == kept)
            guard kept else { continue }
            #expect(await r.f.store.isAncestor(base, of: r.fetched.head, in: r.name))
            let diff = try await r.f.store.diff(r.name, from: base, to: r.fetched.head)
            #expect(diff?.contains("+head") == true)
        }
    }

    // A newer review takes the place of the older one, and a start drops the refs of a PR with
    // nothing saved. Those of another PR stay until the clones go.
    @Test(.tags(.realProcess)) func theRefsGoWithTheReviews() async throws {
        let r = try await Reviewed()
        defer { r.f.folder.remove() }
        let seen = SeenCommits(git: r.f.git)
        let other = try #require(PRKey(text: "owner-a/repo-a#70"))
        let (old, new) = (r.fetched.base, r.fetched.head)
        seen.sent(old, r.pr)
        seen.sent(old, other)
        await seen.idle()
        #expect(Set(await r.refs()) == [r.line(old), r.line(old, number: 70)])
        seen.sent(new, r.pr)
        await seen.idle()
        #expect(Set(await r.refs()) == [r.line(new), r.line(old, number: 70)])
        seen.tidy { $0 == other }
        await seen.idle()
        #expect(await r.refs() == [r.line(old, number: 70)])
        #expect(try await r.f.store.removeAllClones().isEmpty)
        #expect(!r.f.exists(r.f.clone(r.name)))
        // With no clones there's nothing to keep or to tidy.
        seen.sent(new, r.pr)
        seen.tidy { _ in false }
        await seen.idle()
        #expect(!r.f.exists(r.f.clone(r.name)))
    }

    // There's a whole ref or none: a commit that isn't there gets none, what a crash left of a
    // write reads as nothing, and two copies of Bifrost at once leave one good ref.
    @Test(.tags(.realProcess)) func thereIsNoHalfRef() async throws {
        let r = try await Reviewed()
        defer { r.f.folder.remove() }
        let (seen, second) = (SeenCommits(git: r.f.git), SeenCommits(git: r.f.git))
        let missing = try #require(CommitID(String(repeating: "1", count: 40)))
        seen.sent(missing, r.pr)
        await seen.idle()
        #expect(await r.refs().isEmpty)
        // A write that stopped halfway leaves its lock file. git takes it for no ref.
        let name = SeenRef(number: 7, commit: r.fetched.base).name
        let lock = r.f.clone(r.name) + ".git/" + name + ".lock"
        try FileManager.default.createDirectory(
            atPath: (lock as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        try String(r.fetched.base.hex.prefix(12)).write(
            toFile: lock, atomically: false, encoding: .utf8)
        seen.sent(r.fetched.base, r.pr)
        await seen.idle()
        #expect(await r.refs().isEmpty)
        seen.sent(r.fetched.head, r.pr)
        second.sent(r.fetched.head, r.pr)
        await seen.idle()
        await second.idle()
        #expect(await r.refs() == [r.line(r.fetched.head)])
    }

    // Both ways a review goes keep its commit once GitHub has it, and then drop the older refs, so
    // nothing waits for git, and one that fails stops nothing.
    @Test(arguments: [false, true], [true, false])
    func aReviewKeepsItsCommitOnceItWent(_ panel: Bool, _ works: Bool) async throws {
        let steps = Recorder<String>()
        let head = ReviewData.headHex
        let (old, new) = (
            "refs/bifrost/seen/7/\(ReviewData.oldHex)", "refs/bifrost/seen/7/\(head)"
        )
        let git = AnsweringGit(steps) { step in
            guard works else { return ExecResult(.exited(128), stderr: "No space left.") }
            let listed = "\(ReviewData.oldHex) \(old)\n\(head) \(new)\n"
            return ExecResult(.exited(0), stdout: step.hasPrefix("for") ? listed : "")
        }
        let f = try await FlowFixture(git: git)
        await f.setMark(f.findingsMark())
        f.answerFresh(pending: .some(nil))
        f.github.onRead = { if $0 == DraftQueries.freshName { steps.record("read") } }
        f.github.onWrite = { _ in steps.record("write") }
        if panel {
            let flow = f.findingsFlow()
            try flow.open(f.pr)
            try f.answerReview(try f.write(of: flow, .comment))
            try await flow.send(.comment, click: UserClick())
        } else {
            f.answerWrite(
                .approveCommit(
                    pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick()),
                state: "APPROVED")
            try await f.approver.approve(f.pr, click: UserClick())
        }
        await f.seen?.idle()
        let tidied = [
            "for-each-ref refs/bifrost/seen/7/", "update-ref -d \(old) \(ReviewData.oldHex)",
        ]
        #expect(
            steps.values == ["read", "write", "update-ref \(new) \(head)"]
                + (works ? tidied : []))
        #expect(f.written.count == 1)
        // What's saved of the PR takes the ref along later, so there is something.
        #expect(!f.store.files[f.pr].isEmpty)
        await f.end()
    }

    // A review without an answer makes no ref and drops none until a read finds it.
    @Test func anUnsureReviewKeepsItsCommitOnceItsFound() async throws {
        let steps = Recorder<String>()
        let f = try await FlowFixture(git: AnsweringGit(steps) { _ in ExecResult(.exited(0)) })
        await f.setMark(f.findingsMark())
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        let write = try f.write(of: flow, .comment)
        f.github.answers[FakeGitHub.key(write)] = .failure(.unknownOutcome("HTTP 502"))
        await #expect(throws: FindingsRefusal.unknown) {
            try await flow.send(.comment, click: UserClick())
        }
        await f.seen?.idle()
        #expect(steps.values.isEmpty)
        f.answerOwn([try #require(DraftAnswers.saved(write, at: f.wall.now))])
        await f.pollAnswered()
        await f.seen?.idle()
        let ref = "refs/bifrost/seen/7/\(f.head.hex)"
        #expect(
            steps.values == [
                "update-ref \(ref) \(f.head.hex)", "for-each-ref refs/bifrost/seen/7/",
            ])
        await f.end()
    }

    // Bifrost can quit between GitHub's answer and the ref. The record of the review is still there
    // at the next start, so the read that finds it makes the ref, unless a review of yours came
    // after it: the refs of that one are the ones to keep.
    @Test(arguments: [false, true])
    func aRefThatAQuitCutOffIsMadeAtTheNextStart(_ hasNewer: Bool) async throws {
        let f = try await FlowFixture()
        await f.setMark(f.findingsMark())
        f.answerFresh(pending: .some(nil))
        let flow = f.findingsFlow()
        try flow.open(f.pr)
        let write = try f.write(of: flow, .comment)
        try f.answerReview(write)
        f.answerOwn([])
        try await flow.send(.comment, click: UserClick())
        let steps = Recorder<String>()
        let next = try await f.restart(git: AnsweringGit(steps))
        let sent = try #require(DraftAnswers.saved(write, at: Rows.now))
        var newer = sent
        newer.id = "PRR_newer"
        newer.commit = ReviewData.oldHex
        next.answerOwn(hasNewer ? [sent, newer] : [sent])
        await next.pollAnswered()
        await next.seen?.idle()
        let ref = "refs/bifrost/seen/7/\(next.head.hex)"
        let made = ["update-ref \(ref) \(next.head.hex)", "for-each-ref refs/bifrost/seen/7/"]
        #expect(steps.values == (hasNewer ? [] : made))
        #expect(next.store.files[next.pr].submission == nil)
        await next.end()
    }

    // A click that's refused, cancelled or cut off before the write makes no ref, so none can pile
    // up.
    @Test(arguments: [false, true]) func aRefusedClickMakesNoRef(_ panel: Bool) async throws {
        let steps = Recorder<String>()
        let f = try await FlowFixture(git: AnsweringGit(steps))
        await f.setMark(f.findingsMark())
        f.answerFresh(ci: "FAILURE", pending: .some(nil))
        if panel {
            let flow = f.findingsFlow()
            try flow.open(f.pr)
            await #expect(throws: FindingsRefusal.approveRefused(.ciFailing)) {
                try await flow.approve(click: UserClick())
            }
        } else {
            await #expect(throws: ApproveRefusal.ciFailing) {
                try await f.approver.approve(f.pr, click: UserClick())
            }
        }
        await f.seen?.idle()
        #expect(steps.values.isEmpty && f.written.isEmpty)
        await f.end()
    }
}
