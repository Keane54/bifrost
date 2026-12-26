// The reviews you write on github.com (docs/behaviour/review-diff.md, "Since your review"): when
// Bifrost can tell what one was about, and that the newest one counts when it can't. The real git
// runs on a made-up repository.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("your reviews on github.com", .testTimeLimit)
struct OutsideReviewsTests {
    // What happened between the poll before the review and the one that shows it.
    enum Between: CaseIterable {
        case nothing, targetMovedOn, listedLate, headMovedOn
        case reviewedBefore, targetRewritten, targetTookPart, otherTarget, noTarget, neverSeen

        var isBaseKnown: Bool {
            switch self {
            case .nothing, .targetMovedOn, .listedLate, .headMovedOn: true
            default: false
            }
        }
    }

    // Your reviews on GitHub, read as its answer. nil: GitHub can't be reached.
    @MainActor
    private final class Reviews {
        var all: [OwnReview]? = []
        private(set) var reads = 0

        func read() -> [OwnReview]? {
            reads += 1
            // The read has only the latest ones.
            return all.flatMap {
                let last = Array($0.suffix(DraftQueries.ownReviewsLimit))
                return try? FindingsPlan.ownReviews(DraftAnswers.ownReviews(last)).get()
            }
        }
    }

    // A pull request of two commits, main with one more than it, and Reviews' files.
    @MainActor
    private struct Setup {
        let repo: DiffRepo
        let key: PRKey
        let root: CommitID
        let first: CommitID
        let head: CommitID
        let main: CommitID
        let store: ReviewsStore
        let seen: SeenCommits
        let outside: OutsideReviews
        let github = Reviews()

        init(clone: Bool = true) async throws {
            repo = try await DiffRepo()
            key = try #require(PRKey(text: "owner-a/repo-a#7"))
            try repo.write("a.txt", "one\n")
            root = try await repo.commit()
            try await repo.run(["checkout", "-q", "-b", "work"])
            try repo.write("b.txt", "b\n")
            first = try await repo.commit()
            try repo.write("b.txt", "b\nb\n")
            head = try await repo.commit()
            try await repo.run(["checkout", "-q", "main"])
            try repo.write("a.txt", "two\n")
            main = try await repo.commit()
            if clone { try await repo.fetch() }
            store = try await ReviewsStore.open(
                layout: repo.git.layout, log: Recorder<StoreEvent>(), steps: .unflushed,
                clock: ManualClock())
            seen = SeenCommits(git: repo.git)
            outside = OutsideReviews(
                git: repo.git, files: store.files, seen: seen,
                read: { [github] _, viewer in
                    expectEqual(viewer, "viewer-a")
                    return github.read()
                })
        }

        func target(_ tip: CommitID, _ name: String = "main") throws -> PRTarget {
            PRTarget(name: try #require(BranchName(name)), tip: tip)
        }

        // A review of yours that's on GitHub now, with two comments. reply: the one GitHub makes
        // for a reply.
        func write(
            _ commit: CommitID, at: Double, body: String = "", reply: Bool = false,
            comments: [OwnReview.Comment]? = [
                OwnReview.Comment(path: "b.txt", line: 1, body: "Text"),
                OwnReview.Comment(path: "a.txt", line: 1, body: "Text"),
            ]
        ) {
            github.all?.append(
                OwnReview(
                    id: "PRR_\(at)", state: .commented, commit: commit.hex,
                    submittedAt: Rows.at(at), body: body,
                    comments: reply ? comments.map { Array($0.prefix(1)) } : comments,
                    isReply: reply))
        }

        // The answer of a poll at a second. The pull request is one you've reviewed, and it has no
        // review of yours without a commit.
        func poll(
            _ second: Double, _ target: PRTarget?, _ commit: CommitID? = nil, at: Double = 0
        ) async {
            let pr = ReviewedPR(
                key: key, title: "Title", author: "author-a", updatedAt: Rows.at(second),
                yours: commit.map {
                    YourReview(verdict: .comment, at: Rows.at(at), commit: $0.hex)
                }, since: .none, target: target)
            outside.polled(PollAnswer(viewer: "viewer-a", reviewed: [pr]), now: Rows.at(second))
            await outside.idle()
            await seen.idle()
        }

        // A run whose review you sent from Bifrost.
        func send(_ commit: CommitID, at second: Double, _ base: ReviewedBase?) {
            var run = ReviewRun.of(
                RecommendationMark(
                    value: .comment, why: "Why.", headSHA: commit, reviewID: nil,
                    at: Rows.at(second), note: ""), base: base)
            run.submitted([])
            store.files.type(key) { $0.keep(run) }
        }

        func refs() async -> String {
            await repo.git.run(.seenRefs(number: 7), in: .clone(repo.name)).stdout.trimmed()
        }
    }

    // Its base is saved only when the target of the poll before it says what the merge base was,
    // whatever happened until now. The commit then has its ref as well, so a force-push can't take
    // it. Without the base it's saved all the same, as it's still your last review.
    @Test(.tags(.realProcess), arguments: Between.allCases)
    func aReviewIsSavedWithTheBaseThatIsKnown(_ between: Between) async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        if between != .neverSeen {
            await s.poll(10, between == .noTarget ? nil : try s.target(s.main))
        }
        var tip = s.main
        switch between {
        case .targetMovedOn:
            try s.repo.write("a.txt", "three\n")
            tip = try await s.repo.commit()
        case .targetRewritten:
            try await s.repo.run(["reset", "-q", "--hard", s.root.hex])
            try s.repo.write("a.txt", "other\n")
            tip = try await s.repo.commit()
        case .targetTookPart:
            try await s.repo.run(["merge", "-q", "--no-edit", s.first.hex])
            tip = try #require(
                CommitID(try await s.repo.run(["rev-parse", "HEAD"]).trimmed()))
        case .listedLate: await s.poll(20, try s.target(s.main))
        case .headMovedOn:
            try await s.repo.run(["checkout", "-q", "work"])
            try s.repo.write("b.txt", "b\nb\nb\n")
            _ = try await s.repo.commit()
        default: break
        }
        let name = between == .otherTarget ? "work" : "main"
        s.write(s.head, at: between == .reviewedBefore ? 5 : 15)
        await s.poll(30, try s.target(tip, name), s.head, at: between == .reviewedBefore ? 5 : 15)
        let saved = s.store.files[s.key]
        let base = ReviewedBase(branch: "main", mergeBases: [s.root])
        let version = ReviewedVersion(
            commit: s.head, base: between.isBaseKnown ? base : nil,
            at: Rows.at(between == .reviewedBefore ? 5 : 15))
        expectEqual(saved.lastReview, version)
        expectEqual(saved.reviewed, (between.isBaseKnown ? .known(version) : .unknown))
        await expectEqual(s.refs().hasPrefix(s.head.hex), between.isBaseKnown)
        // It's nothing you typed, so the file still goes once the pull request has been gone for
        // long, and it's the same after a restart.
        #expect(saved.isSpent && !saved.isEmpty)
        await s.store.files.close().value
        let read = try Data(contentsOf: s.repo.git.layout.reviewFile(s.key))
        expectEqual(SavedReview.read(read), .review(saved))
    }

    // You review a timeout of 10 in Bifrost. While it's closed the author makes it 30 and you
    // review that on GitHub, and then they put it back. Against the first review that's hidden, so
    // the first one never stands in for the second: everything is shown, and it says why.
    @Test(.tags(.realProcess), arguments: [true, false])
    func anOlderReviewNeverStandsInForTheNewest(_ canBeRead: Bool) async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        try await s.repo.run(["checkout", "-q", "work"])
        func push(_ timeout: Int, _ other: String) async throws -> CommitID {
            try s.repo.write("timeout.txt", "timeout = \(timeout)\n")
            try s.repo.write("b.txt", other)
            return try await s.repo.commit()
        }
        let first = try await push(10, "b\n")
        let second = try await push(30, "b\n")
        let third = try await push(10, "other\n")
        try await s.repo.fetch()
        s.send(first, at: 11, ReviewedBase(branch: "main", mergeBases: [s.root]))
        s.write(first, at: 12)
        s.write(second, at: 15)
        if !canBeRead { s.github.all = nil }
        // Bifrost starts, so this is its first poll.
        await s.poll(30, try s.target(s.main), second, at: 15)
        let shown = try await s.repo.reader.compare(
            try s.repo.pr(third, s.main), .sinceReview, saved: s.store.files[s.key])
        #expect(shown.scope == .all && shown.says == .couldntCompare)
        expectEqual(shown.files.map(\.path), ["b.txt", "timeout.txt"])
    }

    // You review a commit, the target changes, and you review the same commit again on GitHub. The
    // later review counts with the base of then, and when nobody knows that one it can't be
    // compared.
    @Test(.tags(.realProcess), arguments: [true, false])
    func theSameCommitReviewedAgain(_ isBaseKnown: Bool) async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        let old = ReviewedBase(branch: "main", mergeBases: [s.root])
        s.send(s.head, at: 5, old)
        // The target takes the first of the two commits, so the diff is only the second now.
        try await s.repo.run(["merge", "-q", "--no-edit", s.first.hex])
        let tip = try #require(
            CommitID(try await s.repo.run(["rev-parse", "HEAD"]).trimmed()))
        try await s.repo.fetch()
        if isBaseKnown { await s.poll(10, try s.target(tip)) }
        s.write(s.head, at: 6)
        s.write(s.head, at: 15)
        await s.poll(20, try s.target(tip), s.head, at: 15)
        let saved = s.store.files[s.key]
        let base = isBaseKnown ? ReviewedBase(branch: "main", mergeBases: [s.first]) : nil
        expectEqual(saved.lastReview, ReviewedVersion(commit: s.head, base: base, at: Rows.at(15)))
        let shown = try await s.repo.reader.compare(
            try s.repo.pr(s.head, tip), .sinceReview, saved: saved)
        expectEqual(shown.says, (isBaseKnown ? .noChanges : .couldntCompare))
    }

    // The review Bifrost sent shows in the poll too, at the time GitHub gave it, and it isn't read
    // again. A later one takes its place, with or without its base, and an older one never does.
    @Test(.tags(.realProcess)) func theNewestReviewCounts() async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        func saved() -> SavedReview { s.store.files[s.key] }
        let base = ReviewedBase(branch: "main", mergeBases: [s.root])
        s.send(s.first, at: 11, nil)
        expectEqual(saved().reviewed, .unknown)
        s.send(s.first, at: 12, base)
        let mine = ReviewedVersion(commit: s.first, base: base, at: Rows.at(13))
        s.store.files.type(s.key) { $0.lastReview = mine }
        let target = try s.target(s.main)
        await s.poll(10, target)
        await s.poll(20, target, s.first, at: 13)
        #expect(saved().reviewed == .known(mine) && s.github.reads == 0)
        s.write(s.head, at: 25)
        await s.poll(30, target, s.head, at: 25)
        let next = ReviewedVersion(commit: s.head, base: base, at: Rows.at(25))
        expectEqual(saved().reviewed, .known(next))
        // Known now, so it isn't read again, and one that's older changes nothing.
        await s.poll(35, target, s.head, at: 25)
        await s.poll(40, target, s.first, at: 22)
        #expect(saved().reviewed == .known(next) && s.github.reads == 1)
        s.send(s.first, at: 26, nil)
        expectEqual(saved().reviewed, .unknown)
    }

    // A review of a run is sent, and GitHub's time goes with it. That's how a second review of the
    // same commit is told from this one.
    @Test func aSentReviewHasTheTimeOfGitHub() throws {
        let commit = try ReviewData.commit()
        let base = ReviewedBase(branch: "main", mergeBases: [commit])
        let run = ReviewRun.of(
            RecommendationMark(
                value: .comment, why: "Why.", headSHA: commit, reviewID: nil, at: Rows.at(1),
                note: ""), base: base)
        func sent(_ last: ReviewedVersion?) -> SavedReview {
            var saved = SavedReview()
            saved.keep(run)
            saved.lastReview = last
            saved.send(
                Submission(
                    SentReview(.comment, run: run.id, findings: [], body: "", comments: []),
                    account: "viewer-a", commit: commit, before: [], at: Rows.at(2)))
            saved.submitted(at: Rows.at(3))
            return saved
        }
        let mine = ReviewedVersion(commit: commit, base: base, at: Rows.at(3))
        // A poll can have brought it before the read that confirmed it, without its base.
        for last in [nil, ReviewedVersion(commit: commit, base: nil, at: Rows.at(3))] {
            expectEqual(sent(last).reviewed, .known(mine))
        }
        let later = ReviewedVersion(commit: commit, base: nil, at: Rows.at(4))
        #expect(sent(later).lastReview == later && sent(later).reviewed == .unknown)
    }

    // Bifrost doesn't clone a repository for this. The review waits for a clone with the target it
    // had, however many polls that takes, and it's only read once.
    @Test(.tags(.realProcess)) func withNoCloneTheBaseWaits() async throws {
        let s = try await Setup(clone: false)
        defer { s.repo.folder.remove() }
        await s.poll(10, try s.target(s.main))
        s.write(s.head, at: 15)
        for second in [20.0, 30, 40, 50, 60] {
            await s.poll(second, try s.target(s.main), s.head, at: 15)
        }
        var version = ReviewedVersion(commit: s.head, base: nil, at: Rows.at(15))
        expectEqual(s.store.files[s.key].lastReview, version)
        try await s.repo.fetch()
        for second in [70.0, 80] { await s.poll(second, try s.target(s.main), s.head, at: 15) }
        version.base = ReviewedBase(branch: "main", mergeBases: [s.root])
        expectEqual(s.store.files[s.key].lastReview, version)
        expectEqual(s.github.reads, 1)
    }

    // You answer a lot after your review, so one read only has replies. Nothing's behind them that
    // hasn't been looked at, so your review still counts.
    @Test(.tags(.realProcess)) func manyRepliesDontHideYourReview() async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        let target = try s.target(s.main)
        await s.poll(10, target)
        s.write(s.first, at: 15)
        await s.poll(20, target, s.first, at: 15)
        let mine = s.store.files[s.key].reviewed
        #expect(mine != .none && mine != .unknown)
        let most = DraftQueries.ownReviewsLimit
        func at(_ part: Int, _ reply: Int) -> Double { Double(part * 1000 + reply) }
        for part in 1...3 {
            for reply in 1...(most / 2) { s.write(s.head, at: at(part, reply), reply: true) }
            await s.poll(at(part, most), target, s.head, at: at(part, most / 2))
            expectEqual(s.store.files[s.key].reviewed, mine)
        }
    }

    // You review, the author pushes and you reply, for which GitHub makes a review of the new
    // commit. The push still shows, also when no poll came between the three.
    @Test(.tags(.realProcess), arguments: [true, false])
    func aReplyDoesNotHideThePush(_ polledBetween: Bool) async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        let target = try s.target(s.main)
        await s.poll(10, target)
        s.write(s.first, at: 15)
        if polledBetween { await s.poll(20, target, s.first, at: 15) }
        s.write(s.head, at: 25, reply: true)
        for second in [30.0, 40, 50, 60] { await s.poll(second, target, s.head, at: 25) }
        let saved = s.store.files[s.key]
        #expect(saved.lastReview?.commit == s.first && saved.lastReview?.at == Rows.at(15))
        let since = try await s.repo.reader.compare(
            try s.repo.pr(s.head, s.main), .sinceReview, saved: saved)
        expectEqual(since.says, .since)
        #expect(since.files.map(\.path) == ["b.txt"] && since.files[0].state == .changed)
        let diff = try await s.repo.reader.diff(since.files[0], in: since)
        expectEqual(diff.asPatch, "@@\n b\n+b\n")
        // It asks once for each new one, and never again for a reply.
        expectEqual(s.github.reads, (polledBetween ? 2 : 1))
    }

    // "Add single comment" on GitHub is a review of the newest commit as well, and it says nothing
    // about the rest of the push. With a text, a second comment or a verdict it counts, and so does
    // one that Bifrost sent.
    @Test(.tags(.realProcess)) func aSingleRemarkIsNotAReview() async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        func saved() -> SavedReview { s.store.files[s.key] }
        let target = try s.target(s.main)
        let one = [OwnReview.Comment(path: "b.txt", line: 1, body: "Text")]
        await s.poll(10, target)
        s.write(s.first, at: 15)
        await s.poll(20, target, s.first, at: 15)
        s.write(s.head, at: 25, comments: one)
        await s.poll(30, target, s.head, at: 25)
        #expect(saved().lastReview?.at == Rows.at(15) && saved().unreadReview == nil)
        let since = try await s.repo.reader.compare(
            try s.repo.pr(s.head, s.main), .sinceReview, saved: saved())
        #expect(since.says == .since && since.files.map(\.path) == ["b.txt"])

        // The same one, but Bifrost has the ID of what it sent.
        var submission = Submission(
            SentReview(.comment, run: "run", findings: [], body: "", comments: []),
            account: "viewer-a", commit: s.head, before: [], at: Rows.at(34))
        submission.operations[0].githubID = "PRR_35.0"
        let sent = submission
        s.store.files.type(s.key) { $0.submission = sent }
        s.write(s.head, at: 35, comments: one)
        await s.poll(40, target, s.head, at: 35)
        expectEqual(saved().lastReview?.at, Rows.at(35))

        s.write(s.head, at: 45, body: "Fine.", comments: one)
        await s.poll(50, target, s.head, at: 45)
        expectEqual(saved().lastReview?.at, Rows.at(45))
        #expect(!ReviewAnswer.isRemark(.approved, "", comments: 1))
        #expect(!ReviewAnswer.isRemark(.commented, "", comments: 2))
        #expect(ReviewAnswer.isRemark(.commented, " \n", comments: 1))
    }

    // A second poll can come while the first one's read is slow. The pull request is read once.
    @Test(.tags(.realProcess)) func twoPollsInARowReadOnce() async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        s.write(s.head, at: 15)
        let answer = PollAnswer(
            viewer: "viewer-a",
            reviewed: [
                ReviewedPR(
                    key: s.key, title: "Title", author: "author-a", updatedAt: Rows.at(20),
                    yours: YourReview(verdict: .comment, at: Rows.at(15), commit: s.head.hex),
                    since: .none, target: try s.target(s.main))
            ])
        for second in [20.0, 21] { s.outside.polled(answer, now: Rows.at(second)) }
        await s.outside.idle()
        #expect(s.github.reads == 1 && s.store.files[s.key].lastReview?.commit == s.head)
    }

    // The same for the row in Reviewed: "1 new commit" is still there after you reply, and it never
    // goes for the moment in between. A clear holds after a reply as well.
    @Test(.tags(.realProcess), arguments: [false, true])
    func aReplyLeavesTheReviewedMark(_ isCleared: Bool) async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        var state = ReviewsState()
        func poll(_ second: Double, _ commit: CommitID, at: Double) async -> [ReviewedMark?] {
            let commits = [s.first.hex, s.head.hex]
            let yours = YourReview(verdict: .comment, at: Rows.at(at), commit: commit.hex)
            let answer = PollAnswer(
                viewer: "viewer-a",
                reviewed: [
                    ReviewedPR(
                        key: s.key, title: "Title", author: "author-a",
                        updatedAt: Rows.at(second), yours: yours,
                        since: CommitsSince(after: yours, head: s.head.hex, commits: commits),
                        target: PRTarget("main", s.main.hex), head: s.head.hex,
                        recentCommits: commits)
                ])
            state.recordReviewed(s.outside.told(answer), now: Rows.at(second))
            let before = state.reviewed[s.key]
            s.outside.polled(answer, now: Rows.at(second))
            await s.outside.idle()
            state.recordReviewed(s.outside.told(answer), now: Rows.at(second))
            return [before, state.reviewed[s.key]]
        }
        s.write(s.first, at: 15)
        for mark in await poll(20, s.first, at: 15) {
            #expect(mark?.since == .count(1) && mark?.reviewedAt == Rows.at(15))
        }
        if isCleared { state.clearReviewed([s.key], now: Rows.at(22)) }
        s.write(s.head, at: 25, reply: true)
        let whole = s.github.all
        s.github.all = nil
        let unread = await poll(30, s.head, at: 25)
        s.github.all = whole
        for mark in unread + (await poll(40, s.head, at: 25)) + (await poll(50, s.head, at: 25)) {
            if isCleared {
                #expect(mark == nil)
            } else {
                #expect(mark?.since == .count(1) && mark?.reviewedAt == Rows.at(15))
            }
        }
        // A real one moves it, and brings a cleared one back.
        s.write(s.head, at: 55)
        let next = await poll(60, s.head, at: 55)[1]
        #expect(next?.since == CommitsSince.none && next?.reviewedAt == Rows.at(55))
    }

    // GitHub can't be reached, or a comment may only be a reply. Nothing is compared then, as it
    // can be a review, and the one before it is still there when it turns out to be a reply.
    @Test(.tags(.realProcess)) func aReviewThatCannotBeReadHoldsTheComparison() async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        func saved() -> SavedReview { s.store.files[s.key] }
        let target = try s.target(s.main)
        await s.poll(10, target)
        s.write(s.first, at: 15)
        await s.poll(20, target, s.first, at: 15)
        let first = saved().reviewed
        #expect(first != .none && first != .unknown)

        s.write(s.head, at: 25, reply: true)
        let whole = s.github.all
        s.github.all = nil
        await s.poll(30, target, s.head, at: 25)
        expectEqual(saved().reviewed, .unknown)
        s.github.all = whole
        await s.poll(40, target, s.head, at: 25)
        #expect(saved().reviewed == first && saved().unreadReview == nil)

        for (at, comments) in [(45.0, nil), (55, [])] as [(Double, [OwnReview.Comment]?)] {
            s.write(s.head, at: at, comments: comments)
            await s.poll(at + 5, target, s.head, at: at)
            #expect(saved().reviewed == .unknown && saved().lastReview?.commit == s.first)
        }
        // With a text of its own it's a review, whatever its comments are.
        s.write(s.head, at: 65, body: "Fine.", comments: nil)
        await s.poll(70, target, s.head, at: 65)
        #expect(saved().lastReview?.at == Rows.at(65) && saved().unreadReview == nil)
        #expect(saved().lastReview?.base != nil)

        // As many replies as one read has: a review can be behind them.
        let last = 70 + DraftQueries.ownReviewsLimit
        for at in 71...last { s.write(s.head, at: Double(at), reply: true) }
        await s.poll(Double(last + 10), target, s.head, at: Double(last))
        expectEqual(saved().reviewed, .unknown)
    }

    // One test says what a reply is, for this and for the agent's round.
    @Test func whatAReplyIs() {
        func review(
            _ replies: [Bool], _ body: String = " \n", _ state: String = "COMMENTED"
        ) -> [String: JSONValue] {
            let comments: [JSONValue] = replies.map { ["replyTo": $0 ? ["id": "a"] : .null] }
            return [
                "state": .string(state), "body": .string(body),
                "comments": ["nodes": .array(comments)],
            ]
        }
        #expect(ReviewAnswer.isReply(review([true])) && ReviewAnswer.isReply(review([true, true])))
        #expect(!ReviewAnswer.isReply(review([true, false])) && !ReviewAnswer.isReply(review([])))
        #expect(!ReviewAnswer.isReply(review([true], "Text")))
        #expect(!ReviewAnswer.isReply(review([true], "", "APPROVED")))
    }

    // One that doesn't read is left out, as it holds nothing you typed.
    @Test func aVersionThatDoesNotReadIsLeftOut() throws {
        let pr = try ReviewData.pr()
        var saved = SavedReview()
        saved.lastReview = ReviewedVersion(
            commit: try ReviewData.commit(),
            base: ReviewedBase(branch: "main", mergeBases: [try ReviewData.commit()]),
            at: Rows.at(1))
        saved.unreadReview = Rows.at(2)
        var fields = try #require(saved.json(pr).object)
        let whole = SavedReview.read(try JSONEncoder().encode(JSONValue.object(fields)))
        expectEqual(whole, .review(saved))
        fields["unreadReview"] = nil
        fields["lastReview"] = .object(["commit": "abc"])
        let read = SavedReview.read(try JSONEncoder().encode(JSONValue.object(fields)))
        expectEqual(read, .review(SavedReview()))
    }
}
