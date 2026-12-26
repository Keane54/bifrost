// Every write that Bifrost can make on GitHub (docs/behaviour/reviews.md, "Safety"). This file is
// the only code that names a GraphQL mutation or builds the argv of a write (the forbidden rule
// github-write). Only the Merge button's write merges a PR, and only Update branch has GitHub merge
// the target into a branch. No case rebases a branch, turns on auto-merge, dismisses, unresolves,
// closes or reopens a PR, makes a PR a draft, or edits a PR or a ref (the rule github-never), and
// none makes, adds to, edits or submits a pending review. Only a comment of your own in a
// conversation can be edited or deleted. Those two, Ready for review, an approve, a review of a
// commit, a merge, an update and the delete of an old pending review need a UserClick, which only
// the Reviews panels make (the rule user-click). A re-run needs one too, or the CI consent.
//
// Each value goes in a variable of the JSON on the stdin of gh, never in the text of a mutation
// and never in the argv. The event of an approve and of a review of a commit is a part
// of the text of its mutation, not a variable.
import BifrostFoundation
import Foundation

// The proof that the user clicked a button of the Reviews panels. Only the panels and the tests
// make one (the forbidden rule user-click).
package struct UserClick: Sendable, Equatable {
    package init() {}
}

// The event of a Comment or Request changes of the Review panel. Approve has its own writes.
package enum DraftEvent: String, Sendable {
    case comment = "COMMENT", requestChanges = "REQUEST_CHANGES"
}

// The event of a review of a commit (reviewCommit). Its raw value goes in the text of the
// mutation, never in a variable.
package enum ReviewEvent: String, Sendable {
    case approve = "APPROVE", comment = "COMMENT", requestChanges = "REQUEST_CHANGES"

    package init(_ event: DraftEvent) {
        switch event {
        case .comment: self = .comment
        case .requestChanges: self = .requestChanges
        }
    }
}

// The side of the diff of a comment.
package enum DiffSide: String, Sendable, Codable {
    case left = "LEFT", right = "RIGHT"
}

// A comment of a draft review on one line of the diff, or on a range of lines of one side: from
// startLine to line. The first line of a range is on the side of the comment.
package struct DraftComment: Sendable, Equatable, Codable {
    package var path: String
    package var line: Int
    package var side: DiffSide
    package var startLine: Int?
    package var body: String

    package init(path: String, line: Int, side: DiffSide, startLine: Int? = nil, body: String) {
        self.path = path
        self.line = line
        self.side = side
        self.startLine = startLine
        self.body = body
    }
}

// One file of a signed commit: the new bytes, or nil for a delete.
package struct FileChange: Sendable, Equatable {
    package var path: String
    package var contents: Data?

    package init(path: String, contents: Data?) {
        self.path = path
        self.contents = contents
    }
}

// A commit that GitHub makes and signs on the branch (createCommitOnBranch). GitHub refuses it
// when the head of the branch is not expectedHead, so it never replaces a commit.
package struct SignedCommit: Sendable, Equatable {
    package var repo: RepoName
    package var branch: BranchName
    package var expectedHead: CommitID
    package var headline: String
    package var body: String
    package var changes: [FileChange]

    package init(
        repo: RepoName, branch: BranchName, expectedHead: CommitID, headline: String, body: String,
        changes: [FileChange]
    ) {
        self.repo = repo
        self.branch = branch
        self.expectedHead = expectedHead
        self.headline = headline
        self.body = body
        self.changes = changes
    }
}

// What the commit of a merge says. A part that's nil is left to GitHub, which then makes its own.
package struct MergeMessage: Sendable, Equatable {
    package var title: String?
    // An empty one gives a commit with no description.
    package var body: String?

    package init(title: String? = nil, body: String? = nil) {
        self.title = title
        self.body = body
    }
}

// Who lets failed jobs run again.
package enum RerunLeave: Sendable, Equatable {
    // "Fix failed checks automatically" is on, and the user agreed to it in this app.
    case setting(CIConsent)
    // Re-run failed in the review window.
    case click(UserClick)
}

package enum GitHubWrite: Sendable, Equatable {
    case replyToThread(thread: NodeID, body: String)
    case resolveThread(NodeID)
    case addPRComment(pr: NodeID, body: String)
    // union: true adds the reviewers and keeps the other review requests.
    case requestReviews(pr: NodeID, users: [NodeID])
    // The body holds the files, so it goes on stdin (--input -), never in the argv.
    case createSignedCommit(SignedCommit)
    // addPullRequestReview with the event APPROVE: an approval with no text.
    case approveCommit(pr: NodeID, commit: CommitID, click: UserClick)
    // addPullRequestReview with an event, a review text and line comments, in one write: a review
    // of Claude's findings from the Review panel.
    case reviewCommit(
        pr: NodeID, commit: CommitID, event: ReviewEvent, body: String, threads: [DraftComment],
        click: UserClick)
    // REST POST that runs the failed jobs of one workflow run again. It needs the CIConsent that
    // only a consenting ReviewsState makes, or a click. GitHub answers 201 with an empty body.
    case rerunFailedJobs(RepoName, RunID, by: RerunLeave)
    // mergePullRequest with the method the user chose, and GitHub's default commit message where
    // they didn't change it. GitHub refuses it unless the PR's head is still the one the row
    // showed, so a PR that moved since isn't merged. It never deletes the branch.
    case mergePR(
        pr: NodeID, head: CommitID, method: MergeMethod, message: MergeMessage = MergeMessage(),
        click: UserClick)
    // updatePullRequestBranch: GitHub merges the newest commit of the target into the PR's branch,
    // if that still has the head that was on the screen. The same mutation can rebase, which would
    // replace commits, so its method is fixed in the text and there's no value for it here.
    case updateBranch(pr: NodeID, head: CommitID, click: UserClick)
    // Your draft PR asks for reviews from then on. Nothing here makes it a draft again.
    case readyForReview(pr: NodeID, click: UserClick)
    // Another text for a comment of yours in a conversation, and its end. OwnChanges has read the
    // comment right before.
    case editComment(NodeID, body: String, click: UserClick)
    case deleteComment(NodeID, click: UserClick)

    // The GraphQL field of the write, or nil for the one REST write.
    package var mutation: String? {
        switch self {
        case .rerunFailedJobs: nil
        case .replyToThread: "addPullRequestReviewThreadReply"
        case .resolveThread: "resolveReviewThread"
        case .addPRComment: "addComment"
        case .requestReviews: "requestReviews"
        case .createSignedCommit: "createCommitOnBranch"
        case .approveCommit: "addPullRequestReview"
        case .reviewCommit: "addPullRequestReview"
        case .mergePR: "mergePullRequest"
        case .updateBranch: "updatePullRequestBranch"
        case .readyForReview: "markPullRequestReadyForReview"
        case .editComment: "updatePullRequestReviewComment"
        case .deleteComment: "deletePullRequestReviewComment"
        }
    }

    // The argv of gh. Each write sends its JSON on stdin.
    package var arguments: [String] {
        // RepoName and RunID allow only characters that are safe in a path.
        switch self {
        case .rerunFailedJobs(let repo, let run, _):
            let path = "repos/\(repo.owner)/\(repo.name)/actions/runs/\(run.value)"
            return ["api", "--method", "POST", path + "/rerun-failed-jobs", "--input", "-"]
        default:
            return ["api", "graphql", "--input", "-"]
        }
    }

    // The JSON on the stdin of gh.
    package var input: Data { GitHubJSON.encode(body) }

    // The object that GitHub gave back for the write, with fields such as id, node_id and state:
    // the one object below the field of a GraphQL write, for example the review of an approval. nil
    // for an answer with no such object.
    package func answerNode(_ answer: Data) -> [String: JSONValue]? {
        guard let root = (try? JSONDecoder().decode(JSONValue.self, from: answer))?.object else {
            return nil
        }
        guard let mutation else { return root }
        guard let field = root["data"]?.object?[mutation]?.object,
            field.count == 1, let node = field.values.first?.object
        else { return nil }
        return node
    }

    // GitHub's time for the review that an approval or a review of a commit gave, or
    // nil when the answer has none. A Reviewed mark takes it, as this computer's clock can be off.
    package func submittedAt(_ answer: Data) -> Date? {
        answerNode(answer)?["submittedAt"]?.string.flatMap { try? Date($0, strategy: .iso8601) }
    }

    // What a body changes on GitHub, for the trial build, which may only write to one pull request
    // (TrialWrites).
    package enum Target: Sendable, Equatable {
        case pull(NodeID), thread(NodeID), comment(NodeID)
    }

    // Only for the writes that build needs, and only for a body that's one of them to the byte. The
    // rest gives nil: an approval, a request for changes, a merge, a commit on a branch, a comment
    // on the pull request itself, a request for reviews, the delete of a pending review and a
    // re-run of the checks.
    package static func target(of body: Data) -> Target? {
        guard let whole = try? JSONDecoder().decode(JSONValue.self, from: body),
            GitHubJSON.encode(whole) == body, let fields = whole.object, fields.count == 2,
            let text = fields["query"]?.string, let variables = fields["variables"]?.object
        else { return nil }
        return switch text {
        case reviewText(.comment), readyText, updateText:
            variables["pr"]?.nodeID.map(Target.pull)
        case replyText, resolveText: variables["thread"]?.nodeID.map(Target.thread)
        case editText, deleteText: variables["comment"]?.nodeID.map(Target.comment)
        default: nil
        }
    }

    // The body of a GraphQL write: the text of its one mutation and its variables.
    private static func request(_ text: String, _ variables: [String: JSONValue]) -> JSONValue {
        ["query": .string(text), "variables": .object(variables)]
    }

    // The texts the trial build knows a write by (target(of:)).
    private static let updateText = """
        mutation UpdateBranch($pr: ID!, $head: GitObjectID!) {
          updatePullRequestBranch(input: {
            pullRequestId: $pr, expectedHeadOid: $head, updateMethod: MERGE
          }) { pullRequest { id } }
        }
        """
    private static let readyText = """
        mutation ReadyForReview($pr: ID!) {
          markPullRequestReadyForReview(input: { pullRequestId: $pr }) {
            pullRequest { id isDraft }
          }
        }
        """
    private static let editText = """
        mutation EditComment($comment: ID!, $body: String!) {
          updatePullRequestReviewComment(input: {
            pullRequestReviewCommentId: $comment, body: $body
          }) { pullRequestReviewComment { id body } }
        }
        """
    private static let deleteText = """
        mutation DeleteComment($comment: ID!) {
          deletePullRequestReviewComment(input: { id: $comment }) { clientMutationId }
        }
        """
    private static let replyText = """
        mutation ReplyToThread($thread: ID!, $body: String!) {
          addPullRequestReviewThreadReply(input: {
            pullRequestReviewThreadId: $thread, body: $body
          }) { comment { id createdAt state } }
        }
        """
    private static let resolveText = """
        mutation ResolveThread($thread: ID!) {
          resolveReviewThread(input: { threadId: $thread }) { thread { id isResolved } }
        }
        """

    // The JSON body of the write.
    private var body: JSONValue {
        switch self {
        case .rerunFailedJobs:
            .object([:])
        case .mergePR(let pr, let head, let method, let message, _):
            Self.merge(pr, head: head, method: method, message: message)
        case .updateBranch(let pr, let head, _):
            Self.request(
                Self.updateText,
                ["pr": .string(pr.text), "head": .string(head.hex)]
            )
        case .readyForReview(let pr, _):
            Self.request(
                Self.readyText,
                ["pr": .string(pr.text)]
            )
        case .editComment(let comment, let body, _):
            Self.request(
                Self.editText,
                ["comment": .string(comment.text), "body": .string(body)]
            )
        // It asks for nothing back about the comment, as that's gone by then.
        case .deleteComment(let comment, _):
            Self.request(
                Self.deleteText,
                ["comment": .string(comment.text)]
            )
        case .replyToThread(let thread, let body):
            Self.request(
                Self.replyText,
                ["thread": .string(thread.text), "body": .string(body)]
            )
        case .resolveThread(let thread):
            Self.request(
                Self.resolveText,
                ["thread": .string(thread.text)]
            )
        case .addPRComment(let pr, let body):
            Self.request(
                """
                mutation CommentOnPR($subject: ID!, $body: String!) {
                  addComment(input: { subjectId: $subject, body: $body }) {
                    commentEdge { node { id createdAt } }
                  }
                }
                """,
                ["subject": .string(pr.text), "body": .string(body)]
            )
        case .requestReviews(let pr, let users):
            Self.request(
                """
                mutation RequestReviews($pr: ID!, $users: [ID!]!) {
                  requestReviews(input: { pullRequestId: $pr, userIds: $users, union: true }) {
                    pullRequest { id }
                  }
                }
                """,
                ["pr": .string(pr.text), "users": .array(users.map { .string($0.text) })]
            )
        case .createSignedCommit(let commit):
            Self.request(
                """
                mutation CommitOnBranch($input: CreateCommitOnBranchInput!) {
                  createCommitOnBranch(input: $input) { commit { oid } }
                }
                """,
                ["input": Self.signedInput(commit)]
            )
        case .approveCommit(let pr, let commit, _):
            Self.request(
                """
                mutation ApproveCommit($pr: ID!, $commit: GitObjectID!) {
                  addPullRequestReview(input: {
                    pullRequestId: $pr, commitOID: $commit, event: APPROVE
                  }) { pullRequestReview { id state submittedAt } }
                }
                """,
                ["pr": .string(pr.text), "commit": .string(commit.hex)]
            )
        case .reviewCommit(let pr, let commit, let event, let body, let threads, _):
            Self.request(
                Self.reviewText(event),
                Self.reviewVariables(pr, commit: commit, body: body, threads: threads))
        }
    }

    // A part of the message that's GitHub's own isn't in the text at all. GitHub takes a title as
    // it is and adds no number to it, so the "(#123)" has to be in there.
    private static func merge(
        _ pr: NodeID, head: CommitID, method: MergeMethod, message: MergeMessage
    ) -> JSONValue {
        var variables: [String: JSONValue] = [
            "pr": .string(pr.text), "head": .string(head.hex), "method": .string(method.rawValue),
        ]
        var (types, input) = ("", "")
        if let title = message.title {
            variables["title"] = .string(title)
            types += ", $title: String!"
            input += ", commitHeadline: $title"
        }
        if let body = message.body {
            variables["body"] = .string(body)
            types += ", $body: String!"
            input += ", commitBody: $body"
        }
        return request(
            """
            mutation MergePR(
              $pr: ID!, $head: GitObjectID!, $method: PullRequestMergeMethod!\(types)
            ) {
              mergePullRequest(input: {
                pullRequestId: $pr, expectedHeadOid: $head, mergeMethod: $method\(input)
              }) { pullRequest { id merged } }
            }
            """, variables)
    }

    // The text of a review of a commit, with its event as a literal. One text for each event.
    private static func reviewText(_ event: ReviewEvent) -> String {
        switch event {
        case .approve:
            """
            mutation ReviewApprove(
              $pr: ID!, $commit: GitObjectID!, $body: String,
              $threads: [DraftPullRequestReviewThread]
            ) {
              addPullRequestReview(input: {
                pullRequestId: $pr, commitOID: $commit, event: APPROVE, body: $body,
                threads: $threads
              }) { pullRequestReview { id state submittedAt } }
            }
            """
        case .comment:
            """
            mutation ReviewComment(
              $pr: ID!, $commit: GitObjectID!, $body: String,
              $threads: [DraftPullRequestReviewThread]
            ) {
              addPullRequestReview(input: {
                pullRequestId: $pr, commitOID: $commit, event: COMMENT, body: $body,
                threads: $threads
              }) { pullRequestReview { id state submittedAt } }
            }
            """
        case .requestChanges:
            """
            mutation ReviewChanges(
              $pr: ID!, $commit: GitObjectID!, $body: String,
              $threads: [DraftPullRequestReviewThread]
            ) {
              addPullRequestReview(input: {
                pullRequestId: $pr, commitOID: $commit, event: REQUEST_CHANGES, body: $body,
                threads: $threads
              }) { pullRequestReview { id state submittedAt } }
            }
            """
        }
    }

    // The variables of a review of a commit. A blank review text and an empty list of line
    // comments are left out. A range comment gives its first line on the side of the comment.
    private static func reviewVariables(
        _ pr: NodeID, commit: CommitID, body: String, threads: [DraftComment]
    ) -> [String: JSONValue] {
        var variables: [String: JSONValue] = ["pr": .string(pr.text), "commit": .string(commit.hex)]
        if !body.trimmed().isEmpty { variables["body"] = .string(body) }
        if !threads.isEmpty {
            variables["threads"] = .array(
                threads.map { thread in
                    var fields: [String: JSONValue] = [
                        "path": .string(thread.path), "line": .int(thread.line),
                        "side": .string(thread.side.rawValue), "body": .string(thread.body),
                    ]
                    if let start = thread.startLine {
                        fields["startLine"] = .int(start)
                        fields["startSide"] = .string(thread.side.rawValue)
                    }
                    return .object(fields)
                })
        }
        return variables
    }

    // The CreateCommitOnBranchInput of a signed commit. Each file goes as base64. A headline
    // with no body sends no body.
    private static func signedInput(_ commit: SignedCommit) -> JSONValue {
        var message: [String: JSONValue] = ["headline": .string(commit.headline)]
        if !commit.body.isEmpty { message["body"] = .string(commit.body) }
        var additions: [JSONValue] = []
        var deletions: [JSONValue] = []
        for change in commit.changes {
            if let contents = change.contents {
                let encoded = contents.base64EncodedString()
                additions.append(["path": .string(change.path), "contents": .string(encoded)])
            } else {
                deletions.append(["path": .string(change.path)])
            }
        }
        return [
            "branch": [
                "repositoryNameWithOwner": .string(commit.repo.description),
                "branchName": .string(commit.branch.text),
            ],
            "expectedHeadOid": .string(commit.expectedHead.hex),
            "fileChanges": ["additions": .array(additions), "deletions": .array(deletions)],
            "message": .object(message),
        ]
    }
}
