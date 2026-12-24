import BifrostReviews
import BifrostTestSupport
import Foundation

// The branch of a PR as GitHub answers for Update branch (BranchQueries). a is the commit on the
// screen, d the newest one of main, and e the merge of the two.
package struct FakeBranch {
    package var head: Character
    package var target: String
    // Fields that are other than usual.
    package var fields: [String: Any]
    package var approvers: [String]
    // Each commit with its parents.
    package var commits: [(id: Character, parents: String, author: String)] = [
        ("a", "0", "viewer-a")
    ]

    package init(
        head: Character = "a", target: String = "main", fields: [String: Any] = [:],
        approvers: [String] = ["reviewer-b"]
    ) {
        self.head = head
        self.target = target
        self.fields = fields
        self.approvers = approvers
    }

    package static func hex(_ character: Character) -> String {
        String(repeating: character, count: 40)
    }

    package var updated: FakeBranch { with("e", "ad", by: "viewer-a") }

    package func with(_ id: Character, _ parents: String, by author: String) -> FakeBranch {
        var branch = self
        branch.head = id
        branch.commits.append((id, parents, author))
        return branch
    }

    package func answer() throws -> Data {
        var pull: [String: Any] = [
            "id": "PR_1", "state": "OPEN", "viewerDidAuthor": true, "headRefOid": Self.hex(head),
            "headRefName": "topic", "baseRefName": target, "mergeable": "MERGEABLE",
            "mergeStateStatus": "BEHIND", "isMergeQueueEnabled": false,
            "viewerCanUpdateBranch": true, "stack": NSNull(),
            "approvals": [
                "nodes": approvers.map { ["state": "APPROVED", "author": ["login": $0]] }
                    + [["state": "CHANGES_REQUESTED", "author": ["login": "reviewer-c"]]]
            ],
            "commits": [
                "nodes": commits.map { commit in
                    [
                        "commit": [
                            "oid": Self.hex(commit.id),
                            "parents": ["nodes": commit.parents.map { ["oid": Self.hex($0)] }],
                            "author": ["user": ["login": commit.author]],
                        ]
                    ]
                }
            ],
        ]
        pull.merge(fields) { $1 }
        return try JSONSerialization.data(
            withJSONObject: ["data": ["repository": ["pullRequest": pull]]])
    }

    package func read() throws -> BranchNow { try BranchNow.decode(answer()).get() }

    // What an update would bring in (BranchQueries.incoming).
    package static func incoming(_ count: Int, _ headlines: [String]) throws -> Data {
        let commits = zip("123456789", headlines).map { id, headline in
            [
                "oid": hex(id), "messageHeadline": headline, "author": ["name": "Reviewer B"],
            ] as [String: Any]
        }
        let compare: [String: Any] = ["aheadBy": count, "commits": ["nodes": commits]]
        let pull = ["headRef": ["compare": compare]]
        return try JSONSerialization.data(
            withJSONObject: ["data": ["repository": ["pullRequest": pull]]])
    }
}
