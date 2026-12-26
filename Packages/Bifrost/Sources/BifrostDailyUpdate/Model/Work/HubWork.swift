import BifrostFoundation
import Foundation

// What GitHub says about the user's work in the repositories they picked: their pull requests, the
// reviews they gave, and which release holds a merge.

package struct HubPR: Sendable, Equatable {
    package enum State: String, Sendable {
        case open = "OPEN", merged = "MERGED", closed = "CLOSED"
    }

    package struct Review: Sendable, Equatable {
        package var approves: Bool
        // The commit it was given on, or nil when that commit is gone.
        package var commit: String?
        package var at: Date?
    }

    // An issue that the pull request closes.
    package struct Issue: Sendable, Equatable {
        package var key: String
        package var number: Int
        package var title: String
        package var url: String
    }

    package var repo: String
    package var number: Int
    package var title: String
    package var url: String
    package var body: String
    package var state: State
    package var isDraft: Bool
    package var created: Date?
    package var merged: Date?
    package var branch: String
    package var head: String
    package var mergeCommit: String?
    package var milestone: WorkMilestone?
    package var issues: [Issue]
    // The last word of each other person who approved it or asked for changes.
    package var reviews: [Review]
    package var commits: [String]
    // Somebody else has a commit in it.
    package var isShared: Bool

    package var key: String { "pr:\(repo)#\(number)" }
    package var link: PieceLink { PieceLink(label: "PR #\(number)", url: url) }
}

// Somebody else's pull request that the user reviewed.
package struct GivenReview: Sendable, Equatable {
    package var repo: String
    package var number: Int
    package var title: String
    package var url: String
    // approved, changes_requested or commented.
    package var verdict: String
    package var at: Date
}

package struct HubRelease: Sendable, Equatable {
    package var tag: String
    package var name: String
    package var at: Date

    // What the tag is called besides its version: "web" for web-v2.1, and nothing for v2.1 or 2.1.
    var line: String {
        let head = tag.lowercased().prefix { !$0.isNumber }
        return String(head.reversed().drop { "-_@/. v".contains($0) }.reversed())
    }
}

package struct HubWork: Sendable, Equatable {
    package var login: String
    package var prs: [HubPR]
    package var given: [GivenReview]
    // The published releases of each repository, newest first. A repository that GitHub didn't
    // answer for isn't in it, so nothing's said about its releases.
    package var releases: [String: [HubRelease]]
    // True when there were more pull requests or reviews than Bifrost reads.
    package var isCut: Bool
    // The repositories that GitHub didn't answer for: they're gone, or the login can't see them.
    package var missing: [String] = []
    // Whether a release holds a merge, by the commit of the merge.
    package var released: [String: Fact] = [:]
}

package enum HubQuery {
    static let most = 50
    static let mostGiven = 20

    // One read for everything but the releases' contents. The names go in as variables. The newest
    // come first, so what's cut off is the oldest.
    static func body(repos: [String], since: Date) -> Data {
        var variables: [String: JSONValue] = [:]
        let scope = repos.map { "repo:\($0)" }.joined(separator: " ")
        let time = MergedPRs.isoSeconds(since)
        let which = "updated:>=\(time) sort:updated-desc \(scope)"
        variables["mine"] = .string("is:pr author:@me \(which)")
        variables["given"] = .string("is:pr reviewed-by:@me -author:@me \(which)")
        var parts: [String] = []
        var names = ["$mine: String!", "$given: String!"]
        for (index, repo) in repos.enumerated() {
            let halves = repo.split(separator: "/").map(String.init)
            guard halves.count == 2 else { continue }
            variables["o\(index)"] = .string(halves[0])
            variables["n\(index)"] = .string(halves[1])
            names += ["$o\(index): String!", "$n\(index): String!"]
            parts.append(
                """
                r\(index): repository(owner: $o\(index), name: $n\(index)) { nameWithOwner \
                releases(first: 10, orderBy: {field: CREATED_AT, direction: DESC}) { nodes { \
                tagName name publishedAt isDraft isPrerelease } } }
                """)
        }
        let query = """
            query(\(names.joined(separator: ", "))) { viewer { login } \
            mine: search(type: ISSUE, query: $mine, first: \(most)) { issueCount nodes { \
            ... on PullRequest { number title url body state isDraft createdAt mergedAt \
            headRefName headRefOid repository { nameWithOwner } mergeCommit { oid } \
            milestone { title description openIssueCount closedIssueCount \
            pullRequests(states: OPEN) { totalCount } } \
            closingIssuesReferences(first: 5) { nodes { number title url \
            repository { nameWithOwner } } } \
            latestOpinionatedReviews(first: 20) { nodes { state submittedAt \
            author { login __typename } commit { oid } } } \
            commits(first: 100) { nodes { commit { oid authors(first: 5) { nodes { email \
            user { login } } } } } } } } } \
            given: search(type: ISSUE, query: $given, first: \(mostGiven)) { issueCount nodes { \
            ... on PullRequest { number title url repository { nameWithOwner } \
            viewerLatestReview { state submittedAt } } } } \
            \(parts.joined(separator: " ")) }
            """
        let request: JSONValue = .object([
            "query": .string(query), "variables": .object(variables),
        ])
        return (try? JSONEncoder().encode(request)) ?? Data()
    }

    // The answer, or nil when it isn't one. GitHub can answer for some repositories and not for
    // others, and gh then ends with an error although the rest is there. repos has the names of
    // the remotes, and what comes back goes by those.
    static func parse(_ answer: String, repos: [String]) -> HubWork? {
        guard let data = data(of: answer),
            let login = data["viewer"]?.object?["login"]?.string,
            let mine = data["mine"]?.object, let nodes = mine["nodes"]?.array
        else { return nil }
        let now = names(data, repos: repos)
        let picked = Dictionary(
            repos.map { ((now[$0] ?? $0).lowercased(), $0) },
            uniquingKeysWith: { first, _ in first })
        let given = nodesOf(data["given"]).compactMap { review($0, picked: picked) }
        var releases: [String: [HubRelease]] = [:]
        for (index, repo) in repos.enumerated() {
            guard let list = data["r\(index)"]?.object?["releases"]?.object?["nodes"]?.array
            else { continue }
            releases[repo] = list.compactMap(release).sorted { $0.at > $1.at }
        }
        return HubWork(
            login: login,
            prs: nodes.compactMap { pullRequest($0, login: login, picked: picked) }, given: given,
            releases: releases,
            isCut: count(mine) > most || count(data["given"]?.object ?? [:]) > mostGiven,
            missing: repos.filter { now[$0] == nil })
    }

    // The names that the repositories have now, for a remote with the name from before a rename.
    // GitHub still finds the repository by that one, and a search doesn't.
    static func newNames(_ answer: String, repos: [String]) -> [String]? {
        guard let data = data(of: answer) else { return nil }
        let now = names(data, repos: repos)
        let names = repos.map { now[$0] ?? $0 }
        return names.map { $0.lowercased() } == repos.map { $0.lowercased() } ? nil : names
    }

    private static func data(of answer: String) -> [String: JSONValue]? {
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(answer.utf8))
        return value?.object?["data"]?.object
    }

    private static func names(_ data: [String: JSONValue], repos: [String]) -> [String: String] {
        var names: [String: String] = [:]
        for (index, repo) in repos.enumerated() {
            names[repo] = data["r\(index)"]?.object?["nameWithOwner"]?.string
        }
        return names
    }

    private static func count(_ search: [String: JSONValue]) -> Int {
        search["issueCount"]?.wholeNumber ?? 0
    }

    private static func nodesOf(_ value: JSONValue?) -> [JSONValue] {
        value?.object?["nodes"]?.array ?? []
    }

    // The name as the settings have it, or nil for a repository that isn't picked. The search
    // already asks for the picked ones only.
    private static func repo(_ fields: [String: JSONValue], picked: [String: String]) -> String? {
        fields["repository"]?.object?["nameWithOwner"]?.string.flatMap { picked[$0.lowercased()] }
    }

    private static func pullRequest(
        _ value: JSONValue, login: String, picked: [String: String]
    ) -> HubPR? {
        guard let fields = value.object, let repo = repo(fields, picked: picked),
            let number = fields["number"]?.wholeNumber, let title = fields["title"]?.string,
            let url = fields["url"]?.string, url.hasPrefix("https://"),
            let state = fields["state"]?.string.flatMap(HubPR.State.init(rawValue:)),
            let branch = fields["headRefName"]?.string, let head = fields["headRefOid"]?.string
        else { return nil }
        let reviews = nodesOf(fields["latestOpinionatedReviews"]).compactMap {
            item -> HubPR.Review? in
            guard let review = item.object, let verdict = review["state"]?.string,
                verdict == "APPROVED" || verdict == "CHANGES_REQUESTED"
            else { return nil }
            // Only another person's review counts. A deleted account was one as well.
            let author = review["author"]?.object
            if author?["login"]?.string == login || author?["__typename"]?.string == "Bot" {
                return nil
            }
            return HubPR.Review(
                approves: verdict == "APPROVED",
                commit: review["commit"]?.object?["oid"]?.string, at: date(review["submittedAt"]))
        }
        let commits = nodesOf(fields["commits"]).compactMap { $0.object?["commit"]?.object }
        let authors = commits.flatMap { nodesOf($0["authors"]) }.compactMap(\.object)
        let shared = authors.contains { author in
            guard GitWork.isPerson(author["email"]?.string?.lowercased() ?? "") else {
                return false
            }
            // A commit with an address that no account has could be the user's own.
            guard let name = author["user"]?.object?["login"]?.string else { return false }
            return name != login && !name.hasSuffix("[bot]")
        }
        let issues = nodesOf(fields["closingIssuesReferences"]).compactMap {
            item -> HubPR.Issue? in
            guard let issue = item.object, let number = issue["number"]?.wholeNumber,
                let title = issue["title"]?.string, let url = issue["url"]?.string,
                url.hasPrefix("https://"),
                let home = issue["repository"]?.object?["nameWithOwner"]?.string
            else { return nil }
            return HubPR.Issue(
                key: "issue:\(home)#\(number)", number: number, title: title, url: url)
        }
        var milestone: WorkMilestone?
        if let fields = fields["milestone"]?.object, let name = Scrub.note(fields["title"]?.string)
        {
            milestone = WorkMilestone(
                name: name, why: Scrub.note(fields["description"]?.string, max: 200),
                progress: progress(fields))
        }
        return HubPR(
            repo: repo, number: number, title: title, url: url,
            body: fields["body"]?.string ?? "", state: state,
            isDraft: fields["isDraft"] == .bool(true), created: date(fields["createdAt"]),
            merged: date(fields["mergedAt"]), branch: branch, head: head,
            mergeCommit: fields["mergeCommit"]?.object?["oid"]?.string, milestone: milestone,
            issues: issues, reviews: reviews, commits: commits.compactMap { $0["oid"]?.string },
            isShared: shared)
    }

    // How much of a milestone is closed. An open pull request is something left as well, whatever
    // its issues say. Nothing when it has no issues, as that says nothing about the outcome.
    private static func progress(_ milestone: [String: JSONValue]) -> WorkProgress? {
        guard let open = milestone["openIssueCount"]?.wholeNumber,
            let closed = milestone["closedIssueCount"]?.wholeNumber, open >= 0, closed > 0,
            let pulls = milestone["pullRequests"]?.object?["totalCount"]?.wholeNumber, pulls >= 0
        else { return nil }
        let left = open + pulls
        return WorkProgress(done: closed, total: closed + left, left: left == 0 ? [] : nil)
    }

    private static func review(_ value: JSONValue, picked: [String: String]) -> GivenReview? {
        guard let fields = value.object, let repo = repo(fields, picked: picked),
            let number = fields["number"]?.wholeNumber, let title = fields["title"]?.string,
            let url = fields["url"]?.string, url.hasPrefix("https://"),
            let review = fields["viewerLatestReview"]?.object,
            let at = date(review["submittedAt"])
        else { return nil }
        let verdict: String
        switch review["state"]?.string {
        case "APPROVED": verdict = "approved"
        case "CHANGES_REQUESTED": verdict = "changes_requested"
        case "COMMENTED": verdict = "commented"
        default: return nil
        }
        return GivenReview(
            repo: repo, number: number, title: title, url: url, verdict: verdict, at: at)
    }

    private static func release(_ value: JSONValue) -> HubRelease? {
        guard let fields = value.object, let tag = fields["tagName"]?.string, !tag.isEmpty,
            fields["isDraft"] == .bool(false), fields["isPrerelease"] == .bool(false),
            let at = date(fields["publishedAt"])
        else { return nil }
        let name = fields["name"]?.string.map { $0.trimmed() } ?? ""
        return HubRelease(tag: tag, name: name.isEmpty ? tag : name, at: at)
    }

    private static func date(_ value: JSONValue?) -> Date? {
        value?.string.flatMap(InputTime.date)
    }
}

extension HubPR {
    // Reviewed means that somebody else approved the version that's there now. An approval of an
    // older one doesn't count, and neither does one next to a request for changes.
    var reviewed: Fact {
        let source = "PR #\(number)"
        if reviews.contains(where: { !$0.approves }) { return Fact(.no, source) }
        let approvals = reviews.filter(\.approves)
        if let current = approvals.first(where: { $0.commit == head }) {
            return Fact(.yes, source, at: current.at)
        }
        // GitHub no longer has the commit, so nobody can tell which version it was.
        if approvals.contains(where: { $0.commit == nil }) { return Fact(.unknown, source) }
        return Fact(.no, source)
    }

    var changedSinceApproval: Bool {
        state == .open && reviewed.state == .no && reviews.contains(where: \.approves)
            && !reviews.contains { !$0.approves }
    }

    var mergedFact: Fact {
        Fact(state == .merged ? .yes : .no, "PR #\(number)", at: merged)
    }

    var inReviewFact: Fact {
        Fact(state == .open && !isDraft ? .yes : .no, "PR #\(number)", at: created)
    }
}
