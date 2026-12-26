import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

// Whether the failed checks of For review PRs have to pass: only an answer that says it of every
// one that failed counts.
@testable import BifrostReviews

@Suite(.testTimeLimit)
struct FailedChecksQueryTests {
    private static func check(
        _ id: Int, _ conclusion: String = "FAILURE", required: Bool?
    ) -> JSONValue {
        var fields: [String: JSONValue] = [
            "__typename": "CheckRun", "name": .string("check-\(id)"), "status": "COMPLETED",
            "conclusion": .string(conclusion), "databaseId": .number(Double(id)),
        ]
        if let required { fields["isRequired"] = .bool(required) }
        return .object(fields)
    }

    private static func pull(
        _ checks: [JSONValue], state: JSONValue = "FAILURE", more: Bool = false,
        commit: String = "aaaa111"
    ) -> JSONValue {
        [
            "pullRequest": [
                "headRefOid": "aaaa111",
                "commits": [
                    "nodes": [
                        [
                            "commit": [
                                "oid": .string(commit),
                                "statusCheckRollup": [
                                    "state": state,
                                    "contexts": [
                                        "nodes": .array(checks),
                                        "pageInfo": ["hasNextPage": .bool(more)],
                                    ],
                                ],
                            ]
                        ]
                    ]
                ],
            ]
        ]
    }

    private func said(_ pull: JSONValue) throws -> Bool? {
        let pr = try #require(PRKey(text: "owner-a/repo-b#101"))
        let data = ReviewData.json(["data": ["pr0": pull]])
        return FailedChecksQuery.decode(data, [pr])[pr]?.isOptional
    }

    @Test func onlyAWholeAnswerSaysThatTheyAreOptional() throws {
        let optional = Self.check(1, required: false)
        let passed = Self.check(2, "SUCCESS", required: true)
        try expectEqual(said(Self.pull([optional, passed])), true)
        try expectEqual(said(Self.pull([optional, Self.check(3, required: true)])), false)
        // One it doesn't say it of, a list that goes on, another commit, or nothing that failed.
        #expect(try said(Self.pull([optional, Self.check(3, required: nil)])) == nil)
        #expect(try said(Self.pull([optional], more: true)) == nil)
        #expect(try said(Self.pull([optional], commit: "bbbb222")) == nil)
        #expect(try said(Self.pull([passed])) == nil)
        #expect(try said(Self.pull([optional], state: "PENDING")) == nil)
        #expect(try said(.null) == nil)
        // A required one is enough, also in a list that goes on.
        try expectEqual(said(Self.pull([Self.check(3, required: true)], more: true)), false)
        try expectEqual(
            said(
                Self.pull([
                    [
                        "__typename": "StatusContext", "context": "ci", "state": "ERROR",
                        "isRequired": false,
                    ]
                ])), true)
    }

    // The names and numbers go as variables, and it's a read.
    @MainActor @Test func everyPRIsInOneQuery() throws {
        let prs = try ["owner-a/repo-b#101", "owner-c/repo-d#7"].map { text in
            try #require(PRKey(text: text))
        }
        let query = FailedChecksQuery.query(prs)
        #expect(query.isRead && !query.text.contains("owner-a") && !query.text.contains("101"))
        expectEqual(query.variables["owner1"], .string("owner-c"))
        #expect(query.variables["number1"] == .int(7) && query.variables.count == 6)
        #expect(query.text.contains("isRequired(pullRequestNumber: $number1)"))
    }
}
