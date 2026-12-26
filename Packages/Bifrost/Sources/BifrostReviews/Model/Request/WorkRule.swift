// What is work for a request round, and when a poll starts one (docs/behaviour/reviews.md,
// "Request rounds"). The rule works on the open items of the PR (OpenItems), on the stored
// Handled, held and Question forms of the state:
// - Work comes only from trusted human authors (a thread, a top-level comment, or the body of a
//   review that requests changes or comments) and from the threads of the first Copilot review.
//   The Copilot summary, the other bots and the outsiders are never work.
// - A handled item is work again only after a newer trusted comment. An item from before fixFrom
//   (or from the first turn-on) waits for Address comments. A held item of a failed round waits for
//   Try again, Address comments or a newer trusted comment. A newer trusted comment from before
//   fixFrom never makes work by itself: the item waits for Address comments. So an item that the
//   take-over held or that the Electron app handled never starts an automatic round from an old
//   comment. A later Copilot thread waits for Address Copilot comments. An answered question is
//   work, unless its conversation was resolved and reopened since. A thread where the user has the
//   last word on GitHub waits for Address comments too (ThreadNeed.answered).
// - A click counts only through the trigger of its round. A saved Address comments or Address
//   Copilot comments mark in the state never makes work by itself, so a stale mark (one that the
//   Electron app kept, or one that a stopped round left) never starts or widens an automatic round.
// - With the automatic rounds off (or no consent yet), a round takes only the items of its click
//   or of an answer: all the work after Address comments or Try again, the later Copilot threads
//   after Address Copilot comments, and the answered questions. So a round that an answer starts
//   takes no other new comment.
// - A rework round (Revise or Redo on a proposal) takes only the answered items, with
//   the automatic rounds on or off, so the user's notes get a short round of their own.
// - A round takes at most maxItems items, the oldest first by the time of their first comment. A
//   PR from a fork has no work: Bifrost can't push there.
import Foundation

// One item of a request round: its ID, its kind and the GitHub time of its first comment.
package struct WorkItem: Sendable, Equatable {
    package var id: NodeID
    package var kind: WorkItemKind
    package var since: Date

    package init(id: NodeID, kind: WorkItemKind, since: Date) {
        self.id = id
        self.kind = kind
        self.since = since
    }
}

// Why a request round starts. A review round has no trigger. rework is Revise or Redo
// on a proposal, a short round that only takes the items the user answered.
package enum RoundTrigger: Sendable, Equatable {
    case newWork, handleNow, copilot, tryAgain, answer, rework
}

package enum WorkRule {
    package static let maxItems = 30
    // The wait after a request round whose full read failed before a poll queues the next
    // automatic round of the PR. Such a round chose no items, so without the wait each poll
    // would queue it and read again.
    package static let readRetry: Duration = .seconds(15 * 60)
    // How long an own PR that the poll no longer lists keeps its copy, unless it merged: closed,
    // not found, or open and left out by the search. Then a clean copy goes
    // (ReviewRounds.dropIfClosed).
    package static let leftOutLimit: Duration = .seconds(24 * 60 * 60)
    // How long the same PR keeps its cards, its held changes and its marks. They take little room
    // and can't be made again for free, so they outlive the copy.
    package static let keptLimit: Duration = .seconds(30 * 24 * 60 * 60)
    // The wait between two state reads of a PR that has only its cards left.
    package static let keptRetry: Duration = .seconds(24 * 60 * 60)

    // The items of a round of the PR, oldest first, at most maxItems. autoFix: the automatic
    // rounds are on (ReviewsState.allowsAutoFix). baseline: the items that were open at the
    // first turn-on.
    package static func items(
        _ pr: FullPR, _ state: PRState, fixFrom: Date?, viewer: String, trigger: RoundTrigger,
        autoFix: Bool, baseline: Set<NodeID> = [], posted: Set<NodeID> = []
    ) -> [WorkItem] {
        Array(
            wanted(
                pr, state, fixFrom: fixFrom, viewer: viewer, trigger: trigger, autoFix: autoFix,
                baseline: baseline, posted: posted
            ).prefix(maxItems))
    }

    // Each item that the round wants, oldest first, with no limit. A round on a cut read holds
    // them all.
    package static func wanted(
        _ pr: FullPR, _ state: PRState, fixFrom: Date?, viewer: String, trigger: RoundTrigger,
        autoFix: Bool, baseline: Set<NodeID> = [], posted: Set<NodeID> = []
    ) -> [WorkItem] {
        guard !pr.isCrossRepository else { return [] }
        var clicked = state
        clicked.handleOlder = trigger == .handleNow || trigger == .tryAgain
        clicked.handleCopilot = trigger == .copilot
        let open = OpenItems(
            threads: pr.prThreads, reviews: pr.reviews, comments: pr.comments, viewer: viewer,
            state: clicked, baseline: baseline, since: fixFrom, posted: posted)
        var chosen = open.work
        if trigger == .rework {
            chosen = chosen.filter { state.questions[$0.id]?.answer != nil }
        } else if !autoFix && !clicked.handleOlder {
            var plain = clicked
            plain.handleCopilot = false
            let later = Set(
                OpenItems(
                    threads: pr.prThreads, reviews: pr.reviews, comments: pr.comments,
                    viewer: viewer, state: plain, baseline: baseline, since: fixFrom,
                    posted: posted
                ).laterCopilot.map(\.id))
            chosen = chosen.filter {
                state.questions[$0.id]?.answer != nil
                    || (clicked.handleCopilot && later.contains($0.id))
            }
        }
        let items = chosen.map {
            WorkItem(
                id: $0.id, kind: $0.kind,
                since: pr.request(of: $0.id)?.comment.createdAt ?? .distantPast)
        }
        return items.sorted { ($0.since, $0.id.text) < ($1.since, $1.id.text) }
    }

    // True when a poll queues an automatic round for the PR: the PR is not from a fork, and the
    // poll shows work, or a cut thread list with an update after the last full read (the full
    // read can find work that the poll does not show). The caller checks the gate of the
    // automatic rounds. The state counts with no click: the poll looks only at a PR with no entry
    // in the queue, so a click mark there is stale. held: the conversations that the user's own
    // submission still has a reply for, which a round leaves out.
    package static func startsRound(
        _ pr: PullRequest, _ state: PRState, fixFrom: Date?, viewer: String,
        baseline: Set<NodeID> = [], posted: Set<NodeID> = [], held: Set<NodeID> = []
    ) -> Bool {
        guard !pr.isCrossRepository else { return false }
        var plain = state
        plain.handleOlder = false
        plain.handleCopilot = false
        let open = OpenItems(
            threads: pr.threads, reviews: pr.reviews, comments: pr.comments, viewer: viewer,
            state: plain, baseline: baseline, since: fixFrom, posted: posted,
            reviewsCut: pr.truncatedReviews)
        if open.work.contains(where: { !held.contains($0.id) }) { return true }
        return pr.truncatedThreads && pr.updatedAt > (state.checkedAt ?? .distantPast)
    }
}
