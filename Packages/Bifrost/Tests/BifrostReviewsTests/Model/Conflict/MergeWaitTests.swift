// Whether a resolved merge may go by itself (docs/behaviour/reviews.md, "Pushing a resolved
// merge"). What's read from git is in ConflictMergeTests, and the whole of it in
// ConflictRoundTests.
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
            #expect(try wait(fields.merging([field: value]) { $1 }) == .changed, "\(field)")
        }
        let conflict: [String: Any] = ["mergeable": "CONFLICTING"]
        #expect(try wait(conflict.merging(["stack": ["baseRefName": "b"]]) { $1 }) == .stack)
        #expect(try wait(conflict, by: ["user-b", "user-c"]) == .approved(["user-b", "user-c"]))
        #expect(
            MergeWait.approved(["user-b", "user-c"]).message
                == "Not pushed yet. user-b and user-c approved this pull request, and a push may "
                + "dismiss that.")
        #expect(
            MergeWait.oneSided(OneSided(path: "a.txt", target: nil)).message
                == "Not pushed yet. a.txt is exactly as it was on your branch.")
    }

    // Only a clear no from GitHub means that the branch takes merges.
    @Test func aRuleThatCantBeReadIsNoAnswer() throws {
        let branch = FakeBranch(fields: ["mergeable": "CONFLICTING"], approvers: [])
        #expect(try read(branch).takesMerges)
        #expect(try read(branch, rule: ["requiresLinearHistory": false]).takesMerges)
        let linear = try read(branch, rule: ["requiresLinearHistory": true])
        #expect(!linear.takesMerges)
        #expect(MergeWait.of(linear, head: try Rows.commit("a"), target: "main") == .noMerges)
        #expect(throws: GitHubError.self) { try read(branch, rule: nil) }
        #expect(throws: GitHubError.self) { try read(branch, rule: ["other": 1]) }
    }
}
