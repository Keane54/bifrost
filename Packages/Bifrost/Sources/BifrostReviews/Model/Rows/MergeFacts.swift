// What the sheet of Merge in the review window says (docs/behaviour/review-window.md, "Merging").
// All of it is GitHub's own answer from when the sheet opened, and none of it decides the write.
import BifrostFoundation
import Foundation

package struct MergeFacts: Sendable, Equatable {
    // Its methods are only the ones that the rules of the target leave (allowed(by:)).
    package var fresh: FreshMerge
    package var branch: String
    package var commits: Int
    package var approvers: [String]
    // The open conversations, and whether there can be more than these.
    package var open: Int
    package var hasMoreOpen: Bool

    package init(
        fresh: FreshMerge, branch: String, commits: Int, approvers: [String] = [], open: Int = 0,
        hasMoreOpen: Bool = false
    ) {
        self.fresh = fresh
        self.branch = branch
        self.commits = commits
        self.approvers = approvers
        self.open = open
        self.hasMoreOpen = hasMoreOpen
    }

    // An answer that lacks something is a bad one, as the sheet would leave it out without a word.
    package static func decode(_ data: Data) -> Result<MergeFacts, GitHubError> {
        FreshMerge.decode(data).flatMap { fresh in
            ReviewAnswer.pullRequest(data).flatMap { node in
                guard let branch = node["headRefName"]?.string,
                    let commits = node["commits"]?.object?["totalCount"]?.wholeNumber,
                    node["approvals"]?.object?["nodes"]?.array != nil,
                    let talks = node["reviewThreads"]?.object, talks["nodes"]?.array != nil,
                    case .bool(let hasMore)? = talks["pageInfo"]?.object?["hasNextPage"],
                    let base = node["baseRef"], let allowed = allowed(by: base)
                else { return .failure(.badAnswer) }
                var fresh = fresh
                fresh.allowed.removeAll { !allowed.contains($0) }
                return .success(
                    MergeFacts(
                        fresh: fresh, branch: branch, commits: commits,
                        approvers: node["approvals"].nodes.compactMap { review in
                            guard review["state"]?.string == "APPROVED" else { return nil }
                            return review["author"]?.object?["login"]?.string ?? "ghost"
                        },
                        open: node["reviewThreads"].nodes.count {
                            $0["isResolved"] == .bool(false)
                        }, hasMoreOpen: hasMore))
            }
        }
    }

    // The methods that the rules of the target branch leave, or nil when they can't be read. A
    // ruleset can name the ones it takes, and with several each has to. A linear history takes no
    // merge commit, whether a ruleset or the branch protection asks for it. The repository's own
    // settings don't know about any of this.
    private static func allowed(by base: JSONValue) -> Set<MergeMethod>? {
        var allowed = Set(MergeMethod.allCases)
        // The branch is gone.
        if base == .null { return allowed }
        guard let base = base.object, let protection = base["refUpdateRule"],
            let rules = base["rules"], rules == .null || rules.object?["nodes"]?.array != nil
        else { return nil }
        if protection.object?["requiresLinearHistory"] == .bool(true) { allowed.remove(.merge) }
        for rule in base["rules"].nodes {
            if rule["type"]?.string == "REQUIRED_LINEAR_HISTORY" { allowed.remove(.merge) }
            // Only the rule about pull requests has it, and null says it takes them all.
            if let named = rule["parameters"]?.object?["allowedMergeMethods"]?.array {
                allowed.formIntersection(
                    named.compactMap { $0.string.flatMap(MergeMethod.init(rawValue:)) })
            }
        }
        return allowed
    }

    // What each method's commit would say. A title that's missing or empty is left out, and so is a
    // missing description, so nobody is told something GitHub didn't say. An empty description is
    // one of the choices a repository has.
    static func messages(_ data: Data) -> Result<[MergeMethod: MergeMessage], GitHubError> {
        ReviewAnswer.pullRequest(data).map { node in
            var messages: [MergeMethod: MergeMessage] = [:]
            for (method, name) in [(MergeMethod.merge, "merge"), (.squash, "squash")] {
                let title = cleanText(node["\(name)Title"]?.string ?? "").trimmed()
                let body = node["\(name)Body"]?.string.map {
                    cleanText(withoutControlCharacters($0), lines: true)
                }
                messages[method] = MergeMessage(title: title.isEmpty ? nil : title, body: body)
            }
            return messages
        }
    }
}

// What became of a merge that got as far as GitHub.
package enum MergeResult: Sendable, Equatable {
    case merged(base: String)
    // GitHub refused it, or couldn't be asked before anything went. It says nothing about the
    // commits that came after head.
    case failed(GitHubError, head: CommitID)
    // GitHub's newest answer or work of Bifrost's own held it back, so nothing went.
    case refused(MergeRefusal, head: CommitID)
    // GitHub may have done it. The next look at GitHub says.
    case notConfirmed
    // It was in doubt, and the pull request isn't merged.
    case notThere

    // Where it was merged into, or nil when it wasn't.
    package var base: String? {
        if case .merged(let base) = self { base } else { nil }
    }

    // The commit it's about, for one that surely didn't go.
    package var refusedHead: CommitID? {
        switch self {
        case .failed(_, let head), .refused(_, let head): head
        case .merged, .notConfirmed, .notThere: nil
        }
    }

    package var message: String {
        switch self {
        case .merged(let base): "Merged into \(withoutHiddenCharacters(base))"
        case .failed(let error, _): error.message
        case .refused(let refusal, _): refusal.message
        case .notConfirmed: "Merge not confirmed"
        case .notThere: "Still not merged"
        }
    }
}
