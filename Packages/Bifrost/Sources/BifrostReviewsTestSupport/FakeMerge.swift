import BifrostReviews
import BifrostTestSupport
import Foundation

// A PR that's ready to merge as GitHub answers for the Merge button (MergeQueries), with its head
// at a and its target main, in a repository that allows a merge commit and a squash.
package struct FakeMerge {
    // Fields that are other than usual, of the PR and of its repository. NSNull is GitHub's null.
    package var fields: [String: Any]
    package var repository: [String: Any]
    package var approvers: [String]
    // How many conversations are open, beside one that's resolved.
    package var open: Int
    // The rules of its target: the methods each ruleset names, and whether the branch protection
    // asks for a linear history.
    package var rulesets: [[String]]
    package var isLinear: Bool

    package init(
        fields: [String: Any] = [:], repository: [String: Any] = [:],
        approvers: [String] = ["reviewer-b", "reviewer-d"], open: Int = 2,
        rulesets: [[String]] = [], isLinear: Bool = false
    ) {
        self.fields = fields
        self.repository = repository
        self.approvers = approvers
        self.open = open
        self.rulesets = rulesets
        self.isLinear = isLinear
    }

    package func answer() throws -> Data {
        var pull: [String: Any] = [
            "id": "PR_1", "state": "OPEN", "isDraft": false,
            "headRefOid": String(repeating: "a", count: 40), "headRefName": "topic",
            "baseRefName": "main", "mergeStateStatus": "CLEAN", "isMergeQueueEnabled": false,
            "commits": ["totalCount": 3],
            "approvals": [
                "nodes": approvers.map { ["state": "APPROVED", "author": ["login": $0]] }
                    + [["state": "CHANGES_REQUESTED", "author": ["login": "reviewer-c"]]]
            ],
            "reviewThreads": [
                "pageInfo": ["hasNextPage": false],
                "nodes": [["isResolved": true]]
                    + (0..<open).map { _ in ["isResolved": false] },
            ] as [String: Any],
            "baseRef": [
                "refUpdateRule": ["requiresLinearHistory": isLinear],
                "rules": [
                    "nodes": [["type": "DELETION", "parameters": NSNull()] as [String: Any]]
                        + rulesets.map {
                            ["type": "PULL_REQUEST", "parameters": ["allowedMergeMethods": $0]]
                        }
                ],
            ] as [String: Any],
        ]
        pull.merge(fields) { $1 }
        var repository: [String: Any] = [
            "squashMergeAllowed": true, "mergeCommitAllowed": true, "rebaseMergeAllowed": false,
        ]
        repository.merge(self.repository) { $1 }
        repository["pullRequest"] = pull
        return try JSONSerialization.data(withJSONObject: ["data": ["repository": repository]])
    }

    // What GitHub would say in the commit: mergeTitle, mergeBody, squashTitle and squashBody.
    package static func messages(_ texts: [String: Any]) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: ["data": ["repository": ["pullRequest": texts]]])
    }
}
