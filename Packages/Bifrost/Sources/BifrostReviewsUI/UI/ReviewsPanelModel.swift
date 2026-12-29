// The model of the Reviews panel (docs/behaviour/reviews.md, "The panel"): the links of the panel
// to the services (ReviewsPanelLinks) and the model of one body (ReviewsPanelModel). The model
// gives each text and each state, so the view (ReviewsPanel) only lays them out.
//
// - The panel reads the services only through its links: the snapshot of now, the commands of
//   the watcher, the session of a PR and the opens. The snapshot reads observed values, so the
//   panel follows each change.
// - The Requires trust strip lists each repository whose clone needs the trust of the user, with
//   the count of its PRs that wait. Its Trust button opens the trust panel (TrustPanels).
// - A click on a My PRs row with proposals or questions opens those in the PR Workspace. A click on
//   another row opens the chat of its PR session while the session works or needs the user, else it
//   does nothing. Cmd+click opens the PR on GitHub: only its https address on github.com. A
//   right-click or a Control-click shows the row menu (ReviewsMenu).
// - Merge… on a My PRs row opens the review window on the PR with the merge sheet over it, which
//   has the methods, the rules of the target branch and the words of the commit. The panel itself
//   merges nothing. The button is off while a merge of the PR runs or waits for the poll that
//   shows it (MergeFlow.isBusy).
// - Approve (the button, or the item of the menu) approves through ApproveFlow with the click of
//   the user when Claude found nothing or only nits. When Claude found something above a nit, it
//   opens the review window at the agent's findings, and for an old Approve draft on GitHub it
//   opens the PR there: then it writes nothing. Its button waits while CI runs. A refusal shows
//   in the error line. Comment, Request changes and View findings open the review window
//   at the findings too.
// - While a review write of a PR runs (an approval, or a send of a review), and for the time of
//   ReviewWrites.hold after GitHub confirmed it, the row shows the progress in the place of its
//   state text and its buttons (ReviewWrites.progress), and the menu has no Approve, no Comment, no
//   Request changes and no View findings. A refusal ends the progress at once.
// - While a review write of a PR may have gone and no poll after it has shown the true state
//   (ReviewWrites.waitsForPoll), Approve, Comment and Request changes are off and not in the
//   menu, so nothing goes a second time. The tip of Approve then says to click Refresh. When only
//   the user can end that wait (ReviewWrites.isUnclear), Approve says so and links to GitHub.
// - A display clock ticks while the panel is in a frame. Each tick asks the watcher for new time
//   texts of the rows, with no poll, and moves the time of "Updated".
// - Reviewed and Closed keep the PRs you've reviewed until you clear them, and their counts are
//   never red. Both show their rows in groups (ReviewRows.groups), each under a header
//   that folds it. A folded group still counts in the tab, and the folds go to ui-state.json
//   through the links. Under the tabs, a strip offers Clear all, which asks first and then clears
//   only the rows it counted. Each row has Clear in its menu and an x while the pointer is on it.
//   Clear only changes what Bifrost keeps, never anything on GitHub.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostSessions
import BifrostWindows
import Observation

// The values of the services that the panel reads, and the calls that it makes. Each link has a
// default that does nothing, so a test gives only the links that it needs. The shell sets the
// links that need the window after its init (openChat, openSettings), so a panel reads the links
// at each call.
@MainActor
package final class ReviewsPanelLinks {
    // The snapshot of now. It reads observed values.
    package var snapshot: @MainActor () -> ReviewsSnapshot = { ReviewsSnapshot(phase: .off) }
    package var run: @MainActor (ReviewsCommand) -> Void = { _ in }
    // Build the rows again at the time of now, with no poll (ReviewsWatcher.refreshTimes).
    package var refreshTimes: @MainActor () -> Void = {}
    // The row of the PR session of the PR while it is not parked, or nil.
    package var session: @MainActor (PRKey) -> SessionRow? = { _ in nil }
    // Open the chat of the session (the Open action).
    package var openChat: @MainActor (String) -> Void = { _ in }
    // Open Settings > Pull requests.
    package var openSettings: @MainActor () -> Void = {}
    // Something went wrong with the PR that hasn't worked since, as the Event log has it, and the
    // open of the log at the last of it.
    package var hasProblem: @MainActor (PRKey) -> Bool = { _ in false }
    package var showInLog: @MainActor (PRKey) -> Void = { _ in }
    // Open the review window on the PR, at one of the places. The shell sets it.
    package var openReview: @MainActor (PRKey, ReviewPlace) -> Void = { _, _ in }
    // Bring the review window up on the PR, or as the menu bar does with none, and the key that
    // does it from anywhere, or nil. The shell sets both.
    package var openWindow: @MainActor (PRKey?) -> Void = { _ in }
    package var windowKey: @MainActor () -> String? = { nil }
    // Open the PR on GitHub in the browser.
    package var openOnGitHub: @MainActor (PRKey) async throws(ActionRefusal) -> Void = { _ in }
    // The Approve button (ApproveFlow) while Reviews runs, or nil.
    package var approver: @MainActor () -> ApproveFlow? = { nil }
    // The approvals that didn't go, until you close their line or click Approve again.
    package let refused = RefusedApprovals()
    // The merges (MergeFlow) while Reviews runs, or nil. The panel only asks whether one runs.
    package var merger: @MainActor () -> MergeFlow? = { nil }
    // The progress and the result of the review writes of the rows while Reviews runs, or nil.
    package var writes: @MainActor () -> ReviewWrites? = { nil }
    // Something of the agent's runs on the PR, so its resolved merge can't go or be thrown away.
    package var isBusy: @MainActor (PRKey) -> Bool = { _ in false }
    // The check of Discard changes: the changed files of the copy of the PR, or why the
    // discard can't run (ReviewRounds.changesToDiscard).
    package var changesToDiscard: @MainActor (PRKey) async -> DiscardOutcome = { _ in .notNow }
    // Discard changes with the click of the user, after the confirm
    // (ReviewRounds.discardChanges).
    package var discard: @MainActor (PRKey, UserClick) async -> DiscardOutcome = { _, _ in .notNow }
    // Ask in Bifrost's own dialog. True only after a click on the confirm button. The shell sets
    // it.
    package var confirm: @MainActor (ConfirmText) async -> Bool = { _ in false }
    // The folded groups of Reviewed and Closed as ui-state.json keeps them, and a change of them.
    package var folded: @MainActor () -> Set<KeptKind> = { [] }
    package var setFolded: @MainActor (Set<KeptKind>) -> Void = { _ in }

    // The Trust button of a repository of the strip: open the trust panel (TrustPanels) for it.
    package var openTrust: @MainActor (RepoName) -> Void = { _ in }

    package init() {}
}

extension AppOpener {
    // Open the PR on GitHub. An address anywhere else opens nothing.
    @MainActor
    func openPullRequest(_ pr: PRKey) async throws(ActionRefusal) {
        let url = pr.webURL
        guard url.scheme == "https", url.host() == "github.com" else { return }
        try await openInBrowser(url)
    }
}

@MainActor
@Observable
package final class ReviewsPanelModel {
    // What the body of the panel shows.
    package enum Body: Equatable {
        // Watch GitHub is off: the line and Open Settings.
        case off
        // No answer yet: "Checking GitHub…".
        case starting
        // A line in place of the rows: Bifrost found no claude, the store did not open, or gh is
        // missing or logged out before the first good poll.
        case notice(String)
        // The first poll failed: only the gh line shows.
        case failed
        // The tab has no row.
        case empty
        case rows
    }

    // The time between two ticks of the display clock.
    nonisolated package static let tick = Duration.seconds(30)

    nonisolated package static let offText =
        "Watch GitHub is off. Turn it on in Settings to see your pull requests."
    nonisolated package static let clearHint = "Kept until you clear them."
    nonisolated package static let clearAllText = "Clear all"
    nonisolated package static let clearTip = "Clear from Bifrost."
    nonisolated package static let refreshText = "Refresh"

    // The tabs of the bar, in their order.
    nonisolated package static let tabs: [ReviewsTab] = [.toReview, .mine, .reviewed, .closed]
    nonisolated package static let openSettingsText = "Open Settings"
    nonisolated package static let autoFixHint =
        "New review comments can be addressed automatically."

    // The open tab.
    package var tab = ReviewsTab.toReview
    // The time of the panel. The display clock moves it.
    package private(set) var now: Date
    // The reason of the last failed action of the panel, until the user closes it.
    package private(set) var error: String?
    // The folded groups of Reviewed and Closed. The model keeps its own copy, seeded from the
    // links, so the list follows each fold, and it writes each change back through them.
    package private(set) var folded: Set<KeptKind>

    @ObservationIgnored package let links: ReviewsPanelLinks
    @ObservationIgnored private let opener: any AppOpener
    @ObservationIgnored private let look: PanelLook
    @ObservationIgnored private let menu: @MainActor () -> BifrostMenu?
    @ObservationIgnored private let wallNow: () -> Date
    @ObservationIgnored private let zone: TimeZone
    @ObservationIgnored private let timer: TimerSlot
    // The last open of a PR on GitHub. A test waits for it.
    @ObservationIgnored package private(set) var opening: Task<Void, Never>?
    // The last approval of a click. A test waits for it.
    @ObservationIgnored package private(set) var approval: Task<Void, Never>?
    // The last Discard changes or Discard merge, from the read of the files to the command. A test
    // waits for it.
    @ObservationIgnored package private(set) var discarding: Task<Void, Never>?
    // The last Clear all, from the confirm to the command. A test waits for it.
    @ObservationIgnored package private(set) var clearing: Task<Void, Never>?

    // opener opens the PR in the browser. menu gives the Bifrost menu of the window. The clock
    // runs the display clock, and now gives the wall time.
    package init(
        links: ReviewsPanelLinks, opener: any AppOpener, look: PanelLook,
        menu: @escaping @MainActor () -> BifrostMenu?, clock: any Clock<Duration>,
        now: @escaping () -> Date, zone: TimeZone = .current
    ) {
        self.links = links
        self.opener = opener
        self.look = look
        self.menu = menu
        wallNow = now
        self.zone = zone
        timer = TimerSlot(clock: clock)
        self.now = now()
        folded = links.folded()
    }

    package var metrics: CanvasMetrics { look.metrics }

    // The look of the controls at the Interface scale and the Panel transparency.
    package var style: PanelStyle {
        PanelStyle(metrics: look.metrics, transparency: look.panelTransparency)
    }

    package var snapshot: ReviewsSnapshot { links.snapshot() }

    // MARK: - What the panel shows

    package var body: Body {
        let snapshot = snapshot
        switch snapshot.phase {
        case .off: return .off
        case .starting: return .starting
        case .noClaude: return .notice(ReviewsSnapshot.noClaudeText)
        case .refused(let failure): return .notice(failure.message)
        case .on: break
        }
        guard snapshot.lastPoll != nil else {
            guard let problem = snapshot.problem else { return .starting }
            // What's on this Mac doesn't need GitHub.
            if !rows(tab).isEmpty || (tab == .toReview && !unlisted.isEmpty) { return .rows }
            switch problem {
            case .notInstalled, .notLoggedIn: return .notice(problem.message)
            case .notSent, .readOnly, .refused, .timedOut, .badAnswer, .unknownOutcome:
                return .failed
            }
        }
        return rows(tab).isEmpty ? .empty : .rows
    }

    // The rows of the tab, as the snapshot gives them.
    package func rows(_ tab: ReviewsTab) -> [ReviewRow] {
        switch tab {
        case .toReview: snapshot.toReview
        case .mine: snapshot.mine
        case .reviewed: snapshot.reviewed
        case .closed: snapshot.closed
        }
    }

    // The count of the tab. The rows of a folded group count too.
    package func count(_ tab: ReviewsTab) -> Int { rows(tab).count }

    // The text in place of the rows of a tab that has none. For review and My PRs share one.
    nonisolated package static func emptyText(for tab: ReviewsTab) -> String {
        switch tab {
        case .toReview, .mine: "No pull requests"
        case .reviewed: "No reviewed pull requests"
        case .closed: "No closed pull requests"
        }
    }

    // MARK: - The groups of Reviewed and Closed

    // The groups of the open tab, in their order, each with its rows. The other tabs have none.
    package var groups: [KeptGroup] { ReviewRows.groups(rows(tab)) }

    package func isFolded(_ kind: KeptKind) -> Bool { folded.contains(kind) }

    // A click on a group's header folds it, or opens it again, and the fold goes to ui-state.json.
    package func toggleGroup(_ kind: KeptKind) {
        if folded.remove(kind) == nil { folded.insert(kind) }
        links.setFolded(folded)
    }

    // One line of the open tab's list: a group's header, with its title and whether it's open,
    // or a row.
    package enum ListItem: Equatable, Identifiable {
        case header(KeptKind, title: String, open: Bool)
        case row(ReviewRow)

        package enum ID: Hashable {
            case header(KeptKind)
            case row(PRKey)
        }

        package var id: ID {
            switch self {
            case .header(let kind, _, _): .header(kind)
            case .row(let row): .row(row.id)
            }
        }
    }

    // The open tab's list, line by line, as the view draws it. On Reviewed and Closed each group's
    // header comes first, then its rows unless it's folded. The other tabs have only their rows.
    package var listItems: [ListItem] {
        guard tab == .reviewed || tab == .closed else { return rows(tab).map(ListItem.row) }
        return groups.flatMap { group in
            let open = !isFolded(group.kind)
            let title = Self.groupTitle(group.kind, count: group.rows.count)
            let header = ListItem.header(group.kind, title: title, open: open)
            return [header] + (open ? group.rows.map(ListItem.row) : [])
        }
    }

    // The header of a group: its name, a middle dot and its count.
    nonisolated package static func groupTitle(_ kind: KeptKind, count: Int) -> String {
        let name =
            switch kind {
            case .verdict(.requestChanges): "Changes requested"
            case .verdict(.comment): "Commented"
            case .verdict(.approve): "Approved"
            case .closure(.merged): "Merged"
            case .closure(.closed): "Closed"
            }
        return "\(name) \u{00B7} \(count)"
    }

    // MARK: - Clear

    // The strip with Clear all shows under the tabs while Reviewed or Closed is open and has rows.
    package var showsClearStrip: Bool {
        (tab == .reviewed || tab == .closed) && body == .rows
    }

    // Clear all: Bifrost's own dialog asks first, with the count of the rows the tab has now. Only
    // those rows go, so a row that a poll adds while the dialog is open stays. Cancel changes
    // nothing.
    package func clearAll() {
        guard showsClearStrip else { return }
        let keys = rows(tab).map(\.id)
        let text = Self.clearConfirm(tab, count: keys.count)
        let links = links
        clearing = Task {
            guard await links.confirm(text) else { return }
            links.run(.clear(keys))
        }
    }

    // The confirm of Clear all on the tab, with the count of its rows.
    nonisolated package static func clearConfirm(_ tab: ReviewsTab, count: Int) -> ConfirmText {
        let title = count == 1 ? "Clear 1 pull request?" : "Clear \(count) pull requests?"
        let body =
            tab == .closed
            ? "This can't be undone." : "Each one returns only after another review."
        return ConfirmText(title: title, body: body, confirm: clearAllText)
    }

    // True when the count of the tab is red: a For review row flashes (ReviewRow.flash: a new
    // request whose CI does not fail), or Claude needs the user on a My PRs row. The Row flash
    // setting stops the flash of the rows, not the red count. Reviewed and Closed stay quiet, so
    // their counts are never red (user decision, 2026-12-07).
    package func isHot(_ tab: ReviewsTab) -> Bool {
        switch tab {
        case .toReview:
            return snapshot.toReview.contains(where: \.flash)
        case .mine:
            return snapshot.mine.contains {
                if case .mine(_, let claude) = $0.state { claude.needsTheUser } else { false }
            }
        case .reviewed, .closed:
            return false
        }
    }

    // True when the row flashes: a new request whose CI does not fail, with the Row flash
    // setting on.
    package func flashes(_ row: ReviewRow) -> Bool {
        row.flash && snapshot.rowFlash
    }

    // The tabs show while the watcher runs and has an answer or a failure.
    package var showsTabs: Bool {
        guard snapshot.phase == .on else { return false }
        return body != .starting
    }

    // The hint of the automatic comment handling shows on My PRs until the user turns it on in
    // this app with its confirm.
    package var showsHint: Bool {
        guard tab == .mine, snapshot.needsConsent else { return false }
        return body == .rows || body == .empty
    }

    // The Requires trust strip: each repository whose clone needs trust, by name, with the count
    // of its PRs. It shows while the watcher runs.
    package var trustRows: [(repo: RepoName, waiting: Int)] {
        let snapshot = snapshot
        guard snapshot.phase == .on else { return [] }
        return snapshot.needsTrust.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // The text of the count of a line of the strip.
    nonisolated package static func waitingText(_ waiting: Int) -> String {
        waiting == 1 ? "1 pull request waiting" : "\(waiting) pull requests waiting"
    }

    nonisolated package static let trustTitle = RowText.requiresTrust
    nonisolated package static let trustButton = "Trust"
    nonisolated package static let trustTip = "Opens the trust prompt for this repository."

    // The Trust button of the repository: the trust panel opens with a terminal in its clone.
    package func trust(_ repo: RepoName) {
        links.openTrust(repo)
    }

    // "Updated 09:07", with the day for a poll of another day, or nil before the first good
    // poll.
    package var lastChecked: String? {
        lastCheckedTime.map { "Updated \($0)" }
    }

    // The time of the last good poll alone, "09:07" or "Tue 09:07", which a tight tab bar shows
    // in place of "Updated", or nil before the first good poll.
    package var lastCheckedTime: String? {
        guard snapshot.phase == .on, let poll = snapshot.lastPoll else { return nil }
        return TimeText.clockOrDay(
            poll.millisecondsSince1970, now: now.millisecondsSince1970, zone: zone)
    }

    // The tip of Refresh. When the tab bar has no room for the time of the last check, the tip
    // says it instead.
    package func refreshTip(hidesLastChecked: Bool) -> String {
        guard hidesLastChecked, let time = lastCheckedTime else { return Self.refreshText }
        return "Refresh. Updated \(time)."
    }

    // The friendly line of gh when the last poll failed, under the rows. A failure that the body
    // already shows has no line.
    package var ghLine: String? {
        guard snapshot.phase == .on, let problem = snapshot.problem else { return nil }
        if case .notice = body { return nil }
        return problem.message
    }

    // What the open tab may be missing, in the place of the gh line, until a whole answer comes. A
    // poll that failed since then has the gh line instead.
    package var gapLine: String? {
        guard snapshot.phase == .on, snapshot.problem == nil else { return nil }
        return snapshot.gaps.line(tab)
    }

    // True once a poll failed after the one that gave the marks of the checks, so they're dimmed
    // until the next good one.
    package var marksAreOld: Bool { snapshot.problem != nil }

    // The tip of the mark of the checks. An old one says when Bifrost read it and for which commit.
    package func markTip(_ row: ReviewRow) -> String? {
        guard marksAreOld, let tip = row.tag?.tip, let time = lastCheckedTime else {
            return row.tag?.tip
        }
        let commit = row.head.map { " for commit \($0)" } ?? ""
        return tip + (tip.hasSuffix(".") ? "" : ".")
            + " That was at \(time)\(commit), and Bifrost couldn't refresh since."
    }

    // The row of the PR in its tab, or nil when the PR has no row. A PR has a row in one tab at
    // most, and the tabs are read in the order of the bar.
    package func row(_ pr: PRKey) -> ReviewRow? {
        let snapshot = snapshot
        return (snapshot.toReview + snapshot.mine + snapshot.reviewed + snapshot.closed)
            .first { $0.id == pr }
    }

    // The items of the row menu of the PR, or nil when the PR has no row. An item of a review
    // write is there only while it acts (isEnabled): not while a review write of the PR has a
    // progress or waits for a poll.
    package func menuItems(_ pr: PRKey) -> [ReviewsMenuItem]? {
        row(pr).map { row in
            var items = ReviewsMenu.items(
                row, hasSession: links.session(pr) != nil, hasText: hasText(row)
            ).filter {
                !Self.writeItems.contains($0) || isEnabled($0, row)
            }
            // After Open in PR Workspace and Open on GitHub, which every row has first.
            if links.hasProblem(pr) { items.insert(.showInLog, at: 2) }
            return items
        }
    }

    // The same as the menu has them, with the ones that can't act now greyed out.
    package func menuRows(_ pr: PRKey) -> [MenuRow]? {
        guard let row = row(pr), let items = menuItems(pr) else { return nil }
        return ReviewsMenu.rows(items, of: row) { isEnabled($0, row) }
    }

    // True while there's text the user typed for the PR and the row offers no review to show it.
    private func hasText(_ row: ReviewRow) -> Bool {
        guard !row.findingsPanel, !row.offersDraft, let files = links.writes()?.files else {
            return false
        }
        return files[row.id].hasOwnText
    }

    // The PRs you wrote something for, private notes too, that no tab has any more, as when the
    // repository was renamed. For review ends with a line for each, only while there are any.
    package var keptPRs: [PRKey] {
        guard tab == .toReview, body == .rows || body == .empty else { return [] }
        return unlisted
    }

    private var unlisted: [PRKey] {
        guard let files = links.writes()?.files else { return [] }
        let snapshot = snapshot
        let rows = snapshot.toReview + snapshot.mine + snapshot.reviewed + snapshot.closed
        let listed = Set(rows.map(\.id))
        return files.prs.filter {
            !listed.contains($0) && files[$0].hasOwnText
        }
        .sorted { $0.text < $1.text }
    }

    package func keptText(_ pr: PRKey) -> String {
        let isUnsent = links.writes()?.files[pr].hasUnsentText == true
        let text = "\(isUnsent ? "Unsent review of" : "Your notes on") \(pr.text)"
        // Nobody knows that before GitHub has answered.
        return snapshot.lastPoll == nil ? text : "\(text), no longer listed"
    }

    // Open the text of a PR with no row, to read, copy or delete.
    package func openKept(_ pr: PRKey) { links.openReview(pr, .text) }

    // The items that wait while a review write of the PR runs: Approve, and what opens the agent's
    // review.
    private static let writeItems: Set<ReviewsMenuItem> = [
        .approve, .comment, .requestChanges, .seeReview,
    ]
    // The items that can send a review again: they wait while a review write of the PR waits
    // for a poll. View findings only opens the review window, which waits on its own.
    private static let sendItems: Set<ReviewsMenuItem> = [.approve, .comment, .requestChanges]

    // The progress of the review write of the PR, or nil. The row shows it in the place of its
    // state text and its buttons.
    package func progress(_ pr: PRKey) -> ReviewWriteProgress? {
        links.writes()?.progress(pr)
    }

    // The state text that the row shows, or nil. While a review write of the PR has a progress,
    // the row shows no state text: a text such as "Suggests: Approve" or "Suggests: Request
    // changes" is old once you click, and the progress tells what happens (user decision,
    // 2026-11-19).
    package func shownStatus(_ row: ReviewRow) -> RowLabel? {
        guard progress(row.id) == nil, !row.status.text.isEmpty else { return nil }
        return row.status
    }

    // True when a button of the row acts now: Approve is off until CI has passed. Approve, Comment,
    // Request changes and See Claude's review wait while a review write of the PR has a progress,
    // and Approve, Comment and Request changes also while it waits for a poll. Each other button
    // acts.
    package func isEnabled(_ item: ReviewsMenuItem, _ row: ReviewRow) -> Bool {
        // Open session on a My PRs row acts only while the PR has a session.
        if item == .openSession { return links.session(row.id) != nil }
        if item == .pushMerge || item == .discardMerge { return !links.isBusy(row.id) }
        guard Self.writeItems.contains(item) else { return true }
        guard progress(row.id) == nil else { return false }
        if Self.sendItems.contains(item), let writes = links.writes(),
            writes.waitsForPoll(row.id), !writes.isUnclear(row.id)
        {
            return false
        }
        return item != .approve || row.approve == .ready
    }

    // The question above My PRs, from the first merge that waits until it's answered.
    package var asksAboutPushes: Bool {
        let snapshot = snapshot
        return tab == .mine && snapshot.asksAboutPushes
            && snapshot.mine.contains { $0.merge != nil }
    }

    package func answerPushes(_ yes: Bool) { links.run(.answerPushes(yes)) }

    nonisolated package static let removeTip =
        "Hidden until the next review request. Nothing changes on GitHub."
    nonisolated package static let draftTip =
        "Check the review, change it if you like, and send it."
    nonisolated package static let pendingTip = "Check your pending review on GitHub."

    // The tip of a button of the row, or nil. While a review write of the PR waits for a poll,
    // the tip of Approve says why it is off.
    package func tip(_ item: ReviewsMenuItem, _ row: ReviewRow) -> String? {
        switch item {
        case .approve:
            if links.writes()?.isUnclear(row.id) == true {
                return ApproveRefusal.unclear.message
            }
            if links.writes()?.waitsForPoll(row.id) == true {
                return ApproveRefusal.waitsForPoll.message
            }
            if let refusal = row.approve?.refusal { return refusal.message }
            let tip =
                switch row.approveCheck {
                case .findings?: "Check Huginn's findings before you approve."
                case .summary?: "Check Huginn's summary before you approve."
                case .draft?: Self.pendingTip
                case nil:
                    row.nits > 0
                        ? "Approve this pull request on GitHub without posting nits."
                        : "Approve this pull request on GitHub."
                }
            return RowText.joined(tip, row.checksNote)
        case .comment, .requestChanges: return row.offersDraft ? Self.pendingTip : Self.draftTip
        case .remove: return Self.removeTip
        case .clear: return Self.clearTip
        default: return nil
        }
    }

    // MARK: - The actions

    // A click on the row of the PR. Cmd+click opens the PR on GitHub. A plain click on a My PRs
    // row with proposals, questions or an unused CI fix opens those in the PR Workspace. Else a
    // plain click opens the chat of the PR session while the session works or needs the user, else
    // it does nothing.
    package func click(_ pr: PRKey, command: Bool) {
        guard let row = row(pr) else { return }
        if command {
            openOnGitHub(pr)
            return
        }
        if row.tab == .mine && row.opensProposals {
            links.openReview(pr, .proposals)
            return
        }
        guard let session = links.session(pr), [.working, .needsYou].contains(session.state)
        else { return }
        links.openChat(session.sessionId)
    }

    // A double-click on the row of the PR opens it in the review window.
    package func doubleClick(_ pr: PRKey) { choose(.openInBifrost, for: pr) }

    // The button in the tab bar. No row is ever selected, so the window opens as from the menu bar.
    package func openWindow() { links.openWindow(nil) }

    package var windowTip: String { ReviewWindowText.tip(key: links.windowKey()) }

    // A choice of the row menu, or a button of the row. It acts only while the item applies to
    // the row of now.
    package func choose(_ item: ReviewsMenuItem, for pr: PRKey) {
        // It's greyed out.
        if let row = row(pr), !isEnabled(item, row) { return }
        guard menuItems(pr)?.contains(item) == true, let row = row(pr) else { return }
        if let command = ReviewsMenu.command(item, row) {
            return item == .discardMerge ? discardMerge(command) : links.run(command)
        }
        switch item {
        case .openInBifrost: links.openWindow(pr)
        case .openOnGitHub: openOnGitHub(pr)
        case .showInLog: links.showInLog(pr)
        case .openSession:
            if let session = links.session(pr) { links.openChat(session.sessionId) }
        // Approve needs the click of the user (approve(_:click:)).
        case .approve: break
        case .comment, .requestChanges:
            // One that Bifrost 1.7 or older left on GitHub can only be finished there.
            if row.offersDraft {
                openOnGitHub(pr)
            } else {
                links.openReview(pr, .findings)
            }
        case .seeReview: links.openReview(pr, .findings)
        case .seeText: links.openReview(pr, .text)
        case .answerClaude: links.openReview(pr, .proposals)
        case .discardChanges: discard(pr)
        // Those are commands.
        case .review, .fullReview, .tryAgain, .remove, .cancelReview, .stopSession, .pause,
            .endPause, .handleNow, .handleCopilot, .resolveNow, .pushMerge, .discardMerge, .cancel,
            .dropUpdates, .clear:
            break
        }
    }

    // Discard changes: Bifrost's own dialog names the files first, and only Discard
    // discards them. Cancel changes nothing. A discard that can't run, or a copy with no change
    // now, shows why in the error line.
    private func discard(_ pr: PRKey) {
        let links = links
        error = nil
        discarding = Task { [weak self] in
            let check = await links.changesToDiscard(pr)
            guard case .files(let files) = check else {
                self?.error = check.message
                return
            }
            guard await links.confirm(Self.discardConfirm(files)) else { return }
            let outcome = await links.discard(pr, UserClick())
            if let message = outcome.message { self?.error = message }
        }
    }

    // Discard merge asks first too, as nothing brings the merge back. The command has the commit
    // of the merge you were asked about, so it leaves one that came since alone.
    private func discardMerge(_ command: ReviewsCommand) {
        discarding = Task { [links] in
            if await links.confirm(Self.discardMergeConfirm) { links.run(command) }
        }
    }

    // As the page of the merge asks it.
    nonisolated package static let discardMergeConfirm = ConfirmText(
        title: MergeText.discardTitle, body: MergeText.discards,
        confirm: ReviewsMenuItem.discardMerge.label)

    // The most file names that the confirm of Discard changes shows.
    nonisolated package static let discardNames = 5

    // The confirm of Discard changes, with the names of the files.
    nonisolated package static func discardConfirm(_ files: [String]) -> ConfirmText {
        let count = files.count
        let shown = files.prefix(discardNames)
        var names = shown.dropLast().joined(separator: ", ")
        if count > discardNames {
            names += (names.isEmpty ? "" : ", ") + (shown.last ?? "")
            names += " and \(count - discardNames) more"
        } else if let last = shown.last {
            names += names.isEmpty ? last : " and \(last)"
        }
        let title =
            count == 1 ? "Discard the changes in 1 file?" : "Discard the changes in \(count) files?"
        return ConfirmText(
            title: title,
            body: "Not on GitHub, and this can't be undone: \(names). Files that git ignores are "
                + "kept.",
            confirm: "Discard")
    }

    // Show the row menu of the PR at the point (screen coordinates) over the window.
    package func showMenu(_ pr: PRKey, at point: NSPoint, in window: NSWindow) {
        guard let menu = menu() else { return }
        ReviewsMenu.show(pr, model: self, at: .point(point), in: window, menu: menu)
    }

    // Approve the PR with the click of the user: the button or the item of the menu. It acts only
    // while the row of now offers Approve and the approval of the PR has no progress. When the row
    // has a check (ReviewRow.approveCheck), Approve only opens the agent's findings in the review
    // window, or the PR on GitHub for an old Approve draft there, and writes nothing. It opens the
    // window too when a plain approval would leave out something the user did. Else the task starts
    // in the click, so the row shows Approving at once and a second click finds the progress. A
    // refusal has a line of its own (RefusedApprovals), also when the panel is gone by then.
    package func approve(_ pr: PRKey, click: UserClick) {
        guard let row = row(pr), isEnabled(.approve, row) else { return }
        switch row.approveCheck {
        case .findings?, .summary?:
            links.openReview(pr, .findings)
            return
        case .draft?:
            openOnGitHub(pr)
            return
        case nil:
            break
        }
        guard let approver = links.approver() else { return }
        error = nil
        links.refused.clear(pr)
        approval = Task.immediate { [links] in
            do throws(ApproveRefusal) {
                try await approver.approve(pr, click: click)
            } catch {
                if error == .hasMoreToSend || error == .draftWaits {
                    links.openReview(pr, error == .draftWaits ? .text : .findings)
                    return
                }
                links.refused.add(pr, error)
            }
        }
    }

    // MARK: - Merge

    // The Merge button of the PR's row, or nil when the row doesn't offer one.
    package func mergeOffer(_ pr: PRKey) -> MergeOffer? {
        guard case .mine(_, .readyToMerge(let offer))? = row(pr)?.state else { return nil }
        return offer
    }

    // True when the Merge button acts now: the row offers a merge, no merge of the PR runs, and
    // none waits for the poll that shows it (MergeFlow.isBusy).
    package func canMerge(_ pr: PRKey) -> Bool {
        mergeOffer(pr) != nil && links.merger()?.isBusy(pr) != true
    }

    // The Merge button: open the PR in the review window with the merge sheet over it. What can be
    // merged and how is only decided there, so the row can't offer a method that isn't allowed.
    package func merge(_ pr: PRKey) {
        guard canMerge(pr) else { return }
        links.openReview(pr, .merge)
    }

    // True while a refresh that the user asked for runs: the Refresh icon turns.
    package var isRefreshing: Bool { snapshot.phase == .on && snapshot.refreshing }

    package func refresh() {
        links.run(.refresh)
    }

    package func openSettings() {
        links.openSettings()
    }

    package func closeError() {
        error = nil
    }

    // Open the PR in the browser: only its https address on github.com. A failure shows in the
    // error line.
    func openOnGitHub(_ pr: PRKey) {
        let opener = opener
        opening = Task { [weak self] in
            do throws(ActionRefusal) {
                try await opener.openPullRequest(pr)
            } catch {
                self?.error = error.message
            }
        }
    }

    // MARK: - The display clock

    // Take the time of now, ask for new time texts, and tick.
    func start() {
        advance()
    }

    // The body is in no frame now, so the tick stops.
    func stop() { timer.stop() }

    private func advance() {
        now = wallNow()
        links.refreshTimes()
        timer.start(after: Self.tick) { [weak self] in self?.advance() }
    }

    #if DEBUG
    // The task of the display clock, or nil. A test waits for it.
    var tickTask: Task<Void, Never>? { timer.task }
    #endif
}
