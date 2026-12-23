// The side of Overview: each requirement says how it is now, and what isn't known never looks met.
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostWindows

struct MergeNeedTests {
    private func commit(_ digit: Character = "a") throws -> CommitID {
        try #require(CommitID(String(repeating: digit, count: 40)))
    }

    private typealias Check = (CheckOutcome, CheckNeed)
    private static let failed = CheckOutcome.failed("FAILURE")

    private func head(
        _ status: MergeStatus?, mergeable: Mergeable? = .mergeable, _ rollup: Rollup = .passed,
        _ checks: [Check] = [(.passed, .required)], cut: Bool = false,
        testMerge: TestMerge = .none, decision: ReviewDecision? = nil, isPart: Bool = false
    ) throws -> PRHead {
        let checks = HeadChecks(
            rollup: rollup,
            checks: checks.map {
                HeadCheck(name: "a", outcome: $0.0, source: .status, need: $0.1)
            }, cut: cut, onHead: true, testMerge: testMerge)
        return PRHead(
            read: HeadRead(
                author: "user-a", head: try commit(), mergeable: mergeable, checks: checks),
            status: status, decision: decision, isPart: isPart)
    }

    // What it says about the checks alone.
    private func checks(
        _ status: MergeStatus?, _ rollup: Rollup, _ checks: [Check], cut: Bool = false,
        testMerge: TestMerge = .none
    ) throws -> String? {
        let head = try head(status, rollup, checks, cut: cut, testMerge: testMerge)
        return MergeNeed.all(head, talk: nil, viewer: "").first(where: \.opensChecks).map(line)
    }

    private func line(_ need: MergeNeed) -> String {
        "\(need.state) \(need.text)" + (need.detail.map { ": \($0)" } ?? "")
    }

    private func talk(
        _ decisions: [(String, ReviewState)] = [], requested: [String] = [],
        reviews: [PRReview] = []
    ) throws -> FullPR {
        FullPR(
            key: try #require(PRKey(text: "Owner/repo#1")), author: "user-a", headSHA: try commit(),
            reviews: reviews,
            decisions: decisions.map {
                FullPR.Decision(login: $0.0, userID: nil, isBot: false, state: $0.1)
            }, requested: requested)
    }

    private func lines(_ head: PRHead, _ talk: Reading<FullPR>?) -> [String] {
        MergeNeed.all(head, talk: talk, viewer: "user-a").map(line)
    }

    @Test func whatIsInTheWayComesFirst() throws {
        let talk = Reading.whole(try talk([("user-b", .changesRequested)]), at: .now)
        let head = try head(
            .dirty, mergeable: .conflicting, .failing,
            [
                (Self.failed, .required), (Self.failed, .notRequired), (Self.failed, .notRequired),
                (.running, .required),
            ], decision: .changesRequested)
        #expect(
            lines(head, talk) == [
                "failed Conflicts with main",
                "failed 1 required check failed: 2 optional failed, 1 running",
                "open Changes requested: By user-b",
            ])
    }

    @Test func whatIsMetSaysSo() throws {
        let talk = Reading.whole(try talk([("user-b", .approved), ("user-a", .approved)]), at: .now)
        #expect(
            lines(try head(.clean, decision: .approved), talk) == [
                "passed No conflicts", "passed All checks passed", "passed No changes requested",
                "passed Approved: By user-b and you",
            ])
    }

    @Test func conflictsHaveFourStates() throws {
        func text(_ status: MergeStatus?, _ mergeable: Mergeable?) throws -> String? {
            lines(try head(status, mergeable: mergeable, .absent, []), nil).first
        }
        #expect(try text(.clean, .mergeable) == "passed No conflicts")
        #expect(try text(.dirty, .unknown) == "failed Conflicts with main")
        #expect(try text(.unknown, .unknown) == "running Checking for conflicts\u{2026}")
        #expect(try text(nil, nil) == "unknown Conflict status unavailable")
        #expect(try text(.unknown, .mergeable) == "running Waiting for GitHub")
        #expect(try text(nil, .mergeable) == "unknown Merge status unavailable")
    }

    @Test func requiredAndOptionalChecksAreToldApart() throws {
        let failed = Self.failed
        let two: [Check] = [(failed, .required), (failed, .required), (.passed, .required)]
        #expect(try checks(.blocked, .failing, two) == "failed 2 required checks failed")
        #expect(
            try checks(.blocked, .running, [(.running, .required), (failed, .notRequired)])
                == "running 1 required check running: 1 optional failed")
        #expect(
            try checks(.unstable, .failing, [(.passed, .required), (failed, .notRequired)])
                == "passed All required checks passed: 1 optional failed")
        // One that has to pass and hasn't started may not be in the list, so there's no tick here.
        #expect(
            try checks(.blocked, .failing, [(.passed, .required), (failed, .notRequired)])
                == "open 1 optional check failed")
        #expect(
            try checks(.blocked, .running, [(.running, .notRequired), (.running, .notRequired)])
                == "running 2 optional checks running")
        // While GitHub blocks it, only what's in the list is sure.
        #expect(try checks(.blocked, .passed, [(.passed, .required)]) == "passed 1 check passed")
        #expect(try checks(.clean, .absent, []) == nil)
    }

    // An optional failure can't be what GitHub blocks it for.
    @Test func anOptionalFailureDoesNotExplainABlock() throws {
        let head = try head(.blocked, .failing, [(Self.failed, .notRequired)])
        #expect(
            lines(head, .whole(try talk(), at: .now)).contains {
                $0.hasPrefix("open Blocked on GitHub")
            })
    }

    @Test func whichAreRequiredIsOnlyCountedWhenItIsKnown() throws {
        let failed = Self.failed
        let some: [Check] = [(failed, .required), (failed, .notKnown)]
        #expect(try checks(.blocked, .failing, some) == "failed 2 checks failed")
        #expect(try checks(.blocked, .failing, some, cut: true) == "failed Checks failed")
        #expect(
            try checks(.unstable, .failing, some, cut: true) == "passed All required checks passed")
        // Only the test merge failed.
        #expect(
            try checks(.blocked, .passed, [(.passed, .required)], testMerge: .made(.failing))
                == "failed Checks failed")
    }

    // The list and the requirements never say two things.
    @Test func checksThatCouldNotBeReadAreTheOnesOfTheList() throws {
        let listed = MergeNeed(.failed, "2 checks failed", "From 09:07", opensChecks: true)
        func said(_ rollup: Rollup, _ checks: [Check]) throws -> String? {
            MergeNeed.all(
                try head(.blocked, rollup, checks), talk: nil, viewer: "", listed: listed
            ).first(where: \.opensChecks).map(line)
        }
        #expect(try said(.unread, []) == "failed 2 checks failed: From 09:07")
        #expect(try said(.passed, [(.passed, .required)]) != "failed 2 checks failed: From 09:07")
    }

    @Test func aConflictThatCouldNotBeReadIsTheOneOfTheList() throws {
        let listed = MergeNeed(.failed, "Conflicts with main", "From 09:07")
        func said(_ mergeable: Mergeable?) throws -> String? {
            MergeNeed.all(
                try head(nil, mergeable: mergeable), talk: nil, viewer: "", listedConflict: listed
            ).map(line).first { $0.contains("onflict") }
        }
        #expect(try said(nil) == "failed Conflicts with main: From 09:07")
        #expect(try said(.mergeable) == "passed No conflicts")
    }

    @Test func approvalsNeverPromiseThatOneMoreIsEnough() throws {
        let head = try head(.blocked, decision: .reviewRequired)
        func said(_ talk: Reading<FullPR>?) -> String? {
            MergeNeed.all(head, talk: talk, viewer: "user-a").first { $0.state == .open }.map(line)
        }
        #expect(said(.whole(try talk(), at: .now)) == "open Approval required")
        #expect(
            said(.whole(try talk([("user-b", .approved)]), at: .now))
                == "open Review required: 1 approval")
        #expect(
            said(.whole(try talk([("user-b", .approved), ("user-c", .approved)]), at: .now))
                == "open Review required: 2 approvals")
        // Nobody knows then whether somebody has approved it.
        #expect(said(.part(try talk(), at: .now)) == "open Review required")
        #expect(said(nil) == "open Review required")
    }

    @Test func aPullRequestThatNeedsNoReviewHasNoLineAboutIt() throws {
        let talk = Reading.whole(try talk([("user-b", .approved)]), at: .now)
        #expect(!lines(try head(.clean), talk).contains { $0.contains("pprov") })
    }

    // Whatever's missing, cut or not understood, only what GitHub has proved gets a tick.
    @Test func whatIsNotKnownNeverGetsATick() throws {
        let nothing = try head(nil, mergeable: nil, .unread, [], isPart: true)
        #expect(
            lines(nothing, .unread(nil)) == [
                "unknown Conflict status unavailable", "unknown Check status unavailable",
                "unknown Review status unavailable", "unknown Approval status unavailable",
            ])
        let lists: [[Check]] = [
            [], [(.passed, .required)], [(.passed, .notKnown)], [(.other, .required)],
        ]
        let open: [MergeStatus?] = [nil, .unknown, .blocked, .behind, .dirty, .draft]
        for status in open {
            for list in lists {
                for rollup in [Rollup.passed, .unread, .running, .failing] {
                    let head = try head(
                        status, mergeable: .unknown, rollup, list, cut: true, isPart: true)
                    for talk in [nil, .unread(nil), .part(try talk(), at: .now)]
                        as [Reading<FullPR>?]
                    {
                        #expect(
                            !lines(head, talk).contains { $0.hasPrefix("passed") },
                            "\(String(describing: status)) \(rollup) \(list)")
                    }
                }
            }
        }
        // It's done, with a result nobody understands.
        #expect(
            try checks(.blocked, .passed, [(.other, .required)])
                == "unknown Not all checks could be read")
    }

    @Test func blockedOnlyShowsWhenNothingElseIsInTheWay() throws {
        let talk = Reading.whole(try talk(), at: .now)
        #expect(lines(try head(.blocked), talk).first?.hasPrefix("open Blocked on GitHub") == true)
        let running = try head(.blocked, .running, [(.running, .required)])
        #expect(!lines(running, talk).contains { $0.contains("Blocked") })
        #expect(lines(try head(.behind), talk).first == "open Behind main")
        var merged = try head(.clean)
        merged.read.state = .merged
        #expect(lines(merged, talk).isEmpty)
    }

    @Test func aReviewerIsNamedOnceWithTheCommitItWasFor() throws {
        func review(_ login: String, _ commit: CommitID) throws -> PRReview {
            PRReview(
                id: try #require(NodeID("R_\(login)")), databaseID: 1,
                author: Author(login: login, isBot: false, association: .member), state: .approved,
                body: "", submittedAt: .now, commit: commit.description)
        }
        let pr = try talk(
            [("user-b", .approved), ("user-c", .changesRequested), ("user-d", .approved)],
            requested: ["user-c"],
            reviews: [try review("user-b", try commit("b")), try review("user-d", try commit())])
        #expect(
            Reviewer.all(pr, viewer: "USER-D") == [
                Reviewer(name: "user-b", says: "Approved", commit: "bbbbbbb"),
                Reviewer(name: "You", says: "Approved"),
                Reviewer(name: "user-c", says: "Requested"),
            ])
    }
}
