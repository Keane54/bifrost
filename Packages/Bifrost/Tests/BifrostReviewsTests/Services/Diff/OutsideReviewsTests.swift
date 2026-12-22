// The reviews you write on github.com (docs/behaviour/review-diff.md, "Since last review"): when
// Bifrost can tell what one was about and saves it, and when it can't and saves nothing. The real
// git runs on a made-up repository.
import BifrostFoundation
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

        var isSaved: Bool {
            switch self {
            case .nothing, .targetMovedOn, .listedLate, .headMovedOn: true
            default: false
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
                layout: repo.git.layout, log: Recorder<StoreEvent>(), clock: ManualClock())
            seen = SeenCommits(git: repo.git)
            outside = OutsideReviews(git: repo.git, files: store.files, seen: seen)
        }

        func target(_ tip: CommitID, _ name: String = "main") throws -> PRTarget {
            PRTarget(name: try #require(BranchName(name)), tip: tip)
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

        func refs() async -> String {
            await repo.git.run(.seenRefs(number: 7), in: .clone(repo.name)).stdout.trimmed()
        }
    }

    // It's saved only when the target of the poll before it says what the merge base was, whatever
    // happened until now. The commit then has its ref as well, so a force-push can't take it.
    @Test(.tags(.realProcess), arguments: Between.allCases)
    func aReviewIsSavedWhenItsBaseIsKnown(_ between: Between) async throws {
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
        await s.poll(30, try s.target(tip, name), s.head, at: between == .reviewedBefore ? 5 : 15)
        let saved = s.store.files[s.key]
        guard between.isSaved else {
            #expect(saved.isEmpty && saved.reviewed == nil)
            #expect(await s.refs().isEmpty)
            return
        }
        let version = ReviewedVersion(
            commit: s.head, base: ReviewedBase(branch: "main", mergeBases: [s.root]),
            at: Rows.at(15))
        #expect(saved.reviewed == version)
        #expect(await s.refs().hasPrefix(s.head.hex))
        // It's nothing you typed, so the file still goes once the pull request has been gone for
        // long, and it's the same after a restart.
        #expect(saved.isSpent && !saved.isEmpty)
        await s.store.files.close().value
        let read = try Data(contentsOf: s.repo.git.layout.reviewFile(s.key))
        #expect(SavedReview.read(read) == .review(saved))
    }

    // The review Bifrost sent shows in the poll too. It keeps the base it was saved with, and only
    // a later review of another commit takes its place. One without a base never does.
    @Test(.tags(.realProcess)) func theNewestReviewCounts() async throws {
        let s = try await Setup()
        defer { s.repo.folder.remove() }
        func send(_ at: Double, _ base: ReviewedBase?) {
            var run = ReviewRun.of(
                RecommendationMark(
                    value: .comment, why: "Why.", headSHA: s.first, reviewID: nil,
                    at: Rows.at(at), note: ""), base: base)
            run.submitted([])
            s.store.files.type(s.key) { $0.keep(run) }
        }
        func reviewed() -> ReviewedVersion? { s.store.files[s.key].reviewed }
        send(11, nil)
        #expect(reviewed()?.at == Rows.at(11))
        let mine = ReviewedVersion(
            commit: s.first, base: ReviewedBase(branch: "main", mergeBases: [s.root]),
            at: Rows.at(12))
        send(12, mine.base)
        let target = try s.target(s.main)
        await s.poll(10, target)
        await s.poll(20, target, s.first, at: 13)
        #expect(reviewed() == mine)
        await s.poll(30, target, s.head, at: 25)
        #expect(reviewed()?.commit == s.head && reviewed()?.at == Rows.at(25))
        send(26, nil)
        #expect(reviewed()?.commit == s.head && s.store.files[s.key].runs.count == 3)
        // One that's older than what's saved changes nothing.
        await s.poll(40, target, s.first, at: 22)
        #expect(reviewed()?.commit == s.head)
    }

    // Bifrost doesn't clone a repository for this.
    @Test(.tags(.realProcess)) func withNoCloneNothingIsSaved() async throws {
        let s = try await Setup(clone: false)
        defer { s.repo.folder.remove() }
        await s.poll(10, try s.target(s.main))
        await s.poll(20, try s.target(s.main), s.head, at: 15)
        #expect(s.store.files[s.key].isEmpty)
    }

    // One that doesn't read is left out, as it holds nothing you typed.
    @Test func aVersionThatDoesNotReadIsLeftOut() throws {
        let pr = try ReviewData.pr()
        var saved = SavedReview()
        saved.lastReview = ReviewedVersion(
            commit: try ReviewData.commit(),
            base: ReviewedBase(branch: "main", mergeBases: [try ReviewData.commit()]),
            at: Rows.at(1))
        var fields = try #require(saved.json(pr).object)
        let whole = SavedReview.read(try JSONEncoder().encode(JSONValue.object(fields)))
        #expect(whole == .review(saved))
        fields["lastReview"] = .object(["commit": "abc"])
        let read = SavedReview.read(try JSONEncoder().encode(JSONValue.object(fields)))
        #expect(read == .review(SavedReview()))
    }
}
