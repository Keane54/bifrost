// What may still be to come for a commit that GitHub says has passed (docs/behaviour/reviews.md,
// "Approve"). GitHub's combined result only counts the checks that are there. A job that waits for
// another one isn't there yet, and neither is a required check that nobody has reported. The fresh
// read before an approval asks for both, and an answer Bifrost can't read is never taken for
// nothing to come.
import BifrostFoundation
import Foundation

package enum PendingChecks: Sendable, Equatable {
    case none
    // GitHub Actions hasn't finished its work on the commit.
    case running
    // The base branch asks for these checks, and nobody has reported them.
    case notReported([String])
    // The answer doesn't say, or says it in a way Bifrost can't read.
    case unread

    // The fields of the PR this reads. Another app can open a suite on every commit and never use
    // it, so only a suite of GitHub Actions says that something is still to come. The required
    // checks come from the branch protection, in the form everybody can read, and from the
    // rulesets. In one of GitHub's stacks the rules are those of the branch the whole stack is for,
    // and baseRef is only the branch right below.
    static let fields = """
        suites: commits(last: 1) {
          nodes {
            commit {
              oid
              checkSuites(first: 100) {
                pageInfo { hasNextPage }
                nodes { status app { slug } }
              }
            }
          }
        }
        stack { baseRefName }
        baseRef {
          refUpdateRule { requiredStatusCheckContexts }
          rules(first: 100) {
            pageInfo { hasNextPage }
            nodes {
              parameters {
                ... on RequiredStatusChecksParameters { requiredStatusChecks { context } }
              }
            }
          }
        }
        """

    // The statuses GitHub has for a suite that isn't done.
    private static let going: Set<String> = [
        "REQUESTED", "QUEUED", "IN_PROGRESS", "WAITING", "PENDING",
    ]

    // What's to come on the head, from the fields of the PR and the checks of the same read.
    init(_ pull: [String: JSONValue], head: CommitID, checks: HeadChecks) {
        guard let commit = pull["suites"].nodes.first?["commit"]?.object,
            commit["oid"]?.string == head.hex, let suites = commit["checkSuites"]?.page,
            let required = Self.required(pull["baseRef"])
        else {
            self = .unread
            return
        }
        var unread = !Self.asksItsOwnBase(pull)
        for suite in suites {
            let status = suite.object?["status"]?.string ?? ""
            if status == "COMPLETED" { continue }
            switch suite.object?["app"]?.object?["slug"]?.string {
            case "github-actions" where Self.going.contains(status):
                self = .running
                return
            case "github-actions", nil: unread = true
            case .some: break
            }
        }
        let reported = Set(checks.checks.map(\.name))
        let missing = required.filter { !reported.contains($0) }
        if unread || (!missing.isEmpty && checks.cut) {
            self = .unread
        } else {
            self = missing.isEmpty ? .none : .notReported(missing)
        }
    }

    // True when the rules of baseRef are the ones that count: the PR isn't in a stack, or the stack
    // is for that same branch.
    private static func asksItsOwnBase(_ pull: [String: JSONValue]) -> Bool {
        guard let stack = pull["stack"] else { return false }
        if stack == .null { return true }
        guard let base = stack.object?["baseRefName"]?.string else { return false }
        return base == pull["baseRefName"]?.string
    }

    // The names of the checks the base branch asks for, each one time, or nil when the answer
    // doesn't say.
    private static func required(_ base: JSONValue?) -> [String]? {
        // A null list with no error is a branch without rulesets. An error fails the whole read.
        guard let base = base?.object, let protection = base["refUpdateRule"],
            let list = base["rules"], let rules = list == .null ? [] : list.page
        else { return nil }
        var names: [String] = []
        if protection != .null {
            guard let contexts = protection.object?["requiredStatusCheckContexts"] else {
                return nil
            }
            if contexts != .null {
                guard let list = contexts.array else { return nil }
                for name in list {
                    guard let name = name.string else { return nil }
                    names.append(name)
                }
            }
        }
        for rule in rules {
            guard let rule = rule.object else { return nil }
            // Only a rule about checks has this field.
            guard let checks = rule["parameters"]?.object?["requiredStatusChecks"] else {
                continue
            }
            guard let list = checks.array else { return nil }
            for check in list {
                guard let name = check.object?["context"]?.string else { return nil }
                names.append(name)
            }
        }
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }
}

extension JSONValue {
    // The items of a list that came whole, or nil when GitHub has more or it doesn't read.
    fileprivate var page: [JSONValue]? {
        guard let fields = object, let items = fields["nodes"]?.array,
            fields["pageInfo"]?.object?["hasNextPage"] == .bool(false)
        else { return nil }
        return items
    }
}
