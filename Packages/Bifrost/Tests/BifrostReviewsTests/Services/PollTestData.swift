// The poll answers of PR 7 of Owner-A/Repo-A, a PR of the user that GitHub says can merge, for the
// tests that go from a poll to a row. Only its conversations change from one answer to the next.
import BifrostFoundation
import Foundation

@testable import BifrostReviews

enum PollData {
    // A conversation that a member opened. A nil resolved leaves the field out of the answer.
    struct Thread {
        var id: String
        var resolved: Bool?
    }

    // cut: GitHub has more conversations than the answer lists.
    static func mine(head: CommitID, threads: [Thread], cut: Bool = false) throws -> Data {
        try FixtureFiles.edited("poll-mine-health") { root in
            edit(&root, list: "toReview") { $0["nodes"] = [Any]() }
            editPR(&root, list: "mine", number: 55) { pr in
                pr["number"] = 7
                pr["repository"] = ["name": "Repo-A", "owner": ["login": "Owner-A"]]
                pr["headRefOid"] = head.hex
                pr["headRefName"] = "feat"
                pr["updatedAt"] = "2026-11-10T11:30:00Z"
                pr["mergeable"] = "MERGEABLE"
                pr["mergeStateStatus"] = "CLEAN"
                let checks: [String: Any] = [
                    "state": "SUCCESS",
                    "contexts": ["nodes": [Any](), "pageInfo": ["hasNextPage": false]],
                ]
                pr["commits"] = [
                    "nodes": [["commit": ["oid": head.hex, "statusCheckRollup": checks]]]
                ]
                pr["reviewThreads"] = [
                    "nodes": threads.map(node), "pageInfo": ["hasPreviousPage": cut],
                ]
            }
        }
    }

    private static func node(_ thread: Thread) -> [String: Any] {
        let comment: [String: Any] = [
            "id": thread.id + "c", "databaseId": 1,
            "author": ["login": "user-b", "__typename": "User"], "authorAssociation": "MEMBER",
            "body": "Fix this.", "createdAt": Rows.at(-120).formatted(.iso8601),
            "url": "https://github.com/Owner-A/Repo-A/pull/7#\(thread.id)",
        ]
        var node: [String: Any] = [
            "id": thread.id, "path": "src/a.swift", "line": 12,
            "comments": ["nodes": [comment], "pageInfo": ["hasNextPage": false]],
        ]
        if let resolved = thread.resolved { node["isResolved"] = resolved }
        return node
    }
}
