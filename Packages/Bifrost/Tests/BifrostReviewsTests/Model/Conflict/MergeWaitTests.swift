// Whether a resolved merge may go by itself (docs/behaviour/reviews.md, "Pushing a resolved
// merge"). What's read from git is in ConflictMergeTests, and the whole of it in
// ConflictRoundJourneyTests.
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("what a resolved merge waits for", .testTimeLimit)
struct MergeWaitTests {
    private func read(_ branch: FakeBranch, rule: Any? = NSNull()) throws -> MergeNow {
        var branch = branch
        if let rule { branch.fields["headRef"] = ["refUpdateRule": rule] }
        return try MergeNow.decode(branch.answer()).get()
    }

    @Test func eachConditionHasToHold() throws {
        let head = try Rows.commit("a")
        func wait(_ fields: [String: Any] = [:], by approvers: [String] = []) throws -> MergeWait? {
            let branch = FakeBranch(fields: fields, approvers: approvers)
            return .of(try read(branch), head: head, target: "main")
        }
        #expect(try wait(["mergeable": "CONFLICTING"]) == nil)
        // GitHub hasn't worked it out yet, and the merge still fits.
        #expect(try wait(["mergeable": "UNKNOWN"]) == nil)
        for (field, value) in [
            ("state", "CLOSED"), ("viewerDidAuthor", false), ("headRefOid", FakeBranch.hex("c")),
            ("baseRefName", "release"), ("mergeable", "MERGEABLE"),
        ] as [(String, Any)] {
            let fields: [String: Any] = ["mergeable": "CONFLICTING"]
            try expectEqual(wait(fields.merging([field: value]) { $1 }), .changed, "\(field)")
        }
        let conflict: [String: Any] = ["mergeable": "CONFLICTING"]
        try expectEqual(wait(conflict.merging(["stack": ["baseRefName": "b"]]) { $1 }), .stack)
        try expectEqual(wait(conflict, by: ["user-b", "user-c"]), .approved(["user-b", "user-c"]))
    }

    // The tip of the row says what the merge waits for.
    @Test func eachWaitHasItsText() {
        let texts: [(MergeWait, String)] = [
            (
                .oneSided(OneSided(path: "a.txt", target: nil)),
                "a.txt is exactly as it was on your branch."
            ),
            (
                .oneSided(OneSided(path: "a.txt", target: "main")),
                "a.txt is exactly as it was in main."
            ),
            (
                .approved(["user-b", "user-c"]),
                "user-b and user-c approved this pull request, and a push may dismiss that."
            ),
            (.stack, "This pull request is in a stack."),
            (.noMerges, "This branch doesn't take merge commits."),
            (.submission, "You have a submission that isn't finished."),
            (.changed, "The pull request has changed since the conflicts were resolved."),
            (.notRead, "Bifrost couldn't check whether it can go."),
        ]
        for (wait, text) in texts {
            expectEqual(wait.message, "Not pushed yet. " + text, "\(wait)")
        }
    }

    // Only a clear no from GitHub means that the branch takes merges.
    @Test func aRuleThatCantBeReadIsNoAnswer() throws {
        let branch = FakeBranch(fields: ["mergeable": "CONFLICTING"], approvers: [])
        #expect(try read(branch).takesMerges)
        #expect(try read(branch, rule: ["requiresLinearHistory": false]).takesMerges)
        let linear = try read(branch, rule: ["requiresLinearHistory": true])
        #expect(!linear.takesMerges)
        expectEqual(MergeWait.of(linear, head: try Rows.commit("a"), target: "main"), .noMerges)
        #expect(throws: GitHubError.self) { try read(branch, rule: nil) }
        #expect(throws: GitHubError.self) { try read(branch, rule: ["other": 1]) }
    }
}
