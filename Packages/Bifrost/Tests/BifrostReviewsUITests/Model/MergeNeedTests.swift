// The side of Overview: each requirement says how it is now, and what isn't known never looks met.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

struct MergeNeedTests {
    private func commit(_ digit: Character = "a") throws -> CommitID {
        try #require(CommitID(String(repeating: digit, count: 40)))
    }

    private typealias Check = (CheckOutcome, CheckNeed)
    private static let skipped = [HeadCheck](
        repeating: HeadCheck(
            name: "s", outcome: .passed, source: .status, passedAs: .skipped, need: .required),
        count: 2)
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
        let lines = MergeNeed.all(head, talk: nil, viewer: "")
            .filter { $0.about == .checks }.map(line)
        return lines.isEmpty ? nil : lines.joined(separator: ", ")
    }

    private func line(_ need: MergeNeed) -> String {
        "\(need.state) \(need.text)" + (need.detail.map { ": \($0)" } ?? "")
    }

    private func talk(
        _ decisions: [(String, ReviewState)] = [], requested: [String] = [],
        reviews: [PRReview] = [], threads: [Bool] = []
    ) throws -> FullPR {
        FullPR(
            key: try #require(PRKey(text: "Owner/repo#1")), author: "user-a", headSHA: try commit(),
            threads: try threads.enumerated().map {
                FullThread(
                    thread: PRThread(
                        id: try #require(NodeID("T_\($0)")), resolved: $1, path: "a", line: 1,
                        reviewID: nil,
                        comments: [
                            PRComment(
                                id: try #require(NodeID("C_\($0)")), databaseID: $0,
                                author: Author(login: "b", isBot: false, association: .member),
                                body: "Why?", createdAt: .now, url: nil)
                        ]), isOutdated: false, diffHunk: "", viewerCanReply: true)
            },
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
        expectEqual(
            lines(head, talk),
            [
                "failed Conflicts with main",
                "failed a failed",
                "failed Changes requested: By user-b",
                "warning a failed: Not required to merge",
                "running 1 check running",
            ])
    }

    @Test func whatIsMetSaysSo() throws {
        let talk = Reading.whole(try talk([("user-b", .approved), ("user-a", .approved)]), at: .now)
        expectEqual(
            lines(try head(.clean, decision: .approved), talk),
            [
                "passed No conflicts", "passed All checks passed", "passed No changes requested",
                "passed Approved: By user-b and you",
            ])
    }

    @Test func conflictsHaveFourStates() throws {
        func text(_ status: MergeStatus?, _ mergeable: Mergeable?) throws -> String? {
            lines(try head(status, mergeable: mergeable, .absent, []), nil).first
        }
        try expectEqual(text(.clean, .mergeable), "passed No conflicts")
        try expectEqual(text(.dirty, .unknown), "failed Conflicts with main")
        try expectEqual(text(.unknown, .unknown), "running Checking for conflicts\u{2026}")
        try expectEqual(text(nil, nil), "unknown Conflict status unavailable")
        try expectEqual(text(.unknown, .mergeable), "running Waiting for GitHub")
        try expectEqual(text(nil, .mergeable), "unknown Merge status unavailable")
    }

    @Test func requiredAndOptionalChecksAreToldApart() throws {
        let failed = Self.failed
        let two: [Check] = [(failed, .required), (failed, .required), (.passed, .required)]
        try expectEqual(checks(.blocked, .failing, two), "failed a failed")
        let optional = "warning a failed: Not required to merge"
        try expectEqual(
            checks(.blocked, .failing, two + [(failed, .required)]),
            "failed a failed")
        try expectEqual(
            checks(.blocked, .running, [(.running, .required), (failed, .notRequired)]),
            "\(optional), running 1 check running")
        try expectEqual(
            checks(.unstable, .failing, [(.passed, .required), (failed, .notRequired)]),
            "\(optional), passed All required checks passed")
        // One that has to pass and hasn't started may not be in the list, so there's no tick here.
        try expectEqual(
            checks(.blocked, .failing, [(.passed, .required), (failed, .notRequired)]),
            optional)
        try expectEqual(
            checks(.blocked, .running, [(.running, .notRequired), (.running, .notRequired)]),
            "running 2 optional checks running")
        // While GitHub blocks it, only what's in the list is sure.
        try expectEqual(checks(.blocked, .passed, [(.passed, .required)]), "passed 1 check passed")
        #expect(try checks(.clean, .absent, []) == nil)
    }

    // Two have room for their names. With a third their number says more.
    @Test(arguments: [
        (["lint"], "lint failed"), (["lint", "types"], "lint and types failed"),
        (["lint", "types", "unit"], "3 checks failed"),
        (["lint", "types", "unit", "lint"], "4 checks failed"),
    ])
    func upToTwoFailedChecksHaveTheirNames(_ names: [String], _ text: String) throws {
        for need in [CheckNeed.required, .notRequired] {
            var head = try head(.blocked, .failing, [])
            head.read.checks.checks = names.map {
                HeadCheck(name: $0, outcome: Self.failed, source: .status, need: need)
            }
            let said = MergeNeed.all(head, talk: nil, viewer: "").first { $0.about == .checks }
            let isCounted = names.count > 2 && need == .notRequired
            expectEqual(
                said?.text, isCounted ? text.replacing("checks", with: "optional checks") : text)
            #expect(said?.isNamed == (names.count < 3))
        }
    }

    // An optional failure can't be what GitHub blocks it for.
    @Test func anOptionalFailureDoesNotExplainABlock() throws {
        let head = try head(.blocked, .failing, [(Self.failed, .notRequired)])
        #expect(
            lines(head, .whole(try talk(), at: .now)).contains {
                $0.hasPrefix("warning Blocked on GitHub")
            })
    }

    @Test func whichAreRequiredIsOnlyCountedWhenItIsKnown() throws {
        let failed = Self.failed
        let some: [Check] = [(failed, .required), (failed, .notKnown)]
        try expectEqual(checks(.blocked, .failing, some), "failed 2 checks failed")
        try expectEqual(checks(.blocked, .failing, some, cut: true), "failed Checks failed")
        // Only the test merge failed.
        try expectEqual(
            checks(.blocked, .passed, [(.passed, .required)], testMerge: .made(.failing)),
            "failed Checks failed")
    }

    // GitHub lets it be merged, and what hasn't passed is still there to see.
    @Test func aTickLeavesNothingOut() throws {
        let passed = "passed All required checks passed"
        let some: [Check] = [(Self.failed, .required), (Self.failed, .notKnown)]
        try expectEqual(
            checks(.unstable, .failing, some),
            "warning 2 checks failed: Not required to merge, \(passed)")
        try expectEqual(
            checks(.unstable, .failing, some, cut: true),
            "warning Checks failed: Not required to merge, \(passed)")
        try expectEqual(
            checks(.clean, .running, [(.running, .notKnown), (.passed, .notKnown)]),
            "running 1 check running, \(passed)")
        try expectEqual(
            checks(.clean, .running, [(.running, .notRequired), (.passed, .required)]),
            "running 1 optional check running, \(passed)")
    }

    // The list and the requirements never say two things.
    @Test func checksThatCouldNotBeReadAreTheOnesOfTheList() throws {
        let listed = MergeNeed(.failed, "2 checks failed", "From 09:07", about: .checks)
        func said(_ rollup: Rollup, _ checks: [Check]) throws -> String? {
            MergeNeed.all(
                try head(.blocked, rollup, checks), talk: nil, viewer: "", listed: listed
            ).first { $0.about == .checks }.map(line)
        }
        try expectEqual(said(.unread, []), "failed 2 checks failed: From 09:07")
        #expect(try said(.passed, [(.passed, .required)]) != "failed 2 checks failed: From 09:07")
    }

    @Test func aConflictThatCouldNotBeReadIsTheOneOfTheList() throws {
        let listed = MergeNeed(.failed, "Conflicts with main", "From 09:07")
        func said(_ mergeable: Mergeable?) throws -> String? {
            MergeNeed.all(
                try head(nil, mergeable: mergeable), talk: nil, viewer: "", listedConflict: listed
            ).map(line).first { $0.contains("onflict") }
        }
        try expectEqual(said(nil), "failed Conflicts with main: From 09:07")
        try expectEqual(said(.mergeable), "passed No conflicts")
    }

    // Only what the read says was skipped, and only when it has all of them.
    @Test func skippedChecksHaveALineOfTheirOwn() throws {
        func said(_ status: MergeStatus, _ checks: [Check], cut: Bool = false) throws -> [String] {
            var head = try head(status, .passed, checks, cut: cut)
            head.read.checks.checks += Self.skipped
            return MergeNeed.all(head, talk: nil, viewer: "")
                .filter { $0.about == .checks }.map(line)
        }
        let passed: [Check] = [(.passed, .required)]
        try expectEqual(
            said(.clean, passed), ["passed 1 check passed", "skipped 2 checks skipped"])
        try expectEqual(
            said(.blocked, passed), ["passed 1 check passed", "skipped 2 checks skipped"])
        try expectEqual(said(.clean, []), ["skipped 2 checks skipped"])
        try expectEqual(said(.blocked, []), ["skipped 2 checks skipped"])
        try expectEqual(said(.clean, passed, cut: true), ["passed All required checks passed"])
    }

    @Test func openConversationsAreCountedWhenTheyAreAllThere() throws {
        let head = try head(.blocked)
        func said(_ talk: Reading<FullPR>?) -> [String] {
            lines(head, talk).filter { $0.hasPrefix("warning") }
        }
        let talk = try talk(threads: [false, true, false])
        let blocked = "warning Blocked on GitHub: GitHub doesn\u{2019}t say why"
        // The target may ask for them or not, so they don't explain a block.
        expectEqual(said(.whole(talk, at: .now)), ["warning 2 open conversations", blocked])
        expectEqual(said(.part(talk, at: .now)).first, "warning Open conversations")
        let one = try self.talk(threads: [false])
        expectEqual(said(.whole(one, at: .now)).first, "warning 1 open conversation")
        expectEqual(said(.whole(try self.talk(threads: [true]), at: .now)), [blocked])
        expectEqual(said(nil), [blocked])
    }

    // One GitHub doesn't count, or that's been asked for another look, doesn't stop the merge.
    @Test func aRequestForChangesThatIsOver() throws {
        func said(
            _ decision: ReviewDecision?, isBot: Bool = false, requested: [String] = []
        ) throws -> String? {
            var talk = try talk([("user-b", .changesRequested)], requested: requested)
            talk.decisions[0].isBot = isBot
            return lines(try head(.clean, decision: decision), .whole(talk, at: .now))
                .first { $0.contains("hanges") }
        }
        let (none, asked) = ("passed No changes requested", "failed Changes requested: By user-b")
        try expectEqual(said(nil), asked)
        try expectEqual(said(.reviewRequired), asked)
        try expectEqual(said(.approved), none)
        try expectEqual(said(nil, isBot: true), none)
        try expectEqual(said(nil, requested: ["USER-B"]), none)
        // GitHub says that it does.
        try expectEqual(said(.changesRequested, isBot: true, requested: ["user-b"]), asked)
    }

    @Test func approvalsNeverPromiseThatOneMoreIsEnough() throws {
        let head = try head(.blocked, decision: .reviewRequired)
        func said(_ talk: Reading<FullPR>?) -> String? {
            MergeNeed.all(head, talk: talk, viewer: "user-a").first { $0.state == .approval }.map(
                line)
        }
        expectEqual(said(.whole(try talk(), at: .now)), "approval Needs approval")
        expectEqual(
            said(.whole(try talk([("user-b", .approved)]), at: .now)),
            "approval Needs approval: user-b approved")
        expectEqual(
            said(.whole(try talk([("user-b", .approved)], requested: ["user-c"]), at: .now)),
            "approval Needs approval: user-b approved, user-c was asked")
        func asked(_ people: String...) throws -> String? {
            said(.whole(try talk(requested: people), at: .now))
        }
        try expectEqual(asked("USER-A"), "approval Needs approval: You were asked")
        try expectEqual(asked("b", "user-a"), "approval Needs approval: You and b were asked")
        try expectEqual(asked("b", "c", "d"), "approval Needs approval: b and 2 more were asked")
        // Nobody knows then who else was asked.
        expectEqual(
            said(.part(try talk(requested: ["b"]), at: .now)), "approval Needs approval")
        expectEqual(said(nil), "approval Needs approval")
    }

    @Test func aPullRequestThatNeedsNoReviewHasNoLineAboutIt() throws {
        let talk = Reading.whole(try talk([("user-b", .approved)]), at: .now)
        #expect(!lines(try head(.clean), talk).contains { $0.contains("pprov") })
    }

    // Whatever's missing, cut or not understood, only what GitHub has proved gets a tick.
    @Test func whatIsNotKnownNeverGetsATick() throws {
        let nothing = try head(nil, mergeable: nil, .unread, [], isPart: true)
        expectEqual(
            lines(nothing, .unread(nil)),
            [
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
        try expectEqual(
            checks(.blocked, .passed, [(.other, .required)]),
            "unknown Not all checks could be read")
    }

    @Test func blockedOnlyShowsWhenNothingElseIsInTheWay() throws {
        let talk = Reading.whole(try talk(), at: .now)
        expectEqual(
            lines(try head(.blocked), talk).first?.hasPrefix("warning Blocked on GitHub"), true)
        let running = try head(.blocked, .running, [(.running, .required)])
        #expect(!lines(running, talk).contains { $0.contains("Blocked") })
        expectEqual(lines(try head(.behind), talk).first, "warning Behind main")
        expectEqual(lines(try head(.draft), talk).first, "warning Still a draft")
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
        expectEqual(
            Reviewer.all(pr, viewer: "USER-D"),
            [
                Reviewer(name: "user-b", says: "Approved", commit: "bbbbbbb"),
                Reviewer(name: "You", says: "Approved"),
                Reviewer(name: "user-c", says: "Requested"),
            ])
    }
}
