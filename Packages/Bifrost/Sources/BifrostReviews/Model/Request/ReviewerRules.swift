// Who is asked for another review (docs/behaviour/reviews.md, "The push and the writes"): by
// RoundWrites after the writes of a round or an Apply, for the question before an Apply, and in
// the sheet of a submission.
import BifrostFoundation
import Foundation

package enum ReviewerRules {
    // The reviewers to ask for a new review: each person whose latest review requests changes,
    // with a user ID, who is not the viewer and not a bot (so never Copilot), whom GitHub does
    // not list as requested, who has no open item (open holds lower-case logins), whose threads
    // are all resolved, and whom Bifrost did not ask on this head commit.
    package static func reviewersToAsk(
        _ full: FullPR, viewer: String, open: Set<String>, asked: [String: CommitID]
    ) -> [FullPR.Decision] {
        let requested = Set(full.requested.map { $0.lowercased() })
        return full.decisions.filter { decision in
            let login = decision.login.lowercased()
            let threads = full.threads.filter {
                $0.thread.comments.first?.author.login.lowercased() == login
            }
            return decision.state == .changesRequested && !decision.isBot
                && decision.userID != nil && login != viewer.lowercased()
                && !requested.contains(login) && !open.contains(login)
                && threads.allSatisfy(\.thread.isResolved)
                && asked[decision.login] != full.headSHA
        }
    }

    // The lower-case logins of the reviewers with an open item: work, an older item, a question
    // or a later Copilot thread of the PR, or an item of the outbox with a write that is not
    // done (for example a fix that a conflict dropped). first: the read before the writes.
    package static func openLogins(
        _ full: FullPR, _ first: FullPR, _ outbox: Outbox, of pr: PRKey, viewer: String,
        in state: ReviewsState
    ) -> Set<String> {
        let items = OpenItems(
            threads: full.prThreads, reviews: full.reviews, comments: full.comments,
            viewer: viewer, state: state.prs[pr] ?? PRState(), baseline: Set(state.baseline),
            since: state.fixFrom ?? state.turnedOnAt, posted: Set(state.posted.map(\.id)))
        let ids =
            (items.work + items.older + items.questions + items.laterCopilot).map(\.id)
            + OutboxRules.openItems(outbox)
        return Set(
            ids.compactMap {
                (full.request(of: $0) ?? first.request(of: $0))?.comment.author.login.lowercased()
            })
    }

    // Who an Apply of the change asks for a new review when all of it goes, for the question
    // before it. It's the plan of that Apply with every write done, put to the rules that choose
    // them then. They were never asked for a commit that isn't there yet, and a cut read asks
    // nobody (RoundWrites).
    package static func reviewersToAsk(
        after change: HeldChange, _ full: FullPR, of pr: PRKey, viewer: String,
        in state: ReviewsState
    ) -> [FullPR.Decision] {
        let outbox = OutboxRules.planApply(
            items: ProposalRules.sharing(change.commit, in: state.prs[pr] ?? PRState()),
            change: change, reply: nil, full: full, seen: [:], startedAt: .distantPast,
            signed: false)
        return reviewersToAsk(after: outbox, full, of: pr, viewer: viewer, in: state, asked: [:])
    }

    // The same for an Apply that posts a reply to the item and pushes nothing, so whoever was
    // asked for this commit already isn't asked again.
    package static func reviewersToAsk(
        afterReplyTo item: NodeID, _ full: FullPR, of pr: PRKey, viewer: String,
        in state: ReviewsState
    ) -> [FullPR.Decision] {
        let outbox = OutboxRules.planApply(
            items: [item], change: nil, reply: "", full: full, seen: [:],
            startedAt: .distantPast, signed: false)
        return reviewersToAsk(
            after: outbox, full, of: pr, viewer: viewer, in: state,
            asked: state.prs[pr]?.askedReviewers ?? [:])
    }

    // The same for several Applies, one after the other. Only the last one can find every
    // conversation resolved, and a push makes a commit that nobody was asked for yet.
    package static func reviewersToAsk(
        afterAll items: [NodeID], _ full: FullPR, of pr: PRKey, viewer: String,
        in state: ReviewsState
    ) -> [FullPR.Decision] {
        let questions = state.prs[pr]?.questions ?? [:]
        let pushes = items.contains { item in
            if case .change? = questions[item]?.ask { true } else { false }
        }
        let outbox = OutboxRules.planApply(
            items: items.filter { $0 != CIHold.item }, change: nil, reply: "", full: full,
            seen: [:], startedAt: .distantPast, signed: false)
        return reviewersToAsk(
            after: outbox, full, of: pr, viewer: viewer, in: state,
            asked: pushes ? [:] : state.prs[pr]?.askedReviewers ?? [:])
    }

    private static func reviewersToAsk(
        after outbox: Outbox, _ full: FullPR, of pr: PRKey, viewer: String,
        in state: ReviewsState, asked: [String: CommitID]
    ) -> [FullPR.Decision] {
        if full.truncated { return [] }
        var (state, after, outbox) = (state, full, outbox)
        guard outbox.posts.contains(where: { $0.id == OutboxRules.rerequestID }) else { return [] }
        for index in outbox.posts.indices {
            outbox.posts[index].state = .done
            guard case .resolve(let item) = outbox.posts[index].write else { continue }
            for thread in after.threads.indices where after.threads[thread].thread.id == item {
                after.threads[thread].thread.resolved = true
            }
        }
        state.prs[pr, default: PRState()].outbox = outbox
        return reviewersToAsk(
            after, viewer: viewer,
            open: openLogins(after, full, outbox, of: pr, viewer: viewer, in: state),
            asked: asked)
    }

    // The people the sheet of a submission offers to ask again, on your own PR: whoever's latest
    // decision asks for changes or was dismissed, without you, bots and whoever GitHub has as
    // asked. GitHub doesn't say what a dismissed one was. Nobody when the read was cut, as then
    // somebody can be missing.
    package static func reviewersToOffer(_ full: FullPR, viewer: String) -> [AskedReviewer] {
        if full.truncated { return [] }
        let left = Set((full.requested + [viewer]).map { $0.lowercased() })
        return full.decisions.compactMap { decision in
            guard canLookAgain(decision.state), !decision.isBot, let id = decision.userID,
                !left.contains(decision.login.lowercased())
            else { return nil }
            return AskedReviewer(login: decision.login, id: id)
        }
    }

    // Whether somebody with that as their latest decision can be asked, for the sheet and right
    // before the request goes (SubmissionQueries.asked).
    package static func canLookAgain(_ decision: ReviewState) -> Bool {
        decision == .changesRequested || decision == .dismissed
    }
}
