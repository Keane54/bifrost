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

    // What GitHub says about each conversation. One that's gone, or an ID of something else, has no
    // entry.
    package static func resolved(_ ids: [NodeID], client: GitHubClient) async throws(GitHubError)
        -> [NodeID: Bool]
    {
        let query = GitHubQuery(
            name: name, text: text,
            variables: ["ids": .strings(ids.prefix(limit).map(\.text))])
        let read = try await client.read(query)
        let answer = try? JSONDecoder().decode(JSONValue.self, from: read)
        guard let nodes = answer?.object?["data"]?.object?["nodes"]?.array else { throw .badAnswer }
        var resolved: [NodeID: Bool] = [:]
        for node in nodes {
            guard let id = node.object?["id"]?.string.flatMap(NodeID.init),
                case .bool(let isResolved)? = node.object?["isResolved"]
            else { continue }
            resolved[id] = isResolved
        }
        return resolved
    }
}
