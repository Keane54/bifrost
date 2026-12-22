// The Review panel (docs/behaviour/reviews.md, "The Review panel"; PanelID.reviewDraft) for one
// To review row. It has two forms, and it shows one of them at a time:
// - The findings form (ReviewFindingsPanel.swift): the user reads the result of a review round,
//   edits, dismisses and ticks its findings, edits the summary, and then comments, requests
//   changes or approves. The flow (FindingsFlow) reads only what's on this Mac at the open.
// - The draft form: a pending review that an older Bifrost left on GitHub, as it is there now. The
//   user finishes it on GitHub, or deletes it here. The flow (DraftFlow) reads it at the open and
//   again before the delete.
//
// - Comment or Request changes on a row (or in its menu), Approve on a finding above a nit, and See
//   Claude's review open the findings form. They open the draft form for a row whose result is
//   such a pending review.
// - While the panel is open for that PR and shows what the row offers, or an action runs, a
//   second open of the same form only brings it forward, and the action and its result stay. What
//   you typed, ticked or dismissed is on disk (ReviewFiles), so it's there again after a close or
//   a restart. Text of an earlier review shows above the form until you delete it (EarlierText).
//   See your text on a row opens the panel on just that text, when the row offers no review.
// - When Reviews stops (Watch GitHub off), the panel closes.
// - While the user has a pending review on GitHub, whoever made it, the findings form sends
//   nothing. A strip says so, with the way to it.
// - The delete of a draft always asks first (Keep draft, or the button again in the strip), as it
//   can't be undone and Bifrost can't tell who wrote what in it.
// - While a review of the PR may have gone and no read has settled it (ReviewWrites.waitsForPoll),
//   no button of the findings form acts, and a strip above the footer says why, so the panel
//   explains itself however you got there. When GitHub has a new review that may be that one, the
//   strip also has the two answers that end the wait (isUnclear).
// - An action that worked closes the panel. A refusal shows in the error line, and the text stays.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostSessions
import Observation
import SwiftUI

@MainActor
@Observable
package final class ReviewDraftPanels: PanelBodiesPart {
    nonisolated package static let nothingText = "Nothing to review right now."
    nonisolated package static let loadingText = "Loading the draft from GitHub\u{2026}"
    nonisolated package static let notOpenedText = "Bifrost couldn't open the draft."
    nonisolated package static let lockedText =
        "You can't change this draft right now. The row in the Reviews panel shows why."
    nonisolated package static let draftText =
        "This pending review is on GitHub. Bifrost doesn't change it: edit and submit it there, or "
        + "delete it."
    nonisolated package static let notOpenedFindingsText = "Bifrost couldn't open Claude's review."
    nonisolated package static let pendingText =
        "Pending review on GitHub. Submit or delete it before submitting this one."
    nonisolated package static let differsText = FindingsRefusal.differs.message
    nonisolated package static let uncheckedText =
        "Your review was submitted, but Bifrost hasn't checked it on GitHub yet. Click Refresh to "
        + "check."
    nonisolated package static let lockedFindingsText =
        "You can't send this review right now, its row in the Reviews panel shows why."

    // The form of the last open: the draft on GitHub, or the findings on this Mac.
    enum Form {
        case draft, findings
        // No review: only the texts the user typed on an earlier one.
        case kept
    }

    // The PR of the panel, or nil.
    package private(set) var pr: PRKey?
    // The form of the last open. The placeholder of an open that failed follows it.
    private(set) var form = Form.draft
    // The flow of the draft form, or nil while Reviews doesn't run or the findings form shows.
    package private(set) var flow: DraftFlow?
    // The flow of the findings form, or nil while Reviews doesn't run or the draft form shows.
    package private(set) var findings: FindingsFlow?
    // True while the Nits row of the findings form is open. Each open closes it.
    package private(set) var nitsOpen = false
    // The findings whose text the user is editing, by ID. Each open starts with none.
    package private(set) var editing: Set<String> = []
    // True while the delete of the draft waits for the confirm.
    package private(set) var confirmsDelete = false
    // The reason of the open or of the last action that didn't work, until the user closes it.
    package private(set) var error: String? {
        didSet {
            errorLinks = false
            errorReloads = false
            if error == nil { errorMayHaveChanged = false }
        }
    }
    // True when the error line links to the PR on GitHub, where the next step is.
    package private(set) var errorLinks = false
    // True when the error line can load the draft again, because it changed on GitHub.
    package private(set) var errorReloads = false
    // True when the error line is about a write that GitHub may have acted on, so it already says
    // as much as the wait strip would, in its own words.
    private var errorMayHaveChanged = false

    @ObservationIgnored package let links: ReviewsPanelLinks
    @ObservationIgnored private let look: PanelLook
    @ObservationIgnored private var host: NSView?
    // The last open or action. A test waits for it.
    @ObservationIgnored package private(set) var task: Task<Void, Never>?

    package init(links: ReviewsPanelLinks, look: PanelLook) {
        self.links = links
        self.look = look
    }

    var style: PanelStyle {
        PanelStyle(metrics: look.metrics, transparency: look.panelTransparency)
    }

    // Open the panel for the pending review of the PR on GitHub. While the panel is open for the PR
    // and its flow runs an action or shows the draft that the row offers, the open only brings it
    // forward. Else a new flow reads the draft from GitHub. An action of an earlier flow goes on to
    // its end (a write is never cut), and its result no longer shows.
    package func open(_ pr: PRKey) {
        if pr == self.pr, let flow, flow.busy || flow.isCurrent {
            links.openPanel(.reviewDraft)
            return
        }
        self.pr = pr
        form = .draft
        findings = nil
        nitsOpen = false
        editing = []
        confirmsDelete = false
        error = nil
        let flow = links.makeDraftFlow()
        self.flow = flow
        links.openPanel(.reviewDraft)
        guard let flow else {
            error = DraftRefusal.notOffered.message
            return
        }
        read(flow, pr)
    }

    // Load the draft again after it changed on GitHub.
    package func startAgain() {
        guard let flow, let pr, !flow.busy else { return }
        confirmsDelete = false
        error = nil
        read(flow, pr)
    }

    private func read(_ flow: DraftFlow, _ pr: PRKey) {
        task = Task { [weak self] in
            do throws(DraftRefusal) {
                try await flow.open(pr)
            } catch {
                guard let self, self.flow === flow else { return }
                self.error = error.message
            }
        }
    }

    // Open the panel on Claude's findings of the PR. While the panel shows the findings of the PR
    // that the row offers, or an action of the findings form runs, the open only brings it forward:
    // the Nits row, the action and its result stay. Else a new flow shows the result of the round
    // as the user left it, which is on this Mac, so the open reads nothing from GitHub. An action
    // of an earlier flow goes on to its end, and its result no longer shows.
    package func openFindings(_ pr: PRKey) {
        if pr == self.pr, let findings, findings.busy || findings.isCurrent {
            links.openPanel(.reviewDraft)
            return
        }
        self.pr = pr
        form = .findings
        flow = nil
        confirmsDelete = false
        error = nil
        nitsOpen = false
        editing = []
        let findings = links.makeFindingsFlow()
        self.findings = findings
        links.openPanel(.reviewDraft)
        guard let findings else {
            error = FindingsRefusal.notOffered.message
            return
        }
        do throws(FindingsRefusal) {
            try findings.open(pr)
        } catch {
            self.error = error.message
            errorLinks = error.linksToGitHub
        }
    }

    // Open the panel on the texts the user typed on an earlier review of the PR, for a row that
    // offers no review now, as after a push. An action of an earlier flow goes on to its end, and
    // its result no longer shows.
    package func openKept(_ pr: PRKey) {
        self.pr = pr
        form = .kept
        flow = nil
        findings = nil
        nitsOpen = false
        editing = []
        confirmsDelete = false
        error = nil
        links.openPanel(.reviewDraft)
    }

    // MARK: - What the panel shows

    // The row of the PR in the To review tab of now, or nil.
    var row: ReviewRow? {
        guard let pr else { return nil }
        return links.snapshot().toReview.first { $0.id == pr }
    }

    // True when the row no longer offers the draft (an unknown result, a round, a draft that went,
    // Reviews off), while no action of the panel runs.
    package var isLocked: Bool {
        guard let flow, flow.shown != nil, !flow.busy else { return false }
        return row?.offersDraft != true
    }

    // True while a review write of the PR may have gone and no poll after it has shown the true
    // state on GitHub (ReviewWrites.waitsForPoll). No button of the panel acts then.
    var waitsForPoll: Bool {
        guard let pr else { return false }
        return links.writes()?.waitsForPoll(pr) == true
    }

    // True while only the user can end that wait (ReviewWrites.isUnclear): the strip has the
    // buttons.
    package var isUnclear: Bool {
        guard let pr else { return false }
        return links.writes()?.isUnclear(pr) == true
    }

    // Why nothing can be sent or kept for the PR (ReviewFiles.shut), or nil.
    private var shut: SavedReview.Shut? { pr.flatMap { files?.shut($0) } }

    // The strip above the footer of the findings form: why nothing can go now, with whether the way
    // on is on GitHub, or nil. While the error line is about a write that GitHub may have acted on,
    // that line already explains it, and two takes on it would only disagree.
    package var stopText: (text: String, linksToGitHub: Bool)? {
        guard let findings, findings.shown != nil, !findings.busy else { return nil }
        if let shut { return error == shut.message ? nil : (shut.message, true) }
        if isUnclear { return (FindingsRefusal.unclear.message, true) }
        if let submitted = findings.submitted {
            if error != nil && errorMayHaveChanged { return nil }
            return submitted.differs ? (Self.differsText, true) : (Self.uncheckedText, false)
        }
        if waitsForPoll {
            if error != nil && errorMayHaveChanged { return nil }
            return (FindingsRefusal.unknown.message, false)
        }
        if findingsLocked { return (Self.lockedFindingsText, false) }
        if hasNewCommits { return (FindingsRefusal.headMoved.message, false) }
        return row?.pendingOnGitHub == true ? (Self.pendingText, true) : nil
    }

    // The author pushed since the review, so the findings only read: their lines are lines of the
    // commit the agent saw.
    private var hasNewCommits: Bool { row?.state == .toReview(.newCommits) }

    // Delete draft acts while a draft shows, no action runs and the row offers the draft.
    package var canDelete: Bool {
        guard let flow, flow.shown != nil, !flow.busy else { return false }
        return !isLocked
    }

    // The files of what you typed, while Reviews runs.
    private var files: ReviewFiles? { links.writes()?.files }

    // True while a form shows, so there's a review that the earlier texts aren't in.
    var showsForm: Bool { flow?.shown != nil || findings?.shown != nil }

    // The texts you typed on an earlier review of this PR.
    package var earlier: [String] {
        pr.flatMap { files?[$0].earlierTexts(besides: findings?.run) } ?? []
    }

    // Delete those texts.
    package func deleteEarlier() {
        guard let pr else { return }
        let shown = findings?.run
        files?.type(pr) { $0.deleteEarlier(besides: shown) }
    }

    // What's in the draft of a PR that this panel shows no review of, as after a merge.
    package var draftTexts: [String] {
        guard let pr, !showsForm, let draft = files?[pr].draft, !draft.isSpent else { return [] }
        return draft.texts
    }

    // False while a submission holds a part of the draft, as that may not have gone, and with
    // nothing in it that this Bifrost can read.
    package var canDeleteDraft: Bool {
        guard let pr, let review = files?[pr] else { return false }
        var rest = review.draft
        rest.delete()
        return review.submissionCount == nil && rest != review.draft
    }

    // Delete the draft.
    package func deleteDraft() {
        guard let pr, canDeleteDraft else { return }
        files?.type(pr) { $0.draft.delete() }
    }

    // What the panel says when it couldn't read the text it had saved for this PR, or nil.
    package var unreadableText: String? {
        guard let pr, let name = files?.unreadable(pr) else { return nil }
        return "Bifrost couldn't read the text it had saved for this pull request, so it kept the "
            + "file as \(name). If you sent a review from here, check GitHub before you send it "
            + "again."
    }

    // MARK: - What the findings form shows

    // True when the row no longer offers the findings that the form shows (a round, a newer mark
    // of Claude, an answer that changed the row, Reviews off), while no action of the form runs.
    package var findingsLocked: Bool {
        guard let findings, findings.shown != nil, !findings.busy else { return false }
        return row?.findingsPanel != true || !findings.isCurrent
    }

    // Comment, Request changes and Approve act while the findings show, no action runs, the form
    // is not locked, the PR has no new commits, the user has no pending review on GitHub, and no
    // review of the form runs, waits for a read or is there already.
    package var canPost: Bool {
        guard let findings, findings.canEdit else { return false }
        return !findingsLocked && !hasNewCommits && row?.pendingOnGitHub != true && posting == nil
            && shut == nil
    }

    // The review of the write of the PR while it runs and the findings form shows, or nil
    // (ReviewWrites). Its progress takes the place of the three buttons.
    package var posting: ReviewVerdict? {
        guard let pr, findings?.shown != nil,
            case .running(let review)? = links.writes()?.progress(pr)
        else { return nil }
        return review
    }

    // The indexes of the findings above a nit, as the form lists them: the bugs, then the minor
    // findings, each in the order of the result.
    package var findingRows: [Int] {
        guard let found = findings?.shown?.findings else { return [] }
        return [FindingKind.bug, .minor].flatMap { kind in
            found.indices.filter { found[$0].kind == kind }
        }
    }

    // The indexes of the nits, in the order of the result. They show under the Nits row.
    package var nitRows: [Int] {
        guard let found = findings?.shown?.findings else { return [] }
        return found.indices.filter { found[$0].kind == .nit }
    }

    // The line above the three buttons: what a button posts now. It counts the ticked findings,
    // and a summary that is all white space counts as no summary. The note about the checks of an
    // older target follows it, as Approve is one of the buttons.
    package var postHint: String {
        [postedNow, row?.checksNote ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private var postedNow: String {
        guard let findings, findings.shown != nil else { return "" }
        let count = findings.ticked.count
        let summary = !findings.summary.trimmed().isEmpty
        let ticks = count == 1 ? "the finding you ticked" : "the \(count) findings you ticked"
        switch (count > 0, summary) {
        case (false, false): return "Approve will post just your approval, with no comment."
        case (true, false): return "Your review will include \(ticks)."
        case (false, true): return "Your review will include the summary."
        case (true, true): return "Your review will include the summary and \(ticks)."
        }
    }

    // The finding at the index as the user left it.
    func saved(_ index: Int) -> SavedFinding? {
        guard let found = findings?.run?.findings, found.indices.contains(index) else { return nil }
        return found[index]
    }

    // The text of the finding at the index, as the review sends it.
    func findingText(_ index: Int) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.saved(index)?.current.body ?? "" },
            set: { [weak self] text in self?.findings?.edit(index, text) })
    }

    // Start or end the edit of a finding.
    package func toggleEdit(_ index: Int) {
        guard let id = saved(index)?.id else { return }
        if editing.remove(id) == nil { editing.insert(id) }
    }

    // Take a finding off the list, or bring it back.
    package func dismiss(_ index: Int, _ dismissed: Bool) {
        findings?.dismiss(index, dismissed)
        if let id = saved(index)?.id { editing.remove(id) }
    }

    // The tick of the finding at the index of the mark.
    func ticked(_ index: Int) -> Binding<Bool> {
        Binding(
            get: { [weak self] in self?.findings?.ticked.contains(index) == true },
            set: { [weak self] on in
                guard let findings = self?.findings else { return }
                if on {
                    findings.ticked.insert(index)
                } else {
                    findings.ticked.remove(index)
                }
            })
    }

    // The summary that the user types in the findings form.
    var findingSummary: Binding<String> {
        Binding(
            get: { [weak self] in self?.findings?.summary ?? "" },
            set: { [weak self] text in self?.findings?.summary = text })
    }

    // Open or close the Nits row.
    package func toggleNits() {
        nitsOpen.toggle()
    }

    // The text of the confirm strip.
    package var confirmText: String {
        let count = flow?.shown?.comments.count ?? 0
        let comments = count == 1 ? "1 comment" : "\(count) comments"
        return "Delete this pending review and its \(comments) from GitHub? You can't undo this."
    }

    // MARK: - The actions

    // Delete the draft on GitHub. The first click only asks.
    package func delete(click: UserClick) {
        guard canDelete, let flow else { return }
        guard confirmsDelete else {
            confirmsDelete = true
            return
        }
        error = nil
        // The action starts in the click, so the flow is busy before a second click can come.
        task = Task.immediate { [weak self] in
            let refusal: DraftRefusal?
            do throws(DraftRefusal) {
                try await flow.discard(click: click)
                refusal = nil
            } catch {
                refusal = error
            }
            guard let self, self.flow === flow else { return }
            confirmsDelete = false
            if let refusal {
                error = refusal.message
                errorMayHaveChanged = refusal.mayHaveChanged
                errorReloads = refusal == .edited
            } else {
                links.closePanel(.reviewDraft)
            }
        }
    }

    // Approve in the findings form: the ticked findings and the summary go with the approval,
    // and with nothing ticked and no summary it is a plain approval with no text.
    package func approveFindings(click: UserClick) {
        guard canPost, let findings else { return }
        runFindings(findings) { () async throws(FindingsRefusal) in
            try await findings.approve(click: click)
        }
    }

    // Comment or Request changes in the findings form: one review write of the ticked findings
    // and the summary with the event.
    package func sendFindings(_ event: DraftEvent, click: UserClick) {
        guard canPost, let findings else { return }
        runFindings(findings) { () async throws(FindingsRefusal) in
            try await findings.send(event, click: click)
        }
    }

    // The user looked on GitHub: the review from here is there, so the panel closes as after a send
    // that worked, or it isn't, so the form opens again.
    package func checkedOnGitHub(isThere: Bool, click: UserClick) {
        guard isUnclear, let findings else { return }
        error = nil
        findings.checked(isThere: isThere, click: click)
        if isThere { links.closePanel(.reviewDraft) }
    }

    // Keep draft: the user does not confirm the delete.
    package func keepDraft() {
        confirmsDelete = false
    }

    package func closeError() {
        error = nil
    }

    // Open the PR of the panel on GitHub.
    package func openOnGitHub() {
        guard let pr else { return }
        task = Task { [weak self, links] in
            do throws(ActionRefusal) {
                try await links.openOnGitHub(pr)
            } catch {
                self?.error = error.message
            }
        }
    }

    // Run an action of the findings form. One that worked closes the panel. After a refusal the
    // form stays as it was. The result of a flow of an earlier open does not show. The action
    // starts in the click, so the form is busy and shows its progress before a second click can
    // come.
    private func runFindings(
        _ findings: FindingsFlow,
        _ action: @escaping @MainActor () async throws(FindingsRefusal) -> Void
    ) {
        error = nil
        task = Task.immediate { [weak self] in
            let refusal: FindingsRefusal?
            do throws(FindingsRefusal) {
                try await action()
                refusal = nil
            } catch {
                refusal = error
            }
            guard let self, self.findings === findings else { return }
            if let refusal {
                error = refusal.message
                errorMayHaveChanged = refusal.mayHaveChanged
                errorLinks = refusal.linksToGitHub
            } else {
                links.closePanel(.reviewDraft)
            }
        }
    }

    // Reviews stopped: the panel closes, and the flows go, because a flow holds the closed store.
    // The store saves what you typed as it closes. An action that runs goes on to its end, and its
    // result does not show.
    package func reviewsStopped() {
        let open = pr != nil || host != nil
        pr = nil
        flow = nil
        findings = nil
        nitsOpen = false
        editing = []
        confirmsDelete = false
        error = nil
        if open { links.closePanel(.reviewDraft) }
    }

    // MARK: - PanelBodiesPart

    package func body(for panel: PanelID) -> NSView? {
        guard panel == .reviewDraft else { return nil }
        if let host { return host }
        let host = NSHostingView(rootView: ReviewDraftPanel(panels: self))
        host.sizingOptions = []
        self.host = host
        return host
    }

    // The PR of the panel after its title.
    package func titleSuffix(for panel: PanelID) -> String? {
        guard panel == .reviewDraft, let pr else { return nil }
        return "\(pr.repo) #\(pr.number)"
    }

    // The panel closed: the flows go. What you typed is on disk for the next open.
    package func releaseBody(for panel: PanelID) {
        guard panel == .reviewDraft else { return }
        host = nil
        pr = nil
        flow = nil
        findings = nil
        nitsOpen = false
        editing = []
        confirmsDelete = false
        error = nil
    }
}

// The body of the Review panel: the findings form, the draft form, or a line in their place.
// The error line stays at the bottom for both forms.
struct ReviewDraftPanel: View {
    let panels: ReviewDraftPanels

    var body: some View {
        let style = panels.style
        VStack(alignment: .leading, spacing: 0) {
            if let findings = panels.findings, let shown = findings.shown {
                ReviewFindingsBody(panels: panels, findings: findings, shown: shown, style: style)
            } else if let flow = panels.flow, let shown = flow.shown {
                draft(flow, shown, style)
            } else {
                // Also when an open fails, what the user typed is there to copy.
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: style.points(4)) {
                        if let placeholder { Text(placeholder).foregroundStyle(style.dim) }
                        EarlierText(panels: panels, style: style)
                    }
                    .padding(.horizontal, style.points(12))
                    .padding(.vertical, style.points(8))
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            if let error = panels.error {
                ErrorLineView(text: error, metrics: style.metrics, link: errorLink) {
                    panels.closeError()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
    }

    private var errorLink: ErrorLink? {
        if panels.errorReloads { return ErrorLink("Load new draft") { panels.startAgain() } }
        return panels.errorLinks
            ? ErrorLink("Open on GitHub") { panels.openOnGitHub() } : nil
    }

    // The open of the findings form reads nothing, so it never loads: with no findings shown,
    // it failed.
    private var placeholder: String? {
        guard panels.pr != nil else { return ReviewDraftPanels.nothingText }
        switch panels.form {
        case .kept:
            return panels.earlier.isEmpty && panels.draftTexts.isEmpty
                ? ReviewDraftPanels.nothingText : nil
        case .findings: return ReviewDraftPanels.notOpenedFindingsText
        case .draft:
            return panels.error == nil
                ? ReviewDraftPanels.loadingText : ReviewDraftPanels.notOpenedText
        }
    }

    @ViewBuilder
    private func draft(_ flow: DraftFlow, _ shown: DraftFlow.Shown, _ style: PanelStyle)
        -> some View
    {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: style.points(4)) {
                EarlierText(panels: panels, style: style)
                SuggestionLine(recommendation: shown.recommendation, why: shown.why)
                NoteBox(note: shown.note, style: style)
                Text(ReviewDraftPanels.draftText)
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Self.label("Summary", style)
                PlainBox(
                    text: shown.draft.body.isEmpty ? "No summary." : shown.draft.body, style: style)
                Self.label("Comments (\(shown.comments.count))", style)
                if shown.comments.isEmpty {
                    Text("No comments in this draft.").foregroundStyle(style.dim)
                }
                ForEach(shown.comments) { CommentBox(comment: $0, style: style) }
            }
            .padding(.horizontal, style.points(12))
            .padding(.vertical, style.points(8))
        }
        if panels.confirmsDelete { confirmStrip(style) }
        if panels.isLocked {
            Self.strip(style) { Text(ReviewDraftPanels.lockedText).foregroundStyle(style.dim) }
        }
        DraftFooter(panels: panels, style: style)
    }

    // A label of a part of a form: the text in capitals, in the small dim font.
    static func label(_ text: String, _ style: PanelStyle) -> some View {
        Text(text.uppercased())
            .font(style.font(10))
            .foregroundStyle(style.dim)
            .padding(.top, style.points(8))
    }

    private func confirmStrip(_ style: PanelStyle) -> some View {
        Self.strip(style) {
            Text(panels.confirmText).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: style.points(8))
            Button("Keep draft") { panels.keepDraft() }
                .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                .focusable(false)
            Button("Delete draft") { panels.delete(click: UserClick()) }
                .buttonStyle(RowButtonStyle(tone: .tinted(.red), style: style))
                .disabled(!panels.canDelete)
                .focusable(false)
        }
    }

    // A strip of a form under its scroll view: a row with a line of the panel edge colour on top.
    static func strip(_ style: PanelStyle, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: style.points(6)) { content() }
            .padding(.horizontal, style.points(12))
            .padding(.vertical, style.points(6))
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
    }

    // The colour of a recommendation and of an event: green, amber or red.
    static func tone(_ recommendation: Recommendation) -> RowTone {
        switch recommendation {
        case .approve: .green
        case .comment: .amber
        case .requestChanges: .red
        }
    }
}

// Above both forms: the texts you typed on an earlier review of the PR, as text to copy with a
// button that deletes them, and the line about a file of typed text that Bifrost couldn't read.
// Without a form your draft is there too. None of it goes into a review.
struct EarlierText: View {
    let panels: ReviewDraftPanels
    let style: PanelStyle

    static let label = "Earlier text"
    static let hint = "You typed this on an earlier review. It isn't in this one."
    // With no review below it.
    static let hintAlone = "You typed this on an earlier review of this pull request."
    static let delete = "Delete earlier text"
    static let draftLabel = "Unsent draft"
    static let draftHint = "You wrote this for a review of this pull request and didn't send it."
    static let deleteDraft = "Delete draft"

    var body: some View {
        if let text = panels.unreadableText {
            Text(text).foregroundStyle(style.dim).fixedSize(horizontal: false, vertical: true)
        }
        if !panels.draftTexts.isEmpty {
            texts(
                panels.draftTexts, Self.draftLabel, Self.draftHint,
                delete: panels.canDeleteDraft ? Self.deleteDraft : nil
            ) { panels.deleteDraft() }
        }
        if !panels.earlier.isEmpty {
            texts(
                panels.earlier, Self.label, panels.showsForm ? Self.hint : Self.hintAlone,
                delete: Self.delete
            ) { panels.deleteEarlier() }
        }
    }

    @ViewBuilder
    private func texts(
        _ texts: [String], _ label: String, _ hint: String, delete: String?,
        _ action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: style.points(8)) {
            ReviewDraftPanel.label(label, style)
            Spacer(minLength: 0)
            if let delete {
                Button(delete, action: action)
                    .buttonStyle(.plain)
                    .underline()
                    .foregroundStyle(style.dim)
                    .focusable(false)
            }
        }
        Text(hint)
            .font(style.font(11))
            .foregroundStyle(style.dim)
            .fixedSize(horizontal: false, vertical: true)
        ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
            PlainBox(text: text, style: style)
        }
    }
}

// A text of the panel that can only be copied, in a box. Its line breaks stay.
struct PlainBox: View {
    let text: String
    let style: PanelStyle

    var body: some View {
        Text(verbatim: text)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, style.points(8))
            .padding(.vertical, style.points(6))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.35))
            .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
    }
}

// The footer of the draft form: Delete draft, then Open on GitHub on the right.
struct DraftFooter: View {
    let panels: ReviewDraftPanels
    let style: PanelStyle

    var body: some View {
        ReviewDraftPanel.strip(style) {
            Button("Delete draft\u{2026}") { panels.delete(click: UserClick()) }
                .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                .disabled(!panels.canDelete || panels.confirmsDelete)
                .focusable(false)
            Spacer(minLength: style.points(8))
            Button("Open on GitHub") { panels.openOnGitHub() }
                .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                .focusable(false)
        }
    }
}

// One comment of the draft: the place, "Added by you", the last lines of the diff hunk and the
// text.
private struct CommentBox: View {
    let comment: ShownComment
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: style.points(8)) {
                Text(verbatim: comment.place)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if comment.yours { Text("Added by you").foregroundStyle(style.dim) }
            }
            .padding(.horizontal, style.points(8))
            .padding(.vertical, style.points(2))
            .background(Color.white.opacity(0.04))
            if !comment.hunk.isEmpty {
                Text(verbatim: comment.hunk.joined(separator: "\n"))
                    .font(.system(size: style.points(11), design: .monospaced))
                    .foregroundStyle(style.dim)
                    .lineLimit(nil)
                    .padding(.horizontal, style.points(8))
                    .padding(.vertical, style.points(4))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.4))
            }
            Text(verbatim: comment.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, style.points(8))
                .padding(.vertical, style.points(4))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
        .padding(.bottom, style.points(4))
    }
}

// A text area of the Reviews panels: plain text of many lines, in the look of the text fields of
// the panels, with a placeholder while it is empty.
struct ReviewTextArea: View {
    @Binding var text: String
    let placeholder: String
    // The height of the area in lines.
    let lines: Int
    let style: PanelStyle

    var body: some View {
        TextEditor(text: $text)
            .font(style.font)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, style.points(2))
            .padding(.vertical, style.points(2))
            .frame(minHeight: style.points(Double(lines) * 17 + 8))
            .background(alignment: .topLeading) {
                if text.isEmpty && !placeholder.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(style.dim)
                        .padding(.horizontal, style.points(7))
                        .padding(.vertical, style.points(2))
                        .allowsHitTesting(false)
                }
            }
            .background(Color.black.opacity(0.35))
            .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
    }
}
