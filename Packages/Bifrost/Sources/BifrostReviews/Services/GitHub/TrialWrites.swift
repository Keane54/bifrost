// What the trial build may write (docs/behaviour/shell.md, "The trial build"). ReadOnlyRunner asks
// it about each command that isn't a read, and it only says yes to a few of Bifrost's own writes,
// and only for the one pull request the build was made for.
// - It never goes by what the rest of the app says a write is for. Right before each one it asks
//   GitHub which pull request that ID belongs to. Without a clear answer nothing goes.
// - It pushes nothing. git only ever reads.
// - Why it refuses goes in the system log, so that never names the repository.
import BifrostFoundation
import Foundation

package struct TrialWrites: Sendable {
    private static let fields = "number repository { nameWithOwner }"
    // A comment has to be yours too, as in some repositories you can change anybody's.
    static let text = """
        query TrialTarget($id: ID!) {
          node(id: $id) {
            __typename
            ... on PullRequest { \(fields) }
            ... on PullRequestReviewThread { pullRequest { \(fields) } }
            ... on PullRequestReviewComment { viewerDidAuthor pullRequest { \(fields) } }
          }
        }
        """

    private let pr: PRKey

    package init(_ pr: PRKey) { self.pr = pr }

    // Why the command can't run, for the Event log, or nil when it may. runner: what the filter
    // stands in front of, for the read this makes itself.
    func refusal(of command: Command, on runner: any CommandRunner) async -> String? {
        guard (command.executable as NSString).lastPathComponent == "gh",
            command.arguments == GitHubQuery.arguments, let input = command.input,
            let target = GitHubWrite.target(of: input)
        else { return GitHubError.readOnlyRefusal }
        let (id, type) =
            switch target {
            case .pull(let id): (id, "PullRequest")
            case .thread(let id): (id, "PullRequestReviewThread")
            case .comment(let id): (id, "PullRequestReviewComment")
            }
        var ask = command
        ask.input = GitHubQuery(
            name: "trialTarget", text: Self.text, variables: ["id": .string(id.text)]).input
        let result = await runner.run(ask)
        let answer = try? JSONDecoder().decode(JSONValue.self, from: Data(result.stdout.utf8))
        // An answer with an error in it says too little.
        guard result.succeeded, let fields = answer?.object, fields["errors"] == nil,
            let node = fields["data"]?.object?["node"]?.object,
            let pull = type == "PullRequest" ? node : node["pullRequest"]?.object,
            let number = pull["number"]?.wholeNumber,
            let repo = pull["repository"]?.object?["nameWithOwner"]?.string.flatMap(RepoName.init)
        else { return "This build couldn't tell from GitHub which pull request that was for." }
        guard node["__typename"]?.string == type, repo == pr.repo, number == pr.number else {
            return "This build only writes to one pull request, and that was for something else."
        }
        if type == "PullRequestReviewComment", node["viewerDidAuthor"] != .bool(true) {
            return "That comment isn't yours, so this build leaves it alone."
        }
        return nil
    }
}
