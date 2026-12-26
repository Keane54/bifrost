// The reads of a submission that no other part of Bifrost has (docs/behaviour/reviews.md, "A
// submission"): one conversation with all that's newest in it, the newest commit of the branch a PR
// is for, and who's been asked to review it or still can be. Each is a GitHubQuery with its values
// in variables, never in the text.
import BifrostFoundation
import Foundation

// A conversation as GitHub has it now.
package struct ConversationRead: Sendable, Equatable {
    package var thread: PRThread
    package var now: ConversationNow
}

// The people of a PR by their IDs, right before some of them are asked for another review.
package struct AskedNow: Sendable, Equatable {
    // Whom GitHub lists as asked already.
    package var requested: Set<NodeID> = []
    // Whose latest decision still lets them be asked (ReviewerRules.canLookAgain).
    package var canBeAsked: Set<NodeID> = []
}

@MainActor
package enum SubmissionQueries {
    package static let conversationName = "submissionConversation"
    package static let tipName = "submissionTarget"
    package static let requestedName = "submissionRequested"

    // GitHub gives the newest 100 comments at most. In a longer conversation Bifrost can't tell
    // whether an old one was edited, so it sends nothing there.
    static let conversationText = """
        query SubmissionConversation($id: ID!) {
          node(id: $id) {
            ... on PullRequestReviewThread {
              id isResolved
              comments(last: 100) {
                totalCount
                nodes {
                  id databaseId author { login __typename } authorAssociation
                  body createdAt lastEditedAt url state
                }
              }
            }
          }
        }
        """

    // baseRefOid is only what the target was at the PR's last change, so this asks the branch.
    static let tipText = """
        query SubmissionTarget($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) { baseRef { target { oid } } }
          }
        }
        """

    static let requestedText = """
        query SubmissionRequested($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              reviewRequests(first: 100) {
                totalCount
                nodes { requestedReviewer { __typename ... on User { id } } }
              }
              latestOpinionatedReviews(first: 100) {
                totalCount
                nodes { state author { __typename ... on User { id } } }
              }
            }
          }
        }
        """

    // The conversation, or nil when it's gone.
    package static func conversation(
        _ id: NodeID, on github: GitHubClient
    ) async throws(GitHubError) -> ConversationRead? {
        let query = GitHubQuery(
            name: conversationName, text: conversationText, variables: ["id": .string(id.text)])
        let data = try await github.read(query)
        guard let answer = try? JSONDecoder().decode(ConversationWire.self, from: data) else {
            throw .badAnswer
        }
        guard let node = answer.data.node else {
            // Only this error says it isn't there. With any other one GitHub just didn't say.
            guard answer.errors?.allSatisfy({ $0.type == "NOT_FOUND" }) ?? true else {
                throw .badAnswer
            }
            return nil
        }
        let comments = node.comments.nodes.compactMap(\.comment)
        guard node.id == id.text, comments.count == node.comments.nodes.count else {
            throw .badAnswer
        }
        let isWhole = comments.count == node.comments.totalCount
        var thread = PRThread(
            id: id, resolved: node.isResolved, path: "", line: nil, comments: comments)
        thread.commentsCut = !isWhole
        let shown = zip(comments, node.comments.nodes).map { comment, wire in
            ConversationNow.Comment(
                id: comment.id.text, author: comment.author.login, text: comment.body,
                isVisible: wire.state.map { $0 != "PENDING" })
        }
        return ConversationRead(
            thread: thread,
            now: ConversationNow(isResolved: node.isResolved, comments: shown, isWhole: isWhole))
    }

    // The newest commit of the target, or nil when GitHub doesn't give one.
    package static func tip(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> CommitID? {
        let pull = try await pull(pr, tipName, tipText, on: github)
        return pull["baseRef"]?.object?["target"]?.object?["oid"]?.string.flatMap(CommitID.init)
    }

    // Who's asked for a review and who still can be, or nil when GitHub didn't give all of them. A
    // team counts as read, but it says nothing about anyone in it.
    package static func asked(
        _ pr: PRKey, on github: GitHubClient
    ) async throws(GitHubError) -> AskedNow? {
        let pull = try await pull(pr, requestedName, requestedText, on: github)
        guard let requests = whole(pull["reviewRequests"]),
            let decisions = whole(pull["latestOpinionatedReviews"])
        else { return nil }
        var people = AskedNow()
        for node in requests {
            guard let reviewer = node.object?["requestedReviewer"]?.object,
                let type = reviewer["__typename"]?.string
            else { return nil }
            if type != "User" { continue }
            guard let id = reviewer["id"]?.nodeID else { return nil }
            people.requested.insert(id)
        }
        for node in decisions {
            guard let state = node.object?["state"]?.string else { return nil }
            // A bot or a deleted account has no ID here, and nobody asks those.
            guard let id = node.object?["author"]?.object?["id"]?.nodeID,
                ReviewState(rawValue: state).map(ReviewerRules.canLookAgain) == true
            else { continue }
            people.canBeAsked.insert(id)
        }
        return people
    }

    private static func whole(_ list: JSONValue?) -> [JSONValue]? {
        guard let nodes = list?.object?["nodes"]?.array,
            list?.object?["totalCount"]?.wholeNumber == nodes.count
        else { return nil }
        return nodes
    }

    private static func pull(
        _ pr: PRKey, _ name: String, _ text: String, on github: GitHubClient
    ) async throws(GitHubError) -> [String: JSONValue] {
        let query = GitHubQuery(
            name: name, text: text,
            variables: [
                "owner": .string(pr.repo.owner), "repo": .string(pr.repo.name),
                "number": .int(pr.number),
            ])
        let answer = try? JSONDecoder().decode(JSONValue.self, from: await github.read(query))
        let pull = answer?.object?["data"]?.object?["repository"]?.object?["pullRequest"]
        guard let pull = pull?.object else { throw .badAnswer }
        return pull
    }
}

// The JSON of a conversation. An answer that lacks one of these, or a comment without its time,
// doesn't read at all, as a guess could take a new comment for an old one.
private struct ConversationWire: Decodable {
    struct Body: Decodable { var node: Node? }
    struct Node: Decodable {
        var id: String
        var isResolved: Bool
        var comments: Comments
    }
    struct Comments: Decodable {
        var totalCount: Int
        var nodes: [Comment]
    }
    struct Comment: Decodable {
        var comment: PRComment?
        var state: String?

        init(from decoder: any Decoder) throws {
            let made = try CommentWire(from: decoder).comment
            comment = made?.createdAt == PullRequestWire.never ? nil : made
            state = try decoder.container(keyedBy: AnyKey.self).lenient("state")
        }
    }
    struct Problem: Decodable { var type: String? }
    var data: Body
    var errors: [Problem]?
}
