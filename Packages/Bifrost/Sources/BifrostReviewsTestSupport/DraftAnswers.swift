import BifrostFoundation
import BifrostReviews
import BifrostTestSupport
import Foundation

// The answers of GitHub for the tests of the Approve button, the Review panel and the Answer
// panel, for FakeGitHub: the fresh read of a PR (DraftQueries.fresh), the read of a draft review
// (DraftQueries.draft), your own reviews on a PR (DraftQueries.ownReviews) and the answer of a
// write. The answer of a write takes the field of
// its GraphQL write from GitHubWrite.mutation, so this file names no mutation.
package enum DraftAnswers {
    // A pending review in the fresh read.
    package struct Pending {
        package var id: String
        package var body: String
        package var commit: CommitID?
        package var mine: Bool

        package init(id: String, body: String = "", commit: CommitID?, mine: Bool = true) {
            self.id = id
            self.body = body
            self.commit = commit
            self.mine = mine
        }
    }

    // An opinion of the viewer in the fresh read.
    package struct Opinion {
        package var state: String
        package var commit: CommitID
        package var at: Date

        package init(state: String, commit: CommitID, at: Date) {
            self.state = state
            self.commit = commit
            self.at = at
        }
    }

    // A job of GitHub Actions in the list of checks, done with the conclusion, or still running
    // with none.
    package static func job(_ name: String, conclusion: String?) -> JSONValue {
        [
            "__typename": "CheckRun", "name": .string(name),
            "status": conclusion == nil ? "IN_PROGRESS" : "COMPLETED",
            "conclusion": conclusion.map(JSONValue.string) ?? .null, "databaseId": 11,
            "detailsUrl": .null,
            "checkSuite": [
                "app": ["slug": "github-actions"], "workflowRun": ["databaseId": 5],
            ],
        ]
    }

    // The fresh read of the PR: open, by user-a, with CI passed on the head, no pending review and
    // no opinion. viewer is the account gh is signed in to. ci is GitHub's combined result, nil for
    // a commit with no checks. checks are the checks it lists, and checked is the commit they're
    // of, the head unless a test says so. own are the IDs of the viewer's reviews on the PR. suites
    // are the check suites of the commit, a finished one of GitHub Actions unless a test says so,
    // and required the checks the base branch asks for, by its branch protection and by its
    // rulesets. mergeable and testMerge are what GitHub says about its test merge, which has no
    // checks unless a test says so, and stack is the stack the PR is in.
    // tip is the newest commit of the base branch.
    package static func fresh(
        _ pr: PRKey, viewer: String = "viewer-a", id: String = "PR_node7", url: String? = nil,
        state: String = "OPEN", author: String = "user-a", head: CommitID,
        target: String = "main", tip: String? = nil,
        ci: String? = "SUCCESS", checks: [JSONValue] = [], checked: CommitID? = nil,
        pending: Pending? = nil, opinions: [Opinion] = [], own: [String] = [],
        suites: JSONValue = suites([suite("github-actions", "COMPLETED")]),
        required: JSONValue = required(), mergeable: String = "MERGEABLE",
        testMerge: JSONValue = testMerge(nil), stack: JSONValue = .null
    ) -> Data {
        let contexts: JSONValue = [
            "pageInfo": ["hasNextPage": false], "nodes": .array(checks),
        ]
        let commit: JSONValue = [
            "oid": .string((checked ?? head).hex),
            "statusCheckRollup": ci.map { ["state": .string($0), "contexts": contexts] } ?? .null,
        ]
        let pendings: [JSONValue] = pending.map {
            [
                [
                    "id": .string($0.id), "body": .string($0.body),
                    "viewerDidAuthor": .bool($0.mine),
                    "commit": $0.commit.map { ["oid": .string($0.hex)] } ?? .null,
                ]
            ]
        } ?? []
        let opinionList: [JSONValue] = opinions.map {
            [
                "state": .string($0.state), "submittedAt": .string($0.at.formatted(.iso8601)),
                "commit": ["oid": .string($0.commit.hex)],
            ]
        }
        var base = required.object ?? [:]
        if let tip { base["target"] = ["oid": .string(tip)] }
        return json([
            "data": [
                "viewer": ["login": .string(viewer)],
                "repository": [
                    "pullRequest": [
                        "id": .string(id), "baseRefName": .string(target),
                        "url": .string(url ?? pr.webURL.absoluteString),
                        "state": .string(state), "headRefOid": .string(head.hex),
                        "author": ["login": .string(author)],
                        "commits": ["nodes": [["commit": commit]]],
                        "pending": ["nodes": .array(pendings)],
                        "opinions": ["nodes": .array(opinionList)],
                        "own": ["nodes": .array(own.map { ["id": .string($0)] })],
                        "suites": [
                            "nodes": [
                                [
                                    "commit": [
                                        "oid": .string((checked ?? head).hex),
                                        "checkSuites": suites,
                                    ]
                                ]
                            ]
                        ],
                        "baseRef": .object(base), "mergeable": .string(mergeable),
                        "potentialMergeCommit": testMerge, "stack": stack,
                    ]
                ]
            ]
        ])
    }

    // GitHub's test merge, with its combined result, or nil for one with no checks.
    package static func testMerge(_ state: String?) -> JSONValue {
        [
            "oid": .string(String(repeating: "c", count: 40)),
            "statusCheckRollup": state.map { ["state": .string($0)] } ?? .null,
        ]
    }

    // A check suite of the app with the slug, or of an app GitHub doesn't name.
    package static func suite(_ app: String?, _ status: String) -> JSONValue {
        ["status": .string(status), "app": app.map { ["slug": .string($0)] } ?? .null]
    }

    // cut: GitHub has more suites than the read lists.
    package static func suites(_ list: [JSONValue], cut: Bool = false) -> JSONValue {
        ["pageInfo": ["hasNextPage": .bool(cut)], "nodes": .array(list)]
    }

    // The checks the base branch asks for: by its branch protection, and by a ruleset. A ruleset
    // has other rules too, and those have nothing the read asks for.
    package static func required(
        protection: [String]? = nil, rulesets: [String] = [], cut: Bool = false
    ) -> JSONValue {
        let rules: [JSONValue] = [
            ["parameters": .null], ["parameters": [:]],
            [
                "parameters": [
                    "requiredStatusChecks": .array(rulesets.map { ["context": .string($0)] })
                ]
            ],
        ]
        return [
            "refUpdateRule": protection.map {
                ["requiredStatusCheckContexts": .array($0.map(JSONValue.string))]
            } ?? .null,
            "rules": ["pageInfo": ["hasNextPage": .bool(cut)], "nodes": .array(rules)],
        ]
    }

    // The read of your own finished reviews on a PR. One with no comments (nil) says that it has
    // one more than the read gives.
    package static func ownReviews(_ reviews: [OwnReview]) -> Data {
        let list: [JSONValue] = reviews.map { review in
            let comments: [JSONValue] = (review.comments ?? []).map {
                [
                    "path": .string($0.path), "body": .string($0.body),
                    "originalLine": $0.line.map(JSONValue.int) ?? .null,
                    "originalStartLine": $0.startLine.map(JSONValue.int) ?? .null,
                    "replyTo": review.isReply ? ["id": "PRRC_first"] : .null,
                ]
            }
            return [
                "id": .string(review.id), "state": .string(review.state.rawValue),
                "submittedAt": review.submittedAt.map { .string($0.formatted(.iso8601)) } ?? .null,
                "body": .string(review.body),
                "commit": review.commit.map { ["oid": .string($0)] } ?? .null,
                "comments": [
                    "totalCount": .int(review.comments?.count ?? 1), "nodes": .array(comments),
                ],
            ]
        }
        return json(["data": ["repository": ["pullRequest": ["reviews": ["nodes": .array(list)]]]]])
    }

    // The review that GitHub has once it took the write, or nil for a write that's no review.
    package static func saved(_ write: GitHubWrite, id: String = "PRR_done", at: Date? = nil)
        -> OwnReview?
    {
        switch write {
        case .approveCommit(_, let commit, _):
            return OwnReview(
                id: id, state: .approved, commit: commit.hex, submittedAt: at, body: "",
                comments: [])
        case .reviewCommit(_, let commit, let event, let body, let threads, _):
            let state: ReviewState =
                switch event {
                case .approve: .approved
                case .comment: .commented
                case .requestChanges: .changesRequested
                }
            return OwnReview(
                id: id, state: state, commit: commit.hex, submittedAt: at, body: body,
                comments: threads.map {
                    OwnReview.Comment(
                        path: $0.path, line: $0.line, startLine: $0.startLine, body: $0.body)
                })
        default:
            return nil
        }
    }

    // One page of the read of a draft review: pending, by the viewer, on the commit.
    package static func draft(
        _ id: String, state: String = "PENDING", body: String, commit: CommitID?, mine: Bool = true,
        comments: [DraftRead.Comment], next: String? = nil
    ) -> Data {
        let nodes: [JSONValue] = comments.map { comment in
            [
                "id": .string(comment.id.text), "path": .string(comment.path),
                "line": comment.line.map(JSONValue.int) ?? .null,
                "startLine": comment.startLine.map(JSONValue.int) ?? .null,
                "originalLine": .null, "originalStartLine": .null,
                "diffHunk": .string(comment.hunk), "body": .string(comment.body),
            ]
        }
        let pageInfo: JSONValue =
            next.map { ["hasNextPage": true, "endCursor": .string($0)] } ?? ["hasNextPage": false]
        return json([
            "data": [
                "node": [
                    "id": .string(id), "state": .string(state), "body": .string(body),
                    "viewerDidAuthor": .bool(mine),
                    "commit": commit.map { ["oid": .string($0.hex)] } ?? .null,
                    "comments": ["pageInfo": pageInfo, "nodes": .array(nodes)],
                ]
            ]
        ])
    }

    // The answer of a write that GitHub made: its review with the state (or no state) and the
    // time GitHub gives a submitted review (or none).
    package static func written(
        _ write: GitHubWrite, id: String = "PRR_done", state: String? = nil,
        submittedAt: String? = nil
    ) -> Data {
        var object: [String: JSONValue] = ["id": .string(id)]
        if let state { object["state"] = .string(state) }
        if let submittedAt { object["submittedAt"] = .string(submittedAt) }
        let field = write.mutation ?? ""
        return json(["data": .object([field: .object(["pullRequestReview": .object(object)])])])
    }

    package static func json(_ value: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)) ?? Data()
    }
}

extension ReviewRun {
    // The result a round leaves with the mark, whole: compared with the target of the mark from one
    // merge base. A mark without a target gives one without a base.
    package static func of(_ mark: RecommendationMark) -> ReviewRun {
        of(mark, base: mark.target.map { ReviewedBase(branch: $0, mergeBases: [mark.headSHA]) })
    }

    package static func of(_ mark: RecommendationMark, base: ReviewedBase?) -> ReviewRun {
        ReviewRun(
            ReviewOutcome(
                recommendation: mark.value, reason: mark.why, note: mark.note, summary: "",
                findings: mark.findings),
            id: ReviewRun(mark).id, commit: mark.headSHA, at: mark.at, diff: "", base: base)
    }
}

extension SavedReview {
    // Save the whole result of the mark, unless it's here with what a test did to it.
    package mutating func keepResult(of mark: RecommendationMark) {
        let run = ReviewRun.of(mark)
        let isHere = runs.contains {
            $0.id == run.id && $0.base == run.base
                && $0.findings.map(\.finding) == run.findings.map(\.finding)
        }
        if !isHere { keep(run) }
    }
}
