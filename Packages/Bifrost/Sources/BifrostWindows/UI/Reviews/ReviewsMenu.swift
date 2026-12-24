// The row menu of the Reviews panel (docs/behaviour/reviews.md, "The panel") on the Bifrost menu:
// only the items that apply to the row, Open in Bifrost and Open on GitHub first. Only Approve
// and Push merge write to GitHub, and only with the click of the user (a UserClick that the menu
// makes at the choice): Review starts a round, which writes nothing; Comment, Request changes, View
// the agent's review and View your text open the review window, which sends with its own click; and
// Address now, Address Copilot comments and Try again on a PR of the user start a request round,
// whose result Bifrost checks before it posts. Push merge pushes the resolved merge of the row.
// Clear on a Reviewed or Closed row only changes what Bifrost keeps.
//
// The menu shows the row of now and follows it, as the row menu of a session does
// (FollowingMenu): each change of the rows gives it the items of the row of now, and it closes
// when the row leaves its tab. A choice acts on the row of now (ReviewsPanelModel.choose).
import AppKit
import BifrostFoundation
import BifrostReviews

// An item of the row menu, or a button of the row. The raw value is the ID of its menu row.
package enum ReviewsMenuItem: String, Sendable, CaseIterable {
    case openInBifrost = "open-in-bifrost"
    case openOnGitHub = "open-on-github"
    // Open the Event log at what went wrong last with the PR, while that hasn't worked since.
    case showInLog = "show-in-log"
    case openSession = "open-session"
    case approve
    // Open the review window on the agent's review, when it suggests to comment or to request
    // changes.
    case comment
    case requestChanges = "request-changes"
    // Open the review window on the agent's note and findings of an approval. It is not a button.
    case seeReview = "see-review"
    // Open the review window on what the user wrote, when the row offers no review.
    case seeText = "see-text"
    case review
    case tryAgain = "try-again"
    case remove
    case cancelReview = "cancel-review"
    case stopSession = "stop-session"
    case pause
    case endPause = "end-pause"
    // Opens the panel of the proposals and questions on a PR of the user. It shows as "Review",
    // but keeps its old ID so nothing saved under it changes.
    case answerClaude = "answer-claude"
    case handleNow = "handle-now"
    case handleCopilot = "handle-copilot"
    case resolveNow = "resolve-now"
    // The resolved merge that waits: push it, or throw it away.
    case pushMerge = "push-merge"
    case discardMerge = "discard-merge"
    case cancel
    case dropUpdates = "drop-updates"
    case discardChanges = "discard-changes"
    // Clear a Reviewed or Closed row from Bifrost. Nothing changes on GitHub.
    case clear

    package var label: String {
        switch self {
        case .openInBifrost: ReviewWindowText.openRow
        case .openOnGitHub: "Open on GitHub"
        case .showInLog: "Show in Event log"
        case .openSession: "Open session"
        case .approve: "Approve"
        case .comment: "Comment"
        case .requestChanges: "Request changes"
        case .seeReview: "View the agent's review"
        case .seeText: "View your text"
        case .review: "Review"
        case .tryAgain: "Try again"
        case .remove: "Remove"
        case .cancelReview: "Cancel review"
        case .stopSession: "Stop session"
        case .pause: "Snooze"
        case .endPause: "Unsnooze"
        case .answerClaude: "Review"
        case .handleNow: "Address now"
        case .handleCopilot: "Address Copilot comments"
        case .resolveNow: "Resolve now"
        case .pushMerge: "Push merge"
        case .discardMerge: "Discard merge"
        case .cancel: "Cancel"
        case .dropUpdates: "Don't send the rest"
        case .discardChanges: "Discard these changes"
        case .clear: "Clear"
        }
    }
}

@MainActor
package enum ReviewsMenu {
    // The items of the row, in their order: Open in Bifrost and Open on GitHub for each row; Open
    // session while the PR has a session that is not parked; Approve while the row offers it and CI
    // doesn't run; Comment or Request changes while the row offers Claude's review; View the
    // agent's review while the row has another result to show; View your text while there's text
    // the user typed and the row offers no review; Review (Try again on a failed row where that can
    // help) while a round can start; Remove for a row that others approved; Cancel review for a
    // review that waits; Stop session; Snooze for a new request and Unsnooze for a paused row. A My
    // PRs row has its own items (mineItems), and so do Reviewed and Closed rows (keptItems).
    package static func items(
        _ row: ReviewRow, hasSession: Bool, hasText: Bool = false
    ) -> [ReviewsMenuItem] {
        let state: ToReviewState
        switch row.state {
        case .toReview(let shown): state = shown
        case .mine: return mineItems(row, hasSession: hasSession)
        case .reviewed, .closed: return keptItems(hasSession: hasSession, hasText: hasText)
        }
        var items: [ReviewsMenuItem] = [.openInBifrost, .openOnGitHub]
        if hasSession { items.append(.openSession) }
        if row.approve == .ready { items.append(.approve) }
        if let draft = row.draft { items.append(draftItem(draft)) }
        // Comment or Request changes opens the same place.
        if row.findingsPanel && row.draft == nil { items.append(.seeReview) }
        if hasText { items.append(.seeText) }
        if row.reviewable {
            if case .failed = state, row.next.offersTryAgain {
                items.append(.tryAgain)
            } else {
                items.append(.review)
            }
        }
        switch state {
        case .approvedByOthers: items.append(.remove)
        case .queued, .trustNeeded: items.append(.cancelReview)
        case .newRequest, .paused, .draftReady, .reviewed, .newCommits, .failed, .waitingForYou,
            .reviewing,
            .youApproved, .youRequestedChanges, .youCommented, .teamRequest:
            break
        }
        if hasSession { items.append(.stopSession) }
        switch state {
        // Pause only stops a flash, so a new request whose CI fails, which can't flash, has none.
        case .newRequest: if row.flash { items.append(.pause) }
        case .paused: items.append(.endPause)
        case .draftReady, .reviewed, .newCommits, .failed, .waitingForYou, .trustNeeded,
            .reviewing, .queued, .youApproved, .youRequestedChanges, .youCommented,
            .approvedByOthers, .teamRequest:
            break
        }
        return items
    }

    // The items of a Reviewed or Closed row: Open in Bifrost, Open on GitHub, Open session while
    // the PR has a session that is not parked, View your text while there's text the user typed,
    // and Clear.
    static func keptItems(hasSession: Bool, hasText: Bool) -> [ReviewsMenuItem] {
        var items: [ReviewsMenuItem] = [.openInBifrost, .openOnGitHub]
        if hasSession { items.append(.openSession) }
        if hasText { items.append(.seeText) }
        return items + [.clear]
    }

    // The items of a My PRs row, in their order: Open in Bifrost and Open on GitHub; then, unless
    // the PR comes from a fork, Open session while the PR has a session that is not parked; Review
    // while proposals or questions wait for the user; Address now while items wait for it and
    // Address Copilot comments while later Copilot threads wait (each while Claude waits, needs the
    // user or failed, while the PR has conflicts and while a re-run of failed jobs waits for its
    // result), and Address now on each row whose work waits for the user, so a click clears the
    // reason and the next round checks again; Resolve now after them while the row is resolvable,
    // or Push merge and Discard merge while a resolved merge waits; Try again after a failed round,
    // and while an own request of the user that needs the user waits with its writes; Don't send
    // the rest while the writes of a stopped round wait for Try again; Discard these changes on a
    // row whose work waits for the user, or that has proposals or questions, for files that Bifrost
    // found in its copy, with no writes that wait; Cancel while a round waits in the queue; Stop
    // session while a request, conflict or CI round runs.
    static func mineItems(_ row: ReviewRow, hasSession: Bool) -> [ReviewsMenuItem] {
        var items: [ReviewsMenuItem] = [.openInBifrost, .openOnGitHub]
        guard case .mine(_, let claude) = row.state, claude != .fork else { return items }
        if hasSession { items.append(.openSession) }
        if row.opensProposals { items.append(.answerClaude) }
        let handles: Bool
        switch claude {
        case .waiting, .proposals, .waitsForYou, .unpushedChanges, .unpushedComments, .unpushedCI,
            .askAgain, .error, .conflicts, .mergeReady, .retryingCI, .readyToMerge:
            handles = true
        case .fixing, .resolvingConflicts, .fixingCI, .queued, .trustNeeded, .cloning, .fork:
            handles = false
        }
        let waitsForYou = claude.waitsForUser
        // After a failure that Try again can't help, Address now is the way back.
        let needsChange = if case .error = claude { !row.next.offersTryAgain } else { false }
        if handles && (row.waiting > 0 || waitsForYou || needsChange) { items.append(.handleNow) }
        if handles && row.laterCopilot > 0 { items.append(.handleCopilot) }
        // Resolve now starts a conflict round by hand (MyPRRules.isResolvable).
        if row.resolvable { items.append(.resolveNow) }
        if row.merge != nil { items += [.pushMerge, .discardMerge] }
        switch claude {
        // A row with proposals whose tip gives a reason (a stopped Apply, or a change Bifrost
        // couldn't keep) offers Try again too, where that can help (ReviewRow.next). The workflow
        // scope's reason never does: what fixes that is the scope and then Apply, not a round.
        // Changes that wait in the copy would stop the round at once, so the row offers to discard
        // them instead. Writes that wait keep it, as it sends those.
        case .error where row.next.offersTryAgain || row.unsentUpdates: items.append(.tryAgain)
        case .proposals(_, _, let reason?)
        where reason != ProposalTexts.noWorkflowScope
            && (row.unsentUpdates || row.next.offersTryAgain && !row.copyWaits):
            items.append(.tryAgain)
        case .waitsForYou where row.unsentUpdates, .unpushedChanges where row.unsentUpdates,
            .unpushedComments where row.unsentUpdates, .unpushedCI where row.unsentUpdates,
            .askAgain where row.unsentUpdates:
            items.append(.tryAgain)
        default: break
        }
        if handles && row.unsentUpdates { items.append(.dropUpdates) }
        let hasProposals = if case .proposals = claude { true } else { false }
        if (waitsForYou || hasProposals) && row.unsavedFiles > 0 && !row.unsentUpdates {
            items.append(.discardChanges)
        }
        switch claude {
        case .queued, .trustNeeded, .cloning: items.append(.cancel)
        case .fixing, .resolvingConflicts, .fixingCI: if hasSession { items.append(.stopSession) }
        default: break
        }
        return items
    }

    // What the item asks of the watcher and the rounds for the row, or nil for one that only opens
    // something. The PR Workspace runs the agent's items through here too. The choice is the click
    // of the user.
    package static func command(_ item: ReviewsMenuItem, _ row: ReviewRow) -> ReviewsCommand? {
        let pr = row.id
        return switch item {
        case .review: .review(pr)
        case .tryAgain: row.tab == .mine ? .tryAgain(pr) : .review(pr)
        case .remove: .remove(pr)
        case .cancelReview: .cancelReview(pr)
        case .stopSession: .stopSession(pr)
        case .pause: .pause(pr)
        case .endPause: .endPause(pr)
        case .handleNow: .handleNow(pr)
        case .handleCopilot: .handleCopilot(pr)
        case .resolveNow: .resolveNow(pr)
        case .pushMerge: row.merge.map { .pushMerge(pr, $0.commit, click: UserClick()) }
        case .discardMerge: row.merge.map { .discardMerge(pr, $0.commit) }
        case .cancel: .cancelRequest(pr)
        case .dropUpdates: .dropUpdates(pr, click: UserClick())
        case .clear: .clear([pr])
        case .openInBifrost, .openOnGitHub, .showInLog, .openSession, .approve, .comment,
            .requestChanges, .seeReview, .seeText, .answerClaude, .discardChanges:
            nil
        }
    }

    // The buttons of a For review row, in their order: Approve while the row offers it (it waits
    // while CI runs); Comment or Request changes while the row offers Claude's review; Remove for a
    // row that others approved, with Review after it while a round can start (the PR may be in a
    // repo the user owns); Review on a request that waits for the user (Try again on a failed
    // row) while a round can start, on a New commits row, and on a Looks good row with no Approve;
    // and Pause for a new request that can flash. Each button is also an item of the menu of the
    // row, except an Approve that waits.
    package static func buttons(_ row: ReviewRow) -> [ReviewsMenuItem] {
        guard case .toReview(let state) = row.state else { return mineButtons(row) }
        var buttons: [ReviewsMenuItem] = []
        if row.approve != nil { buttons.append(.approve) }
        if let draft = row.draft { buttons.append(draftItem(draft)) }
        switch state {
        case .approvedByOthers: buttons += row.reviewable ? [.remove, .review] : [.remove]
        case .newRequest:
            if row.reviewable { buttons.append(.review) }
            if row.flash { buttons.append(.pause) }
        case .waitingForYou, .teamRequest, .newCommits:
            if row.reviewable { buttons.append(.review) }
        case .reviewed: if row.reviewable && row.approve == nil { buttons.append(.review) }
        // Where the same again can't work yet, the button is Review, and where it never will,
        // Review is only in the menu.
        case .failed where row.reviewable && row.next.offersTryAgain: buttons.append(.tryAgain)
        case .failed where row.reviewable && row.next == .afterChange: buttons.append(.review)
        case .failed, .draftReady, .trustNeeded, .reviewing, .queued, .paused, .youApproved,
            .youRequestedChanges, .youCommented:
            break
        }
        return buttons
    }

    // The buttons of a My PRs row: a row where proposals or questions wait has Review, which
    // opens their panel, Unpushed changes has Open session (while the PR has a session) and
    // Discard changes, Ask again has Discard edits, and Conflicts resolved has Push merge. Each one
    // is an item of the row menu.
    package static func mineButtons(_ row: ReviewRow) -> [ReviewsMenuItem] {
        guard case .mine(_, let claude) = row.state else { return [] }
        if case .proposals = claude { return [.answerClaude] }
        if case .mergeReady = claude { return [.pushMerge] }
        guard row.unsavedFiles > 0, !row.unsentUpdates else { return [] }
        switch claude {
        case .unpushedChanges, .unpushedComments, .unpushedCI:
            return [.openSession, .discardChanges]
        case .askAgain: return [.discardChanges]
        default: return []
        }
    }

    // The label of a button of the row. On a My PRs row, the discard button has a short label of
    // its own; the menu keeps Discard these changes.
    package static func buttonLabel(_ item: ReviewsMenuItem, _ row: ReviewRow) -> String {
        guard item == .discardChanges, case .mine(_, let claude) = row.state else {
            return item.label
        }
        switch claude {
        case .unpushedChanges, .unpushedComments, .unpushedCI: return "Discard changes"
        case .askAgain: return "Discard edits"
        default: return item.label
        }
    }

    // The item for a review of the agent with the event.
    static func draftItem(_ draft: DraftEvent) -> ReviewsMenuItem {
        switch draft {
        case .comment: .comment
        case .requestChanges: .requestChanges
        }
    }

    package static func rows(_ items: [ReviewsMenuItem]) -> [MenuRow] {
        items.map { .item(MenuItemSpec(id: $0.rawValue, label: $0.label)) }
    }

    // Show the menu of the row of the PR at the placement over the window. The menu follows the
    // row (FollowingMenu). A row that went shows no menu.
    static func show(
        _ pr: PRKey, model: ReviewsPanelModel, at placement: BifrostMenu.Placement,
        in window: NSWindow, menu: BifrostMenu
    ) {
        FollowingMenu.show(
            { [weak model] in model?.menuItems(pr) }, rows: rows, at: placement, in: window,
            menu: menu,
            onChoose: { [weak model] id, _ in
                guard let model, let item = ReviewsMenuItem(rawValue: id) else { return }
                // Approve writes to GitHub: the choice of the user is its click.
                if item == .approve {
                    model.approve(pr, click: UserClick())
                } else {
                    model.choose(item, for: pr)
                }
            })
    }
}
