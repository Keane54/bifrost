// What the review window shows (docs/behaviour/review-window.md): the list and the pull request
// that's open. Its files are a page of their own (FilesPage). The page asks the services through
// its links and never changes GitHub, and a new list never touches the pull request that's open.
import BifrostFoundation
import BifrostReviews
import BifrostWindows
import Foundation
import Observation

package enum ReviewSection: Sendable, CaseIterable {
    case overview, feedback, files, checks

    package var title: String {
        switch self {
        case .overview: "Overview"
        case .feedback: "Feedback"
        case .files: "Files"
        case .checks: "Checks"
        }
    }
}

// The list as the services know it now.
package struct ReviewList: Sendable, Equatable {
    package var phase: ReviewsSnapshot.Phase
    package var queue: PRQueue
    // Why the last look at GitHub failed.
    package var problem: GitHubError?
    package var lastPoll: Date?
    package var isRefreshing: Bool
    // Who's signed in, once GitHub has said so.
    package var account: String?
    // How long a snooze lasts, in seconds.
    package var snooze: TimeInterval

    package init(
        phase: ReviewsSnapshot.Phase, queue: PRQueue = PRQueue(), problem: GitHubError? = nil,
        lastPoll: Date? = nil, isRefreshing: Bool = false, account: String? = nil,
        snooze: TimeInterval = 3600
    ) {
        self.phase = phase
        self.queue = queue
        self.problem = problem
        self.lastPoll = lastPoll
        self.isRefreshing = isRefreshing
        self.account = account
        self.snooze = snooze
    }
}

// What the page asks for. Each link does nothing by itself, so a test gives only what it needs.
@MainActor
package final class ReviewPageLinks {
    // It reads observed values, so the list follows them.
    package var list: @MainActor () -> ReviewList = { ReviewList(phase: .off) }
    package var run: @MainActor (ReviewsCommand) -> Void = { _ in }
    // The one you left last, if Bifrost knows.
    package var lastOpened: @MainActor () -> PRKey? = { nil }
    // You had it open, and saw everything that was said in it until then.
    package var opened: @MainActor (PRKey, Date) -> Void = { _, _ in }
    // nil: there's nothing to open it with, and the menus show that.
    package var openOnGitHub: (@MainActor (PRKey) -> Void)?
    // What opens the agent's session in the main window. nil: it has none.
    package var openSession: @MainActor (PRKey) -> (@MainActor () -> Void)? = { _ in nil }
    // The session of the agent's work on it, and what brings that into this window. seat is nil:
    // it only opens in the main one.
    package var session: @MainActor (PRKey) -> PageSession? = { _ in nil }
    package var seat: SessionSeat?
    // Opens the trust step of a repository there. nil: there's no main window.
    package var openTrust: (@MainActor (RepoName) -> Void)?
    // What opens the Event log there at what went wrong with the pull request. nil: nothing did.
    package var showInLog: @MainActor (PRKey) -> (@MainActor () -> Void)? = { _ in nil }
    package var openSettings: @MainActor () -> Void = {}
    // Whether an agent could fix the failing CI of the pull request if you turned that on, the way
    // to that setting, and what ran on its newest commits, oldest first.
    package var offersCIFix: @MainActor (PRKey) -> Bool = { _ in false }
    package var openCISetting: @MainActor () -> Void = {}
    package var commitChecks: @MainActor (PRKey) async throws -> [CommitChecks] = { _ in
        throw CancellationError()
    }
    // The log of a failed job of GitHub Actions, with why it failed.
    package var checkLog: @MainActor (PRKey, JobID) async throws -> CheckLog = { _, _ in
        throw CancellationError()
    }
    // What runs the failed jobs again, or nothing while Bifrost isn't watching GitHub. nil: it's
    // switched off, so it isn't offered.
    package var rerunner: (@MainActor () -> RerunFlow?)?
    // Fix with Huginn. nil: no agent can start here, or Bifrost isn't watching GitHub.
    package var fixer: @MainActor () -> CheckFixer? = { nil }
    // True in a build that starts no agent and can't write to GitHub.
    package var readsOnly = false
    // How it is on GitHub, and everything that's been said in it.
    package var head: @MainActor (PRKey) async throws -> PRHead = { _ in throw CancellationError() }
    package var talk: @MainActor (PRKey) async throws -> FullPR = { _ in throw CancellationError() }
    // The last ones, which outlive the window.
    package var kept = KeptFacts()
    // How you like to read code, and what you've changed about it.
    package var choices: @MainActor () -> ReviewChoices = { ReviewChoices() }
    package var keep: @MainActor (ReviewChoices) -> Void = { _ in }
    // You've reviewed it before, so there's something to compare with.
    package var hasReview: @MainActor (PRKey) -> Bool = { _ in false }
    // What's saved of your own review, and a change to it.
    package var saved: @MainActor (PRKey) -> SavedReview = { _ in SavedReview() }
    package var type: @MainActor (PRKey, (inout SavedReview) -> Void) -> Void = { _, _ in }
    package var copy: @MainActor (String) -> Void = { _ in }
    // Whether its repository has been copied to this Mac, and the copying.
    package var hasCopy: @MainActor (PRKey) async -> Bool = { _ in true }
    package var copyRepository: @MainActor (PRKey) async throws -> Void = { _ in }
    // How far the copying is, or nil while it waits for its turn, and the end of it for everybody.
    package var copyProgress: @MainActor (PRKey) -> CloneProgress? = { _ in nil }
    package var cancelCopy: @MainActor (PRKey) -> Void = { _ in }
    // The copying before anybody needs it, and whether it may start now.
    package var canCopyAhead: @MainActor (PRKey) -> Bool = { _ in false }
    package var copyAhead: @MainActor (PRKey) async throws -> Void = { _ in }
    // Its commits brought here, its comparison, and the diff of one file.
    package var now: @MainActor (PRKey, PRHead) async throws -> PRNow = { _, _ in
        throw CancellationError()
    }
    package var compare: @MainActor (PRNow, ReviewScope) async throws -> Comparison = { _, _ in
        throw CancellationError()
    }
    package var diff: @MainActor (PRKey, ChangedFile, Comparison) async throws -> FileDiff = {
        _, _, _ in throw CancellationError()
    }
    // One commit of it by itself, and how much that changes.
    package var compareCommit: @MainActor (PRKey, NewCommit) async throws -> Comparison = {
        _, _ in throw CancellationError()
    }
    package var commitSize: @MainActor (PRKey, NewCommit) async throws -> DiffStat = { _, _ in
        throw CancellationError()
    }
    // What changed in the file since you viewed it, and every place a text is at.
    package var diffSince:
        @MainActor (PRKey, ChangedFile, ViewedMark) async throws -> ViewedDiff = { _, _, _ in
            throw CancellationError()
        }
    package var find: @MainActor (PRKey, String, Comparison) async throws -> FindAnswer = {
        _, _, _ in throw CancellationError()
    }
    // Where the lines of saved comments are in the comparison. nil: they've changed.
    package var move: @MainActor (PRKey, [Anchor], Comparison) async throws -> [Anchor?] = {
        _, _, _ in throw CancellationError()
    }
    // A new flow of the agent's proposals. nil: there are none.
    package var proposals: @MainActor (PRKey) -> ProposalsFlow? = { _ in nil }
    // A fix as the commit that would be pushed on that head, and another message for its commit,
    // which gives back why it couldn't, or nil.
    package var fix:
        @MainActor (PRKey, HeldChange, PRHead) async throws -> Result<FixShown, FixProblem> = {
            _, _, _ in throw CancellationError()
        }
    package var rewordFix: @MainActor (PRKey, CommitID, String) async -> String? = { _, _, _ in
        nil
    }
    // The resolved merge that waits for the pull request, what it changes, and whether it's still
    // asked if Bifrost goes on pushing those by itself.
    package var merge: @MainActor (PRKey) -> WaitingMerge? = { _ in nil }
    package var mergeShown: @MainActor (PRKey, WaitingMerge) async throws -> MergeShown = {
        _, _ in throw CancellationError()
    }
    package var asksAboutPushes: @MainActor () -> Bool = { false }
    // Something of the agent's runs on the pull request, so its merge can't go or be thrown away.
    package var isBusy: @MainActor (PRKey) -> Bool = { _ in false }
    // Whether a fix can go from here, by itself or in your draft, or back to the agent, and whether
    // a resolved merge can be pushed. Off in a build that only reads, the trial build too.
    package var sendsFixes = false
    // The logins of whoever has been asked to look at the commit already, by a round or by you.
    package var askedAlready: @MainActor (PRKey, CommitID) -> Set<String> = { _, _ in [] }
    // What you said when you dismissed findings in the repository, and changing it.
    package var rules: @MainActor (RepoName) -> [ReviewRule] = { _ in [] }
    package var changeRules: @MainActor ((inout ReviewRules) -> Void) -> Void = { _ in }
    // What's wrong with the draft of the pull request, if anything is.
    package var draftTrouble: @MainActor (PRKey) -> DraftTrouble? = { _ in nil }
    // What the agent is doing about the pull request. nil: there's no agent to ask.
    package var agent: @MainActor (PRKey) -> AgentFacts? = { _ in nil }
    // The sheet that submits the draft. nil: there's nothing to submit it with.
    package var submission:
        (@MainActor (PRKey, SubmitFacts, ComparisonShown?) -> SubmitModel?)?
    // What updates the branch, or nothing while Bifrost isn't watching GitHub. nil: it's switched
    // off, so it isn't offered.
    package var updater: (@MainActor () -> BranchFlow?)?
    // What merges a pull request, or nothing while Bifrost isn't watching GitHub, and the merge
    // that its row in My PRs offers now, with what that says about the checks. nil: it's switched
    // off, so the way to merge is GitHub.
    package var merger: (@MainActor () -> MergeFlow?)?
    package var mergeOffer: @MainActor (PRKey) -> (offer: MergeOffer, note: String?)? = { _ in
        nil
    }
    // The card of Explain. It outlives the window, as two runs share a folder.
    package var explain: ExplainModel?
    // Makes your draft ready for review, and edits or deletes a comment you've sent, or nothing
    // while Bifrost isn't watching GitHub. nil: it's switched off, so none of it is offered.
    package var ownChanges: (@MainActor () -> OwnChanges?)?

    package init() {}
}

@MainActor
@Observable
package final class ReviewPage {
    // The time between two looks at the clock, for "40m ago".
    nonisolated package static let tick = Duration.seconds(30)
    // How long the rows are held under a pointer that doesn't move any more.
    nonisolated package static let holdTime = Duration.seconds(10)

    package let links: ReviewPageLinks
    package private(set) var pr: PRKey?
    package var section = ReviewSection.overview {
        didSet {
            // Also when it's the one you came from.
            closePage()
            wanted = nil
            marked = nil
            if section != oldValue {
                writing.dropFocus()
                findings.wentElsewhere()
            }
            if showsFiles { files.loadOnce() }
        }
    }
    // Whether the files can be seen. Everything that depends on it asks here.
    package var showsFiles: Bool { section == .files && !isPageOpen && !showsTable }
    package var showsChecks: Bool { section == .checks && !isPageOpen && !showsTable }
    // The page of a fix or of a resolved merge covers whichever of the four you came from, and one
    // commit covers Files.
    package var isPageOpen: Bool { fixes.isOpen || merge.isOpen || steps.isOpen }
    package func closePage() {
        fixes.close()
        merge.close()
        steps.close()
    }
    // One at a time. Another one that's open would hide it, and it'd come up once that closes.
    package func open(fix id: CardID) {
        merge.close()
        steps.close()
        fixes.open(id)
    }
    package func openMerge() {
        fixes.close()
        steps.close()
        merge.openPage()
    }
    // path: a file of it to go to.
    package func show(commit: NewCommit, at path: String? = nil) {
        section = .files
        steps.show(commit, at: path)
    }
    package var search = ""
    // Only the ones of a repository, or only the new ones.
    package var repo: RepoName?
    package var onlyNew = false
    // You asked for the table of all pull requests.
    package var wantsTable = false
    // The table takes the whole window, also while nothing is open. An empty list says why instead.
    package var showsTable: Bool {
        let list = links.list()
        return (wantsTable || pr == nil) && list.phase == .on && !list.queue.rows.isEmpty
    }
    package private(set) var now: Date
    package let zone: TimeZone
    // What GitHub says about the pull request that's open, and its files.
    package let facts: PRFacts
    package let files: FilesPage
    package let writing: ReviewWriting
    package let findings: ReviewFindings
    package let notes: ReviewNotes
    let proposals: PageProposals
    package let fixes: ReviewFixes
    package let questions: ReviewQuestions
    package let sent: SentComments
    package let ready: ReadyForReview
    package let merge: ReviewMerge
    package let steps: CommitSteps
    let talkFolds = TalkFolds()
    let sheetRoom = SheetRoom()
    package let suggestion: CISuggestion
    package let logs: CheckLogs
    package let rerun: RerunModel
    package let agentFix: AgentFix
    // Which list the panel at the right of the code shows, whether it's there, and the button for
    // that. What a line of it wants from Feedback is wanted.
    package var panelTab = PanelTab.conversations
    package var showsPanel = false
    @ObservationIgnored package var togglePanel: () -> Void = {}
    var wanted: ReviewGoal?
    // Where M went last (ReviewPage+Walk.swift).
    @ObservationIgnored var lastStop: ReviewWalk.Last?
    // What the sheet of Apply all took you to, until you go somewhere else.
    var marked: CardID?
    // Whether the list beside the code is there, and the button that shows and hides it.
    package var showsFileList = true
    @ObservationIgnored package var toggleFiles: () -> Void = {}
    // Whether every panel is away for the code, and the button for that.
    package var showsOnlyCode = false
    @ObservationIgnored package var toggleOnlyCode: () -> Void = {}
    // Opens the sheet of your review, as the button in the bar does.
    @ObservationIgnored package var submitReview: () -> Void = {}
    // The same sheet, to ask somebody to look again.
    @ObservationIgnored package var requestReview: () -> Void = {}
    // Gives the focus to the code, once a text box is done with it.
    @ObservationIgnored package var focusCode: () -> Void = {}
    // Opens the sheet of Update branch.
    @ObservationIgnored package var updateBranch: () -> Void = {}
    // The same for Ready for review.
    @ObservationIgnored package var makeReady: () -> Void = {}
    // Opens the sheet of Apply all.
    @ObservationIgnored package var applyAll: () -> Void = {}
    // Opens a pull request with the sheet of Merge over it, and the one that was after it in the
    // list then, as a merged one leaves the list.
    @ObservationIgnored package var mergePR: (PRKey) -> Void = { _ in }
    var afterMerge: (pr: PRKey, next: PRKey?)?
    // What you've written for the commit of a merge, from one sheet to the next.
    @ObservationIgnored var mergeWords: [PRKey: [MergeMethod: MergeMessage]] = [:]

    // The session you've opened here for each pull request. The agent's next one doesn't come up
    // by itself.
    package internal(set) var openSessions: [PRKey: SessionID] = [:]
    // Where it sits now, and whether there's room for it at the side.
    var sessionPlace = SessionPlace()
    // It's taking in what you say.
    package var sessionListens = false
    // Why Discuss couldn't put the finding in the session.
    var sessionTrouble: String?
    // Draws the session at once, and gives it the keys.
    @ObservationIgnored package var showSession: () -> Void = {}
    @ObservationIgnored package var focusSession: () -> Void = {}
    // A test waits for it.
    @ObservationIgnored package var putting: Task<Void, Never>?

    // The row of the open pull request when it was opened, for when it leaves the list.
    private var openedRow: PRQueueRow?
    // The window is in front, so what's up is what you see.
    @ObservationIgnored package var isFront = false {
        didSet { if oldValue, !isFront { saw() } }
    }
    // When the conversations that were up while the window was in front last had been read.
    @ObservationIgnored private var seen: Date?
    // The groups you've folded or opened yourself.
    private var folds: [PRGroup: Bool] = [:]
    // The list as it was when the pointer came over it.
    private var held: PRQueue?
    @ObservationIgnored private var movedAt: Date?
    @ObservationIgnored private let holdTimer: TimerSlot

    @ObservationIgnored private let wallNow: () -> Date
    @ObservationIgnored private let timer: TimerSlot

    package init(
        links: ReviewPageLinks, clock: any Clock<Duration>, now: @escaping () -> Date,
        zone: TimeZone = .current
    ) {
        self.links = links
        wallNow = now
        self.now = now()
        self.zone = zone
        facts = PRFacts(links: links, clock: clock, now: now)
        files = FilesPage(links: links, facts: facts, clock: clock)
        writing = ReviewWriting(links: links, files: files, facts: facts)
        findings = ReviewFindings(links: links, files: files, facts: facts, writing: writing)
        notes = ReviewNotes(links: links, files: files, writing: writing, findings: findings)
        proposals = PageProposals(links: links, files: files, facts: facts)
        fixes = ReviewFixes(
            links: links, files: files, facts: facts, writing: writing, proposals: proposals,
            clock: clock)
        questions = ReviewQuestions(links: links, proposals: proposals, facts: facts)
        sent = SentComments(links: links, files: files, facts: facts, writing: writing)
        ready = ReadyForReview(links: links, files: files, facts: facts)
        merge = ReviewMerge(links: links, files: files, facts: facts)
        steps = CommitSteps(links: links, files: files)
        suggestion = CISuggestion(links: links, files: files, facts: facts, fixes: fixes)
        logs = CheckLogs(links: links, files: files, facts: facts)
        rerun = RerunModel(links: links, files: files, facts: facts, clock: clock)
        agentFix = AgentFix(links: links, files: files, facts: facts)
        timer = TimerSlot(clock: clock)
        holdTimer = TimerSlot(clock: clock)
        writing.isCovered = { [weak self] place in
            guard let self else { return false }
            return isExplained(place) || notes.isWriting(at: place)
        }
        logs.isInSight = { [weak self] in self?.showsChecks ?? false }
        facts.onHead = { [weak self] in self?.tryAgain() }
        facts.order = { [weak self] in self?.readsAhead ?? [] }
        facts.onAhead = { [weak self] in self?.files.ahead.goOn() }
    }

    // GitHub has answered again, so what couldn't be read on this Mac before is tried once more.
    private func tryAgain() {
        files.tryAgain()
        findings.tryAgain()
        notes.tryAgain()
        steps.tryAgain()
    }

    // MARK: - The window

    package func start() {
        now = wallNow()
        facts.start()
        timer.start(after: Self.tick) { [weak self] in self?.start() }
    }

    package func stop() {
        closeExplain()
        closePage()
        writing.left()
        writing.stop()
        fixes.stop()
        notes.left()
        sent.left()
        logs.clear()
        rerun.clear()
        timer.stop()
        holdTimer.stop()
        facts.stop()
        files.stop()
        files.ahead.stop()
        left()
    }

    private func saw() {
        if let at = facts.talk?.at { seen = at }
    }

    // You leave the one that's open. What came in while you were in another app isn't seen by that,
    // nor is anything when its conversations never got here.
    private func left() {
        if isFront { saw() }
        if let pr, let seen { links.opened(pr, seen) }
        seen = nil
    }

    // MARK: - The list

    package var list: ReviewList { links.list() }

    // The list as it's drawn. It's read for every heading and for every row the pointer comes to,
    // so it's only worked out again when something in ShownQueue is different.
    package var queue: PRQueue {
        let shown = ShownQueue(
            all: links.list().queue, merged: merged, held: held, repo: repo, onlyNew: onlyNew,
            open: pr, search: search)
        return keptQueue.value(for: shown, make: \.queue)
    }
    @ObservationIgnored private(set) var keptQueue = Kept<ShownQueue, PRQueue>()

    // Everything the drawn list depends on, for whoever follows it.
    struct ListSeen: Sendable, Equatable {
        var list: ReviewList
        var queue: PRQueue
        var folded: Set<PRGroup>
        var pr: PRKey?
        var search: String
        var repo: RepoName?
        var onlyNew: Bool
        var unsent: [PRKey: QueueRow.Unsent]
        var newCommits: NewCommits?
        var now: Date
    }

    var listSeen: ListSeen {
        ListSeen(
            list: list, queue: queue, folded: Set(PRGroup.allCases.filter(isFolded)), pr: pr,
            search: search, repo: repo, onlyNew: onlyNew, unsent: unsent,
            newCommits: files.newCommits, now: now)
    }

    // What you've written and haven't sent, of the ones in the list that have any.
    var unsent: [PRKey: QueueRow.Unsent] {
        var all: [PRKey: QueueRow.Unsent] = [:]
        for row in links.list().queue.rows { all[row.id] = QueueRow.Unsent(links.saved(row.id)) }
        return all
    }

    package func showAll() {
        search = ""
        repo = nil
        onlyNew = false
    }

    // The pointer came over the list, moved there, or left it. One that's only parked there doesn't
    // keep new pull requests from you.
    package func pointer(isOverList: Bool) {
        guard isOverList else {
            holdTimer.stop()
            held = nil
            return
        }
        let now = wallNow()
        if held != nil, let movedAt, now.timeIntervalSince(movedAt) < 1 { return }
        movedAt = now
        if held == nil { held = links.list().queue }
        holdTimer.start(after: Self.holdTime) { [weak self] in self?.held = nil }
    }

    // The row under the pointer, or none. One it rests on is read ahead.
    package func pointer(isOn row: String?) {
        facts.point(at: row.flatMap { id in
            queue.rows.first { PRListController.id($0.id) == id }?.id
        })
    }

    // The quiet groups start folded, unless the open pull request is in there. A search shows
    // what it finds.
    package func isFolded(_ group: PRGroup) -> Bool {
        guard search.isEmpty else { return false }
        if let isFolded = folds[group] { return isFolded }
        guard group.startsFolded else { return false }
        return !(queue.groups.first { $0.id == group }?.rows.contains { $0.id == pr } ?? false)
    }

    // What's read ahead: every group that's open, whatever you search for. One of the quiet ones
    // that's only open for the pull request you're in doesn't count.
    private var readsAhead: [PRQueueRow] {
        links.list().queue.groups.filter { !(folds[$0.id] ?? $0.id.startsFolded) }.flatMap(\.rows)
    }

    package func fold(_ group: PRGroup) { folds[group] = !isFolded(group) }

    // The pull requests in the order they're drawn, without the folded ones.
    private var order: [PRKey] {
        queue.groups.filter { !isFolded($0.id) }.flatMap(\.rows).map(\.id)
    }

    package func neighbour(_ step: Int) -> PRKey? {
        let order = order
        guard let pr, let at = order.firstIndex(of: pr) else {
            if step > 0, let next = nextAfterMerge, order.contains(next) { return next }
            return step > 0 ? order.first : order.last
        }
        return order.indices.contains(at + step) ? order[at + step] : nil
    }

    // MARK: - The pull request

    // One that has left the list keeps its title and author. What the list said about its state is
    // old by then.
    package var row: PRQueueRow? {
        guard let pr else { return nil }
        if let row = links.list().queue[pr] { return row }
        var row = openedRow
        row?.mark = nil
        row?.isWorking = false
        return row
    }

    // What its checks add up to: from GitHub just now, or else from the list.
    package var checkMark: PRQueueRow.Mark? {
        guard let head = facts.head?.value else { return row?.mark }
        return switch CIState(head.read.checks) {
        case .failing: .failed
        case .running: .running
        case .passed: .passed
        case nil: listedChecks.flatMap { _ in row?.mark }
        }
    }

    // The window came up with nothing open yet: the one you left, or else the first that needs you.
    // It waits for the list when there's none.
    package func openFirst() {
        guard pr == nil else { return }
        let queue = links.list().queue
        if let first = links.lastOpened().flatMap({ queue[$0] }) ?? queue.first {
            open(first.id)
        }
    }

    package func open(_ new: PRKey) {
        wantsTable = false
        guard new != pr else { return }
        left()
        // What became of its merge has been on the page.
        if let pr { links.merger?()?.clear(pr) }
        closeExplain()
        // Another one starts at Overview. Whatever leads to a place in it goes there after this.
        section = .overview
        fixes.showInCard(nil)
        lastStop = nil
        writing.left()
        notes.left()
        sent.left()
        sessionTrouble = nil
        pr = new
        talkFolds.start(new)
        openedRow = links.list().queue[new] ?? queue[new]
        facts.open(new)
        files.open(new)
        writing.opened()
        findings.opened()
        notes.opened()
        sent.opened()
        ready.opened()
        proposals.renew()
        questions.opened()
        steps.opened()
        logs.clear()
        rerun.clear()
    }

    // What an approval needs (FilesPage).
    package var comparisonShown: ComparisonShown? { files.comparisonShown }

    // MARK: - The sheet

    // Why it can't be opened, for the button and the menu item to say. nil: it can.
    package var whyNoSubmit: String? {
        if pr == nil { return "no pull request open" }
        if links.submission == nil { return "off in this version" }
        return links.list().account == nil ? "waiting for your GitHub account" : nil
    }
    package var canSubmit: Bool { whyNoSubmit == nil }
    // The same as a tip of its own.
    package var submitHold: String? {
        whyNoSubmit.map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    // The sheet's model, or nil while the comparison or the conversations aren't here.
    package func submission() -> SubmitModel? {
        guard let pr, let facts = writing.submitFacts else { return nil }
        return links.submission?(pr, facts, comparisonShown)
    }

    // MARK: - The code size

    package var codeSize: Double {
        let sizes = ReviewChoices.codeSizes
        return min(max(files.choices.codeSize, sizes.lowerBound), sizes.upperBound)
    }

    package func zoom(_ step: ZoomStep) {
        let sizes = ReviewChoices.codeSizes
        files.choices.codeSize =
            switch step {
            case .zoomIn: min(codeSize + 1, sizes.upperBound)
            case .zoomOut: max(codeSize - 1, sizes.lowerBound)
            case .reset: ReviewChoices.usualCodeSize
            }
    }
}
