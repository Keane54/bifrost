// What a conflict round decides between its steps (ConflictRoundRule), with no git, no GitHub and
// no session. Each table starts from the plain case, where the round goes on, and changes one thing
// in each row. When a poll starts a round is in ConflictRuleTests.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias Rule = ConflictRoundRule

private let head = ciCommit("a"), base = ciCommit("b"), merge = ciCommit("f")

// The read of the user's PR at head a, which conflicts with main at b.
private func read(_ change: (inout HeadRead) -> Void = { _ in }) -> HeadRead {
    var read = ciRead()
    (read.head, read.base, read.baseRef, read.mergeable) = (head, base, "main", .conflicting)
    change(&read)
    return read
}

@Suite("what a conflict round decides", .testTimeLimit)
struct ConflictRoundRuleTests {
    // MARK: - The start

    @Test func aRoundStartsOnConflictsItMayResolve() {
        func opens(_ read: HeadRead, clicked: Bool = false, allowed: Bool = true) -> Rule.Opening {
            Rule.opening(read, viewer: "Viewer-A", clicked: clicked, allowed: allowed)
        }
        let goes = Rule.Opening.merge(ConflictPair(head: head, base: base))
        expectEqual(opens(read()), goes)
        // A click counts with the setting off too.
        expectEqual(opens(read(), clicked: true, allowed: false), goes)
        expectEqual(opens(read(), allowed: false), .quiet)

        let rows: [(String, HeadRead, Rule.Opening, clicked: Rule.Opening)] = [
            ("closed", read { $0.state = .closed }, .quiet, .quiet),
            ("merged", read { $0.state = .merged }, .quiet, .quiet),
            (
                "somebody else's", read { $0.author = "user-b" }, .failed(.session(.notYours)),
                .failed(.session(.notYours))
            ),
            (
                "a fork", read { $0.isFork = true }, .failed(.session(.fork)),
                .failed(.session(.fork))
            ),
            ("no conflicts now", read { $0.mergeable = .mergeable }, .quiet, .quiet),
            // A click gets an answer, and a round of a poll waits for the next one.
            ("still unknown", read { $0.mergeable = .unknown }, .quiet, .failed(.notWorkedOut)),
            ("GitHub doesn't say", read { $0.mergeable = nil }, .quiet, .failed(.notWorkedOut)),
            ("no base", read { $0.base = nil }, .quiet, .quiet),
        ]
        for (name, read, polled, clicked) in rows {
            expectEqual(opens(read), polled, "\(name)")
            expectEqual(opens(read, clicked: true), clicked, "\(name), clicked")
        }
    }

    // MARK: - The finished merge

    @Test func aMergeOnlyStandsWhileItsHeadDoes() {
        func stands(
            _ read: HeadRead, target: String? = nil, viewer: String? = "Viewer-A",
            isOpen: Bool = true
        ) -> Rule.Standing {
            Rule.standing(read, on: head, target: target, viewer: viewer, isOpen: isOpen)
        }
        #expect(stands(read()) == .stands && stands(read(), target: "main") == .stands)
        // Whether it still conflicts is for the push to say (MergeWait).
        expectEqual(stands(read { $0.mergeable = .unknown }), .stands)
        expectEqual(stands(read { $0.state = .closed }), .over)
        expectEqual(stands(read { $0.state = .merged }), .over)
        expectEqual(stands(read { $0.head = ciCommit("c") }), .over)
        expectEqual(stands(read(), isOpen: false), .over)
        expectEqual(stands(read { $0.author = "user-b" }), .notYours)
        expectEqual(stands(read(), viewer: nil), .notYours)
        // GitHub moved a stacked PR on to another branch, so this is a merge of the old one.
        expectEqual(stands(read { $0.baseRef = "release" }, target: "main"), .over)
    }

    // Each thing that has to be known has to be known, and the first one that stands against the
    // push is the reason. What's asked later isn't read for nothing.
    @Test func aMergeGoesByItselfOnlyWhenNothingStandsAgainstIt() async throws {
        func now(_ fields: [String: Any] = [:], by approvers: [String] = []) throws -> MergeNow {
            var usual: [String: Any] = ["mergeable": "CONFLICTING"]
            usual["headRef"] = ["refUpdateRule": NSNull()]
            let branch = FakeBranch(fields: usual.merging(fields) { $1 }, approvers: approvers)
            return try MergeNow.decode(branch.answer()).get()
        }
        let free = try now(), approved = try now(by: ["reviewer-b"])
        let stack = try now(["stack": ["baseRefName": "feat-0"]])
        let linear = try now(["headRef": ["refUpdateRule": ["requiresLinearHistory": true]]])
        let side = OneSided(path: "src/app.ts", target: "main")
        let rows: [(String, [OneSided]?, MergeNow?, Bool?, MergeWait?, asked: Int)] = [
            ("nothing", [], free, false, nil, 3),
            ("one side", [side], approved, true, .oneSided(side), 1),
            ("git doesn't say", nil, free, false, .notRead, 1),
            ("GitHub doesn't say", [], nil, false, .notRead, 2),
            ("approved", [], approved, true, .approved(["reviewer-b"]), 2),
            ("a stack", [], stack, false, .stack, 2),
            ("no merge commits", [], linear, false, .noMerges, 2),
            ("a submission", [], free, true, .submission, 3),
            ("a draft that can't be read", [], free, nil, .notRead, 3),
        ]
        for (name, sides, now, hasSubmission, expected, count) in rows {
            var asked = 0
            let wait = await Rule.wait(
                for: KeptMerge(commit: merge, files: ["src/app.ts"], target: "main"), on: head,
                sides: {
                    asked += 1
                    return sides
                },
                now: {
                    asked += 1
                    return now
                },
                hasSubmission: {
                    asked += 1
                    return hasSubmission
                })
            expectEqual(wait, expected, "\(name)")
            expectEqual(asked, count, "\(name)")
        }
        // Bifrost 1.7 didn't say which branch its merge is of.
        let old = await Rule.wait(
            for: KeptMerge(commit: merge), on: head, sides: { [] }, now: { free },
            hasSubmission: { false })
        expectEqual(old, .notRead)
    }

    // MARK: - After a quit, and Push merge

    // A push that a quit cut off never goes again by itself. Its merge is there, or it waits, or
    // nobody needs it.
    @Test func afterAQuitTheBranchDecides() {
        func posted(
            _ found: PushedLook, _ now: HeadRead = read(), viewer: String? = "Viewer-A",
            isOpen: Bool = true
        ) -> Rule.Posted {
            Rule.posted(found, now, on: head, viewer: viewer, isOpen: isOpen)
        }
        let closed = read { $0.state = .closed }, moved = read { $0.head = ciCommit("c") }
        // On the branch it counts, whatever else is so by now.
        for now in [read(), closed, moved] {
            expectEqual(posted(.yes(merge), now, isOpen: false), .landed(merge))
        }
        expectEqual(posted(.no), .keep(.notOnBranch))
        expectEqual(posted(.no, read { $0.mergeable = .unknown }), .keep(.notOnBranch))
        expectEqual(posted(.no, viewer: nil), .keep(.notOnBranch))
        #expect(posted(.unknown) == .keep(.maybePushed))
        expectEqual(posted(.unknown, closed, isOpen: false), .keep(.maybePushed))
        for now in [closed, moved, read { $0.mergeable = .mergeable }] {
            expectEqual(posted(.no, now), .over)
        }
        #expect(posted(.no, isOpen: false) == .over && posted(.branchGone, closed) == .over)
        expectEqual(posted(.no, read { $0.author = "user-b" }), .notYours)
    }

    @Test func whatPushMergeDoes() {
        let kept = KeptMerge(commit: merge, target: "main")
        func click(
            _ found: PushedLook, _ now: HeadRead = read(), on kept: KeptMerge = kept
        ) -> Rule.Click {
            Rule.click(on: kept, found, now, head: head, viewer: "Viewer-A")
        }
        expectEqual(click(.no), .push)
        expectEqual(click(.no, read { $0.mergeable = .unknown }), .push)
        // Nothing says what an older Bifrost merged, and you've asked for it.
        expectEqual(click(.no, on: KeptMerge(commit: merge)), .push)
        expectEqual(click(.yes(merge), read { $0.head = merge }), .landed(merge))
        expectEqual(click(.unknown), .failed(.maybePushed))
        expectEqual(click(.branchGone, read { $0.state = .closed }), .over)
        expectEqual(click(.no, read { $0.author = "user-b" }), .failed(.session(.notYours)))
        let unfit: [(String, HeadRead)] = [
            ("a new commit", read { $0.head = ciCommit("c") }),
            ("another target", read { $0.baseRef = "release" }),
            ("no conflicts any more", read { $0.mergeable = .mergeable }),
            ("closed", read { $0.state = .closed }),
        ]
        for (name, now) in unfit { expectEqual(click(.no, now), .startAfresh, "\(name)") }
    }
}
