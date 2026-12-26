import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("what the sheet of Merge reads", .testTimeLimit)
struct MergeFactsTests {
    @Test func theSheetReadsWhatItSays() async throws {
        let github = FakeGitHub(answers: [
            MergeQueries.factsName: .success(try FakeMerge().answer())
        ])
        let pr = try Rows.key("owner-a/repo-a#1")
        let facts = try await MergeQueries.facts(pr, on: GitHubClient(access: github))
        #expect(facts.branch == "topic" && facts.commits == 3)
        #expect(facts.open == 2 && !facts.hasMoreOpen)
        expectEqual(facts.approvers, ["reviewer-b", "reviewer-d"])
        let head = try Rows.commit("a")
        #expect(facts.fresh.hasQueue == false && facts.fresh.head == head)
        expectEqual(github.calls, [.read(MergeQueries.factsName)])
    }

    // What the answer lacks isn't left out of the sheet without a word.
    @Test func anAnswerThatLacksSomethingIsNone() throws {
        for field in ["headRefName", "commits", "approvals", "reviewThreads"] {
            let answer = try FakeMerge(fields: [field: NSNull()]).answer()
            expectEqual(MergeFacts.decode(answer), .failure(.badAnswer), "\(field)")
        }
        let base = ["refUpdateRule": NSNull()]
        let answer = try FakeMerge(fields: ["baseRef": base]).answer()
        expectEqual(MergeFacts.decode(answer), .failure(.badAnswer))
    }

    // The repository allows all three, and the rules of the target decide what's left of them.
    @Test func theRulesOfTheTargetLeaveFewerMethods() throws {
        let all = ["squashMergeAllowed", "mergeCommitAllowed", "rebaseMergeAllowed"]
        let repository = Dictionary(uniqueKeysWithValues: all.map { ($0, true) })
        func left(_ merge: FakeMerge) throws -> [MergeMethod] {
            var merge = merge
            merge.repository = repository
            return try MergeFacts.decode(try merge.answer()).get().fresh.allowed
        }
        try expectEqual(left(FakeMerge()), [.merge, .squash, .rebase])
        try expectEqual(left(FakeMerge(rulesets: [["SQUASH"]])), [.squash])
        try expectEqual(
            left(FakeMerge(rulesets: [["SQUASH", "REBASE"], ["MERGE", "REBASE"]])), [.rebase])
        try expectEqual(left(FakeMerge(rulesets: [["SQUASH"], ["MERGE"]])), [])
        try expectEqual(left(FakeMerge(isLinear: true)), [.squash, .rebase])
        let linear: [String: Any] = [
            "refUpdateRule": NSNull(),
            "rules": ["nodes": [["type": "REQUIRED_LINEAR_HISTORY", "parameters": NSNull()]]],
        ]
        try expectEqual(left(FakeMerge(fields: ["baseRef": linear])), [.squash, .rebase])
        // No ruleset at all, and a branch that's gone.
        let none: [String: Any] = ["refUpdateRule": NSNull(), "rules": NSNull()]
        for base: Any in [none, NSNull()] {
            try expectEqual(left(FakeMerge(fields: ["baseRef": base])), [.merge, .squash, .rebase])
        }
    }

    // It asks only for the methods the repository allows, and gives no text GitHub didn't. An empty
    // description is one, and it keeps its lines.
    @Test func theTextsAreGitHubs() async throws {
        let github = FakeGitHub()
        let asked = Recorder<[String: GraphQLValue]>()
        let answer = try FakeMerge.messages([
            "squashTitle": "On\u{200B}e (#1)", "squashBody": "* one\r\n\r\n* tw\u{202E}o",
        ])
        github.onQuery = {
            asked.record($0.variables)
            return .success(answer)
        }
        let messages = try await MergeQueries.messages(
            try Rows.key("owner-a/repo-a#1"), [.squash, .rebase], on: GitHubClient(access: github))
        expectEqual(messages[.squash], MergeMessage(title: "One (#1)", body: "* one\n\n* two"))
        #expect(messages[.merge] == MergeMessage() && messages[.rebase] == nil)
        let first = try #require(asked.values.first)
        #expect(first["squash"] == .bool(true) && first["merge"] == .bool(false))
        let empty = try MergeFacts.messages(
            try FakeMerge.messages(["mergeTitle": " ", "mergeBody": ""])
        ).get()
        expectEqual(empty[.merge], MergeMessage(body: ""))
    }
}
