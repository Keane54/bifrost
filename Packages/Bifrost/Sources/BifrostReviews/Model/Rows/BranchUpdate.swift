// Update branch (docs/behaviour/reviews.md, "Updating a branch"): the PR as it's read for it, when
// it's offered and why not, and what became of a click. GitHub does the merge, and only when the
// branch still has the commit that was on the screen.
import BifrostFoundation
import BifrostSessions
import Foundation

// The PR as GitHub gives it (BranchQueries.now): for the sheet, right after its button, and again
// after the write.
package struct BranchNow: Sendable, Equatable {
    package struct Commit: Sendable, Equatable {
        package var id: CommitID
        package var parents: [CommitID]
        package var author: String?
    }

    package var id: NodeID
    package var state: PRLifecycle
    package var isOwn: Bool
    package var head: CommitID
    // The PR's branch, and the one it goes into, which can be another PR's.
    package var branch: String
    package var target: String
    // GitHub says BEHIND, so the PR can't merge until it's updated.
    package var isRequired: Bool
    // nil while GitHub hasn't worked it out.
    package var conflicts: Bool?
    package var hasQueue: Bool
    package var inStack: Bool
    // GitHub says no when the branch is up to date and when you can't update it, and doesn't say
    // which.
    package var canUpdate: Bool
    // Whose approval an update may dismiss.
    package var approvers: [String]
    // The newest commits of the PR.
    package var commits: [Commit]

    // Why Update branch isn't offered, or nil when it is.
    package var hold: UpdateHold? {
        UpdateHold.of(
            state, isOwn: isOwn, target: target, conflicts: conflicts, isBehind: isRequired,
            hasQueue: hasQueue, inStack: inStack, canUpdate: canUpdate)
    }

    // Why nothing goes after a click on a sheet that showed the PR as it was then. An approval
    // that came since wasn't named in it, and it may be dismissed too.
    package func hold(since shown: BranchNow) -> UpdateHold? {
        if state != .open { return .closed }
        if head != shown.head { return .pushed(by: headAuthor) }
        if target != shown.target { return .target(target) }
        if let hold { return hold }
        return approvers.first { !shown.approvers.contains($0) }.map(UpdateHold.approved)
    }

    // Who wrote the newest commit, or nil when GitHub doesn't list it yet or doesn't know.
    package var headAuthor: String? { commits.first { $0.id == head }?.author }

    // The merge that updated the branch from that commit, or nil. Its second parent comes from the
    // target. One that's a commit of the PR itself is the merge of some other branch.
    package func update(of old: CommitID) -> CommitID? {
        commits.first { commit in
            commit.parents.count == 2 && commit.parents[0] == old
                && !commits.contains { $0.id == commit.parents[1] }
        }?.id
    }

    // An answer that lacks something decides nothing, so nothing goes.
    package static func decode(_ data: Data) -> Result<BranchNow, GitHubError> {
        ReviewAnswer.pullRequest(data).flatMap { node in
            guard let id = node["id"]?.string.flatMap(NodeID.init),
                let state = node["state"]?.string.flatMap(PRLifecycle.init(rawValue:)),
                case .bool(let isOwn)? = node["viewerDidAuthor"],
                let head = node["headRefOid"]?.string.flatMap(CommitID.init),
                let branch = node["headRefName"]?.string, let target = node["baseRefName"]?.string,
                let mergeable = node["mergeable"]?.string,
                let status = node["mergeStateStatus"]?.string,
                case .bool(let hasQueue)? = node["isMergeQueueEnabled"], let stack = node["stack"],
                case .bool(let canUpdate)? = node["viewerCanUpdateBranch"],
                node["approvals"]?.object?["nodes"]?.array != nil
            else { return .failure(.badAnswer) }
            let conflicts =
                mergeable == "CONFLICTING" || status == MergeStatus.dirty.rawValue
                ? true : mergeable == "MERGEABLE" ? false : nil
            return .success(
                BranchNow(
                    id: id, state: state, isOwn: isOwn, head: head, branch: branch, target: target,
                    isRequired: status == MergeStatus.behind.rawValue, conflicts: conflicts,
                    hasQueue: hasQueue, inStack: stack != .null, canUpdate: canUpdate,
                    approvers: node["approvals"].nodes.compactMap { review in
                        guard review["state"]?.string == "APPROVED" else { return nil }
                        return login(review["author"]) ?? "ghost"
                    },
                    commits: node["commits"].nodes.compactMap { item in
                        guard let commit = item["commit"]?.object,
                            let id = commit["oid"]?.string.flatMap(CommitID.init)
                        else { return nil }
                        return Commit(
                            id: id,
                            parents: commit["parents"].nodes.compactMap {
                                $0["oid"]?.string.flatMap(CommitID.init)
                            }, author: login(commit["author"]?.object?["user"]))
                    }))
        }
    }

    private static func login(_ person: JSONValue?) -> String? {
        person?.object?["login"]?.string
    }
}

// The commits that an update would bring in now, for the sheet (BranchQueries.incoming). The target
// can move on before the click, so it's never a promise.
package struct IncomingCommits: Sendable, Equatable {
    package struct Commit: Sendable, Equatable {
        package var id: CommitID
        package var headline: String
        package var author: String?
    }

    package var count: Int
    // The newest of them, oldest first.
    package var commits: [Commit]

    package static func decode(_ data: Data) -> Result<IncomingCommits, GitHubError> {
        ReviewAnswer.pullRequest(data).flatMap { node in
            guard let compared = node["headRef"]?.object?["compare"]?.object,
                let count = compared["aheadBy"]?.wholeNumber
            else { return .failure(.badAnswer) }
            let commits = compared["commits"].nodes.compactMap { commit -> Commit? in
                guard let id = commit["oid"]?.string.flatMap(CommitID.init) else { return nil }
                return Commit(
                    id: id, headline: commit["messageHeadline"]?.string ?? "",
                    author: commit["author"]?.object?["name"]?.string)
            }
            return .success(IncomingCommits(count: count, commits: commits))
        }
    }
}

extension PRHead {
    // The same from what the window reads anyway. It doesn't ask about stacks, so only the sheet
    // knows of those.
    package func updateHold(isOwn: Bool) -> UpdateHold? {
        let conflicts: Bool? =
            read.mergeable == .conflicting || status == .dirty
            ? true : read.mergeable == .mergeable ? false : nil
        return UpdateHold.of(
            read.state, isOwn: isOwn, target: read.baseRef, conflicts: conflicts,
            isBehind: status == .behind, hasQueue: hasQueue ?? false, inStack: false,
            canUpdate: canUpdate)
    }
}

// Why the branch can't be updated, or why nothing went after a click.
package enum UpdateHold: Sendable, Equatable {
    // unavailable: GitHub says no and not why. notAllowed: it says the branch is behind as well,
    // so it's you who can't. notKnown: it didn't say.
    case closed, notYours, stack, unavailable, notAllowed, notKnown
    case conflicts(String)
    case queue(String)
    // GitHub hasn't worked out yet whether there are conflicts.
    case checking
    // Bifrost has work of its own on the PR.
    case busy
    // The branch has a newer commit than the one on the screen, by this author.
    case pushed(by: String?)
    // The PR goes into this branch now.
    case target(String)
    // This person approved it since.
    case approved(String)

    // The one rule for when it's offered. What GitHub hasn't worked out is no yes.
    static func of(
        _ state: PRLifecycle, isOwn: Bool, target: String, conflicts: Bool?, isBehind: Bool,
        hasQueue: Bool, inStack: Bool, canUpdate: Bool?
    ) -> UpdateHold? {
        if state != .open { return .closed }
        if !isOwn { return .notYours }
        if conflicts == true { return .conflicts(target) }
        if hasQueue { return .queue(target) }
        if inStack { return .stack }
        guard let canUpdate else { return .notKnown }
        if !canUpdate { return isBehind ? .notAllowed : .unavailable }
        return conflicts == nil ? .checking : nil
    }

    // The reason in a few words, for the menu item that can't act. nil: it only comes up after a
    // click.
    package var short: String? {
        switch self {
        case .closed: "not open"
        case .notYours: "not your pull request"
        case .stack: "in a stack"
        case .unavailable: "up to date, or not allowed"
        case .notAllowed: "not allowed"
        case .notKnown: "unknown"
        case .conflicts(let target): "conflicts with \(withoutHiddenCharacters(target))"
        case .queue(let target): "\(withoutHiddenCharacters(target)) has a merge queue"
        case .checking: "checking for conflicts"
        case .busy, .pushed, .target, .approved: nil
        }
    }

    package var message: String {
        switch self {
        case .closed: "This pull request isn't open any more."
        case .notYours: "You can only update your own pull requests here."
        case .stack: "This pull request is in a stack. Update the stack on GitHub."
        case .unavailable: "This branch is up to date, or you can't update it."
        case .notAllowed: "You can't update this branch on GitHub."
        case .notKnown: "GitHub didn't say whether this branch can be updated."
        case .conflicts(let target):
            "This branch has conflicts with \(withoutHiddenCharacters(target))."
        case .queue(let target):
            "\(withoutHiddenCharacters(target)) has a merge queue, so there's no need to update."
        case .checking: "GitHub is still checking for conflicts. Try again in a moment."
        case .busy: "Bifrost is still working on this pull request. Try again when it's done."
        case .pushed(let author?):
            "This branch has a new commit by \(author), so nothing was sent."
        case .pushed(nil): "This branch has changed, so nothing was sent."
        case .target(let target):
            "This pull request now goes into \(withoutHiddenCharacters(target)), so nothing was "
                + "sent."
        case .approved(let login):
            "\(login) has approved since, and an update may dismiss that. Nothing was sent."
        }
    }
}

// What became of a click on Update branch.
package enum UpdateResult: Sendable, Equatable {
    // The comparison of the two commits shows what came in.
    case updated(target: String, from: CommitID, to: CommitID)
    // Nothing was sent, by this version or for this reason.
    case switchedOff
    case held(UpdateHold)
    // GitHub refused it, and the branch has a newer commit by this author.
    case pushedFirst(by: String?)
    // GitHub refused it, or couldn't be asked before anything went.
    case failed(GitHubError)
    // GitHub may still do it, or has done it and doesn't show it yet.
    case notConfirmed
    // It was in doubt, and the branch hasn't changed for half a minute.
    case notThere
    // It was in doubt, and the branch has changed into something that isn't surely the update.
    case cannotTell

    package var message: String {
        switch self {
        case .updated(let target, _, _):
            "Updated with \(withoutHiddenCharacters(target))."
        case .switchedOff: "Updating is off in this version."
        case .held(let hold): hold.message
        case .pushedFirst(let author?):
            "This branch has a new commit by \(author), so it wasn't updated."
        case .pushedFirst(nil): "This branch has changed, so it wasn't updated."
        case .failed(let error): error.message
        case .notConfirmed: "Update not confirmed."
        case .notThere: "The branch still hasn't changed. You can try again."
        case .cannotTell:
            "The branch has changed, and Bifrost can't tell whether the update is in it."
        }
    }
}
