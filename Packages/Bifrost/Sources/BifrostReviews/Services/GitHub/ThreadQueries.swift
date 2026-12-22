// Whether single review conversations are resolved, by their IDs (docs/behaviour/reviews.md,
// "Finished on GitHub"). A poll lists only the newest conversations of a PR, so one that a question
// or a failed round still waits for can be missing from it.
import BifrostFoundation
import Foundation

package enum ThreadQueries {
    package static let name = "ReviewThreads"
    // The most IDs that GitHub takes in one call.
    static let limit = 100

    static let text = """
        query ReviewThreads($ids: [ID!]!) {
          nodes(ids: $ids) { ... on PullRequestReviewThread { id isResolved } }
        }
        """

    // What GitHub says about each conversation, and the IDs that it says are something else, such
    // as a comment. One it can't find is in neither, since that's no proof of what the ID is.
    package static func resolved(_ ids: [NodeID], client: GitHubClient) async throws(GitHubError)
        -> (resolved: [NodeID: Bool], others: Set<NodeID>)
    {
        let ids = ids.prefix(limit)
        let query = GitHubQuery(
            name: name, text: text,
            variables: ["ids": .strings(ids.map(\.text))])
        let read = try await client.read(query)
        let answer = try? JSONDecoder().decode(JSONValue.self, from: read)
        guard let nodes = answer?.object?["data"]?.object?["nodes"]?.array else { throw .badAnswer }
        var resolved: [NodeID: Bool] = [:]
        var others: Set<NodeID> = []
        // GitHub answers in the order of the IDs: null for one it can't find, and an object without
        // these fields for another type.
        for (asked, node) in zip(ids, nodes) {
            guard let fields = node.object else { continue }
            let state = fields["isResolved"]
            if case .bool(let isResolved)? = state, fields["id"]?.string == asked.text {
                resolved[asked] = isResolved
            } else if state == nil {
                others.insert(asked)
            }
        }
        return (resolved, others)
    }
}
