// The Merge button of a My PRs row (docs/behaviour/reviews.md, "Merging"): when it shows, the
// method it merges with, the methods of its arrow's menu, the fresh read of the PR after the
// confirm, the write that read allows, and the texts. The button only shows when GitHub says the
// PR can merge now, every click asks first, and the write goes only when GitHub still says so
// just before it, with the head the row showed as the expected head.
import BifrostFoundation
import BifrostSessions
import Foundation

// The Merge button of a row: the head the row shows, which the merge expects, the base branch the
// confirm names, the method of the button, and every method the repository allows, in GitHub's
// order, for the menu of its arrow.
package struct MergeOffer: Sendable, Equatable {
    package var head: CommitID
    package var base: String
    package var method: MergeMethod
    package var methods: [MergeMethod]

    package init(head: CommitID, base: String, method: MergeMethod, methods: [MergeMethod]) {
        self.head = head
        self.base = base
        self.method = method
        self.methods = methods
    }

    // True when the arrow shows: the repository allows more than one method.
    package var hasChoice: Bool { methods.count > 1 }

    // True when this offer, the row of now, still merges what the user confirmed: the same head
    // into the same base, with a method the repository still allows. A poll can come in while the
    // dialog is open, and the write has no input for the base, so this is where a retarget stops.
    package func matches(_ shown: MergeOffer, method: MergeMethod) -> Bool {
        head == shown.head && base == shown.base && methods.contains(method)
    }
}

// The PR as GitHub gives it just before a merge (MergeQueries.fresh): its node ID, its state,
// whether it's a draft, its head and base, what GitHub says about merging it now, and the methods
// its repository allows, in GitHub's order.
package struct FreshMerge: Sendable, Equatable {
    package var id: NodeID
    package var state: PRLifecycle
    package var isDraft: Bool
    package var head: CommitID
    package var base: String
    // nil for a status Bifrost doesn't know, which never merges.
    package var status: MergeStatus?
    package var allowed: [MergeMethod]

    package init(
        id: NodeID, state: PRLifecycle, isDraft: Bool, head: CommitID, base: String,
        status: MergeStatus?, allowed: [MergeMethod]
    ) {
        self.id = id
        self.state = state
        self.isDraft = isDraft
        self.head = head
        self.base = base
        self.status = status
        self.allowed = allowed
    }

    // The answer of the read. An answer with errors fails, also next to data. A PR with no ID, no
    // known state, no draft flag, no head or no base, or a repository without its three flags, is
    // a bad answer, so nothing goes.
    package static func decode(_ data: Data) -> Result<FreshMerge, GitHubError> {
        ReviewAnswer.fields(of: data).flatMap { fields in
            guard let repository = fields["repository"]?.object,
                let node = repository["pullRequest"]?.object,
                let id = node["id"]?.string.flatMap(NodeID.init),
                let state = node["state"]?.string.flatMap(PRLifecycle.init(rawValue:)),
                case .bool(let isDraft)? = node["isDraft"],
                let head = node["headRefOid"]?.string.flatMap(CommitID.init),
                let base = node["baseRefName"]?.string
            else { return .failure(.badAnswer) }
            var allowed: [MergeMethod] = []
            for (method, field) in Self.flags {
                guard case .bool(let flag)? = repository[field] else { return .failure(.badAnswer) }
                if flag { allowed.append(method) }
            }
            return .success(
                FreshMerge(
                    id: id, state: state, isDraft: isDraft, head: head, base: base,
                    status: node["mergeStateStatus"]?.string.flatMap(MergeStatus.init(rawValue:)),
                    allowed: allowed))
        }
    }

    // The repository's flag of each method, in GitHub's order.
    private static let flags: [(MergeMethod, String)] = [
        (.merge, "mergeCommitAllowed"), (.squash, "squashMergeAllowed"),
        (.rebase, "rebaseMergeAllowed"),
    ]
}

package enum MergeRule {
    // The Merge button of a PR of the user, or nil (user decision, 2026-12-09). It shows only when
    // GitHub says the PR can merge now (CLEAN: approved under the branch rules, the required
    // checks passed and no conflicts) and the PR isn't a draft. Every status short of CLEAN stays
    // Waiting, HAS_HOOKS too. The poll must also have given the head, the base and the merge
    // settings, with at least one allowed method. The button takes the viewer's default while the
    // repository allows it, else the first allowed method in GitHub's order, as GitHub's own
    // button does. MyPRRules.claude asks only after every other state, so each of them wins.
    package static func offer(_ pr: PullRequest) -> MergeOffer? {
        guard pr.mergeStatus == .clean, !pr.isDraft, let head = CommitID(pr.headSHA),
            !pr.baseRef.isEmpty, let settings = pr.mergeSettings,
            let first = settings.allowed.first
        else { return nil }
        let method =
            settings.allowed.contains(settings.viewerDefault) ? settings.viewerDefault : first
        return MergeOffer(head: head, base: pr.baseRef, method: method, methods: settings.allowed)
    }

    // The merge the user confirmed, or nil when GitHub's answer just now doesn't still show it:
    // the PR open, not a draft and CLEAN, on the head and base the dialog named, with the method
    // the row offered and the repository still allows. The poll can be minutes old, and a viewer
    // who may bypass the branch rules would otherwise merge a PR that a reviewer blocked since. The
    // write takes the ID GitHub just gave and the head the row showed.
    package static func write(
        _ fresh: FreshMerge, confirmed offer: MergeOffer, method: MergeMethod, click: UserClick
    ) -> GitHubWrite? {
        guard fresh.state == .open, !fresh.isDraft, fresh.status == .clean,
            fresh.head == offer.head, fresh.base == offer.base, offer.methods.contains(method),
            fresh.allowed.contains(method)
        else { return nil }
        return .mergePR(pr: fresh.id, head: offer.head, method: method, click: click)
    }

    // True when the state holds work of Bifrost's own on the PR: a round, a queued round, or
    // writes that run or wait in an outbox (a round's, an Apply's or an own request's). The row
    // shows no Merge button then, and a merge confirmed before it started sends nothing. Work that
    // runs outside the state, such as an Apply before its outbox or a round's last steps, is
    // ReviewRounds.isBusy.
    package static func ownWorkWaits(_ pr: PRKey, in state: ReviewsState) -> Bool {
        if state.queue.contains(where: { $0.pr == pr }) { return true }
        guard let prState = state.prs[pr] else { return false }
        return prState.round != nil || prState.outbox != nil
    }
}

// Why Bifrost didn't merge, for the error line of the panel.
package enum MergeRefusal: Error, Sendable, Equatable {
    // The row doesn't offer this merge any more (a poll during the dialog showed a new head, a new
    // base or another state), GitHub's fresh read doesn't show it either, Bifrost works on the PR,
    // the method isn't allowed, a merge of the PR runs or waits for its poll, or Reviews doesn't
    // run. Nothing was sent.
    case notReady
    // An update of the branch goes, or may still land. Nothing was sent.
    case updating
    // The fresh read or the write failed. A write that GitHub may have made asked for a poll, and
    // Bifrost never sends it again by itself.
    case failed(GitHubError)

    // GitHub's refusal keeps the app's plain error text, with GitHub's own reason.
    package var message: String {
        switch self {
        case .notReady: MergeTexts.notReady
        case .updating: MergeTexts.updating
        case .failed(let error): error.message
        }
    }
}

// Every in-app text of the Merge button, in one place. They name no provider, so they fit any.
package enum MergeTexts {
    package static let button = "Merge"

    // The item of the arrow's menu for the method.
    package static func label(_ method: MergeMethod) -> String {
        switch method {
        case .merge: "Create a merge commit"
        case .squash: "Squash and merge"
        case .rebase: "Rebase and merge"
        }
    }

    // The confirm of a merge: the method, the PR as the app's other texts name it
    // ("Owner/Repo#n") and the base branch with no hidden character, so a branch named to look
    // like another can't pass for it. note: what the row says about its checks
    // (ReviewRow.checksNote). The dialog adds its own Cancel.
    package static func confirm(
        _ method: MergeMethod, pr: PRKey, base: String, note: String? = nil
    ) -> ConfirmText {
        let verb =
            switch method {
            case .merge: "Merge commit"
            case .squash: "Squash and merge"
            case .rebase: "Rebase and merge"
            }
        return ConfirmText(
            title: "\(verb) \(pr.text) into \(withoutHiddenCharacters(base))?",
            body: note ?? "", confirm: button)
    }

    // The Event log line of a merge GitHub took.
    package static func mergedEvent(_ pr: PRKey, base: String) -> String {
        "Reviews: Merged \(pr.text) into \(withoutHiddenCharacters(base))."
    }

    package static let notReady = "This pull request isn't ready to merge any more."
    package static let updating =
        "This branch is being updated. Refresh to see if it's done, then merge again."
}
