// The Reviews panel (docs/behaviour/reviews.md, "The panel"): the tabs and their counts, the
// flash, the bodies of each state of Reviews, the clicks, the row menu, the hint of the automatic
// comment handling and the display clock. The tests give the panel a snapshot of their own and
// record its commands, and a fake opener, so no test reaches GitHub or opens a browser.
import AppKit
import BifrostChat
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostWindows

// The services of the tests: the snapshot that the panel reads, and the calls of the panel.
@MainActor
@Observable
private final class Feed {
    // 2026-11-10 12:00:00 UTC, a Tuesday.
    nonisolated static let polled = Date(timeIntervalSince1970: 1_794_312_000)

    var snapshot = ReviewsSnapshot(phase: .on, lastPoll: Feed.polled)
    @ObservationIgnored var commands: [ReviewsCommand] = []
    @ObservationIgnored var chats: [String] = []
    @ObservationIgnored var sessions: [PRKey: SessionRow] = [:]
    @ObservationIgnored var timeRefreshes = 0
    @ObservationIgnored var settingsOpens = 0
}

// The wall time of the panel, which a test moves.
@MainActor
private final class Wall {
    var date = Feed.polled.addingTimeInterval(60)
}

@MainActor
private struct Parts {
    let feed = Feed()
    let opener = FakeOpener()
    let clock = ManualClock()
    let wall = Wall()
    let look = PanelLook()
    let menu: BifrostMenu
    let panels: ReviewsPanels

    init() {
        UITestApp.prepare()
        let links = ReviewsPanelLinks()
        let (feed, wall) = (feed, wall)
        links.snapshot = { feed.snapshot }
        links.run = { feed.commands.append($0) }
        links.refreshTimes = { feed.timeRefreshes += 1 }
        links.session = { feed.sessions[$0] }
        links.openChat = { feed.chats.append($0) }
        links.openSettings = { feed.settingsOpens += 1 }
        let menu = BifrostMenu(look: look, tooltips: TooltipController(), clock: ManualClock())
        // The menu bar of a test that runs at the same time does not close this menu.
        menu.appNotifications = NotificationCenter()
        menu.visibleFrame = { _ in NSRect(x: 0, y: 0, width: 1200, height: 800) }
        self.menu = menu
        panels = ReviewsPanels(
            links: links, opener: opener, look: look, menu: { menu }, clock: clock,
            now: { wall.date }, zone: .gmt)
    }

    func host() throws -> ReviewsHost {
        try #require(panels.body(for: .reviews) as? ReviewsHost)
    }

    func model() throws -> ReviewsPanelModel {
        try host().rootView.model
    }
}

private func key(_ text: String) throws -> PRKey {
    try #require(PRKey(text: text))
}

private func toReview(_ text: String, _ state: ToReviewState) throws -> ReviewRow {
    let pr = try key(text)
    return ReviewRow(
        id: pr, state: .toReview(state), repo: pr.repo.name, title: "Fix the parser",
        notes: ["user-a", "+12 \u{2212}3", "2h ago"],
        status: RowLabel(
            text: state == .newRequest ? "" : RowText.toReview(state, now: Feed.polled),
            tone: .plain, tip: nil))
}

// A finding of the kind with no place.
private func finding(_ kind: FindingKind) -> Finding {
    Finding(kind: kind, place: nil, body: "A point.", onDiff: false)
}

private func mine(_ text: String, _ claude: ClaudeState) throws -> ReviewRow {
    let pr = try key(text)
    return ReviewRow(
        id: pr, state: .mine(.pending, claude), repo: pr.repo.name, title: "Add the cache",
        review: RowText.status(.pending, cut: false), status: RowText.claude(claude))
}

// A row of Reviewed, or of Closed with a closure, for a PR with your verdict.
private func kept(
    _ text: String, _ verdict: ReviewVerdict = .approve, closure: PRClosure? = nil
) throws -> ReviewRow {
    let pr = try key(text)
    return ReviewRow(
        id: pr, state: closure.map { RowState.closed($0, verdict) } ?? RowState.reviewed(verdict),
        repo: pr.repo.name, title: "Add a retry",
        status: RowLabel(text: "You approved", tone: .plain, tip: nil))
}

// Seven Reviewed rows in the order the watcher gives them: 301 and 302 asked for changes, 303
// and 304 have comments, and 305 to 307 are approved.
private func reviewedRows() throws -> [ReviewRow] {
    let verdicts: [ReviewVerdict] = [
        .requestChanges, .requestChanges, .comment, .comment, .approve, .approve, .approve,
    ]
    return try verdicts.enumerated().map { index, verdict in
        try kept("owner-a/repo-d#\(301 + index)", verdict)
    }
}

// The PR numbers of the rows that the open tab's list draws, in order.
@MainActor
private func listedRows(_ model: ReviewsPanelModel) -> [Int] {
    model.listItems.compactMap { if case .row(let row) = $0 { row.id.number } else { nil } }
}

// The titles of the group headers that the open tab's list draws, with ", folded" after a folded
// one.
@MainActor
private func listedHeaders(_ model: ReviewsPanelModel) -> [String] {
    model.listItems.compactMap { item in
        guard case .header(_, let title, let open) = item else { return nil }
        return open ? title : "\(title), folded"
    }
}

// The first scroll view under the view, depth first: the one of a SwiftUI ScrollView.
@MainActor
private func firstScrollView(in view: NSView) -> NSScrollView? {
    for sub in view.subviews {
        if let scroll = sub as? NSScrollView { return scroll }
        if let found = firstScrollView(in: sub) { return found }
    }
    return nil
}

@MainActor
@Suite("the Reviews panel", .serialized, .testTimeLimit, .tags(.window))
struct ReviewsPanelTests {
    // The Trust needed strip lists each repository that needs trust by name, with the count of
    // its PRs. Its Trust button opens the trust panel for that repository, which asks Reviews
    // for a trust run in its clone. A run that does not open says why. With Reviews off, the
    // strip does not show.
    // A stop of Reviews (Watch GitHub off) closes the terminal of the trust panel, so its claude
    // gets SIGHUP, and closes the panel.
    @Test func aStopOfReviewsClosesTheTrustPanelAndEndsItsClaude() async throws {
        let p = Parts()
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let root = folder.realPath + "/repos"
        try FileManager.default.createDirectory(
            atPath: root + "/owner-a/repo-a", withIntermediateDirectories: true)
        let checked = try #require(
            await TrustRuns.check(
                folder: URL(filePath: root + "/owner-a/repo-a"),
                root: URL(filePath: root, directoryHint: .isDirectory)))
        let spawner = FakeSpawner()
        let ptys = PTYManager(
            claude: ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: NoRunner()),
            spawner: spawner)
        let closed = Recorder<PanelID>()
        p.panels.links.openTrustRun = { _ in
            try? await ptys.openTrust(checked, size: TerminalSize(cols: 100, rows: 30))
        }
        p.panels.links.closePanel = { closed.record($0) }
        let repo = try #require(RepoName("owner-a/repo-a"))
        p.panels.trust.open(repo)
        #expect(p.panels.trust.body(for: .trust) != nil)
        await p.panels.trust.opening?.value
        let terminal = try #require(p.panels.trust.terminal)
        expectEqual(terminal.state, .running)
        p.panels.trust.reviewsStopped()
        expectEqual(spawner.fakes.map(\.signals), [[.hangup]])
        expectEqual(terminal.state, .closed)
        #expect(p.panels.trust.terminal == nil)
        #expect(p.panels.trust.repo == nil)
        expectEqual(closed.values, [.trust])
    }

    // A close of the trust panel reads the trust one last time: a trust that the user gave just
    // before the close ends the trust step.
    @Test func aCloseOfTheTrustPanelReadsTheTrustOnce() async throws {
        let p = Parts()
        let repo = try #require(RepoName("owner-a/repo-a"))
        let reads = Recorder<RepoName>()
        let trusted = Recorder<RepoName>()
        p.panels.links.isTrusted = {
            reads.record($0)
            return true
        }
        p.panels.links.trusted = { trusted.record($0) }
        p.panels.trust.open(repo)
        _ = p.panels.trust.body(for: .trust)
        await p.panels.trust.opening?.value
        p.panels.trust.releaseBody(for: .trust)
        await p.panels.trust.lastRead?.value
        expectEqual(reads.values, [repo])
        expectEqual(trusted.values, [repo])
    }

    // A close of the trust panel with no trust that the read sees still ends the trust step:
    // Reviews gets the end, so the repository gets one start that claude judges.
    @Test func aCloseWithNoTrustEndsTheTrustStep() async throws {
        let p = Parts()
        let repo = try #require(RepoName("owner-a/repo-a"))
        let trusted = Recorder<RepoName>()
        let ended = Recorder<RepoName>()
        p.panels.links.isTrusted = { _ in false }
        p.panels.links.trusted = { trusted.record($0) }
        p.panels.links.trustStepEnded = { ended.record($0) }
        p.panels.trust.open(repo)
        _ = p.panels.trust.body(for: .trust)
        await p.panels.trust.opening?.value
        p.panels.trust.releaseBody(for: .trust)
        await p.panels.trust.lastRead?.value
        #expect(trusted.values.isEmpty)
        expectEqual(ended.values, [repo])
    }

    @Test func theTrustStripOpensTheTrustPanelOfItsRepository() async throws {
        let p = Parts()
        let a = try #require(RepoName("owner-b/repo-b"))
        let b = try #require(RepoName("owner-a/repo-a"))
        p.feed.snapshot.needsTrust = [a: 1, b: 3]
        let model = try p.model()
        expectEqual(model.trustRows.map(\.repo), [b, a])
        expectEqual(model.trustRows.map(\.waiting), [3, 1])
        expectEqual(ReviewsPanelModel.waitingText(1), "1 pull request waiting")
        expectEqual(ReviewsPanelModel.waitingText(3), "3 pull requests waiting")
        let opened = Recorder<PanelID>()
        let asked = Recorder<RepoName>()
        p.panels.links.openPanel = { opened.record($0) }
        p.panels.links.openTrustRun = {
            asked.record($0)
            return nil
        }
        model.trust(b)
        expectEqual(opened.values, [.trust])
        expectEqual(p.panels.trust.repo, b)
        await p.panels.trust.opening?.value
        expectEqual(asked.values, [b])
        expectEqual(p.panels.trust.problem, TrustPanels.openFailedText(b))
        #expect(p.panels.trust.body(for: .trust) != nil)
        #expect(p.panels.trust.body(for: .reviews) == nil)
        // The panel closes: the repository goes.
        p.panels.trust.releaseBody(for: .trust)
        #expect(p.panels.trust.repo == nil)
        p.feed.snapshot.phase = .off
        #expect(model.trustRows.isEmpty)
    }

    @Test func theTabsShowTheirCounts() async throws {
        let p = Parts()
        p.feed.snapshot.toReview = [
            try toReview("owner-a/repo-a#1", .waitingForYou),
            try toReview("owner-a/repo-a#2", .teamRequest),
            try toReview("owner-a/repo-b#3", .approvedByOthers),
        ]
        p.feed.snapshot.mine = [
            try mine("owner-a/repo-c#4", .waiting), try mine("owner-a/repo-c#5", .fork),
        ]
        let model = try p.model()
        #expect(model.showsTabs)
        #expect(model.count(.toReview) == 3 && model.count(.mine) == 2)
        #expect(model.tab == .toReview && model.body == .rows)
        expectEqual(model.rows(.toReview).map(\.id.number), [1, 2, 3])
        model.tab = .mine
        expectEqual(model.rows(model.tab).map(\.id.number), [4, 5])
        // A tab with no row says so.
        p.feed.snapshot.mine = []
        #expect(model.count(.mine) == 0 && model.body == .empty)
        expectEqual(ReviewsPanelModel.emptyText(for: .mine), "Nothing needs you here.")
    }

    // The bar has the four tabs in their order, each with the count of its rows.
    @Test func theFourTabsShowTheirCounts() async throws {
        let p = Parts()
        p.feed.snapshot.toReview = [
            try toReview("owner-a/repo-a#1", .waitingForYou),
            try toReview("owner-a/repo-a#2", .teamRequest),
        ]
        p.feed.snapshot.mine = [
            try mine("owner-a/repo-c#4", .waiting), try mine("owner-a/repo-c#5", .fork),
            try mine("owner-a/repo-c#6", .waiting),
        ]
        p.feed.snapshot.reviewed = try reviewedRows()
        p.feed.snapshot.closed = [
            try kept("owner-a/repo-d#311", closure: .merged),
            try kept("owner-a/repo-d#312", .comment, closure: .closed),
            try kept("owner-a/repo-d#313", .requestChanges, closure: .merged),
        ]
        let model = try p.model()
        expectEqual(ReviewsPanelModel.tabs, [.toReview, .mine, .reviewed, .closed])
        expectEqual(ReviewsPanelModel.tabs.map { model.count($0) }, [2, 3, 7, 3])
        model.tab = .closed
        #expect(model.body == .rows && listedRows(model) == [311, 312, 313])
        #expect(listedHeaders(model).isEmpty)
    }

    // Only For review and My PRs can turn red: Reviewed and Closed stay quiet with rows of every
    // verdict and closure, beside a For review row that flashes and a My PRs row that needs you.
    @Test func theNewTabsCountsAreNeverRed() async throws {
        let p = Parts()
        p.feed.snapshot.toReview = [try toReview("owner-a/repo-a#1", .newRequest)]
        p.feed.snapshot.mine = [try mine("owner-a/repo-c#4", .waitsForYou("Your change."))]
        p.feed.snapshot.reviewed = try reviewedRows()
        p.feed.snapshot.closed = [
            try kept("owner-a/repo-d#311", closure: .merged),
            try kept("owner-a/repo-d#312", .requestChanges, closure: .closed),
        ]
        let model = try p.model()
        expectEqual(ReviewsPanelModel.tabs.map { model.isHot($0) }, [true, true, false, false])
        let quiet = p.feed.snapshot.reviewed + p.feed.snapshot.closed
        #expect(quiet.allSatisfy { !model.flashes($0) })
    }

    // Reviewed shows each group under its header, in the order of the groups. A folded group
    // hides its rows from the list and still counts in the tab, and its header stays, so the tab
    // keeps its rows body with every group folded. The tests read the list the view draws.
    @Test func aFoldedGroupHidesItsRowsAndKeepsItsCount() async throws {
        let p = Parts()
        p.feed.snapshot.reviewed = try reviewedRows()
        let model = try p.model()
        model.tab = .reviewed
        let (changes, comments, approved) = (
            "Changes requested \u{00B7} 2", "Commented \u{00B7} 2", "Approved \u{00B7} 3"
        )
        // A header comes before the rows of its group.
        let first = try key("owner-a/repo-d#301")
        let firstTwo = Array(model.listItems.map(\.id).prefix(2))
        expectEqual(firstTwo, [.header(.requestChanges), .row(first)])
        expectEqual(listedHeaders(model), [changes, comments, approved])
        expectEqual(listedRows(model), Array(301...307))
        model.toggleGroup(.approve)
        #expect(model.isFolded(.approve) && !model.isFolded(.comment))
        expectEqual(listedHeaders(model), [changes, comments, "\(approved), folded"])
        expectEqual(listedRows(model), [301, 302, 303, 304])
        expectEqual(model.count(.reviewed), 7)
        model.toggleGroup(.requestChanges)
        model.toggleGroup(.comment)
        #expect(listedRows(model).isEmpty && listedHeaders(model).count == 3)
        #expect(model.body == .rows && model.showsClearStrip)
        model.toggleGroup(.approve)
        #expect(!model.isFolded(.approve) && listedRows(model) == [305, 306, 307])
        // Another tab's list has no groups.
        p.feed.snapshot.toReview = [try toReview("owner-a/repo-a#1", .teamRequest)]
        model.tab = .toReview
        #expect(listedHeaders(model).isEmpty && listedRows(model) == [1])
    }

    // Each fold goes to the link, which keeps it in ui-state.json, and a new body of the panel
    // starts with the folds that were kept.
    @Test func theFoldGoesToTheLink() async throws {
        let p = Parts()
        let saved = Recorder<Set<ReviewVerdict>>()
        p.panels.links.folded = { saved.values.last ?? [] }
        p.panels.links.setFolded = { saved.record($0) }
        p.feed.snapshot.reviewed = try reviewedRows()
        let model = try p.model()
        #expect(model.groups.allSatisfy { !model.isFolded($0.verdict) })
        model.toggleGroup(.approve)
        expectEqual(saved.values, [[.approve]])
        p.panels.releaseBody(for: .reviews)
        let next = try p.model()
        #expect(next !== model && next.isFolded(.approve) && !next.isFolded(.comment))
        next.toggleGroup(.approve)
        expectEqual(saved.values, [[.approve], []])
        p.panels.releaseBody(for: .reviews)
        await p.clock.waitUntilNoSleepers()
    }

    // Clear all asks first with the count of the rows the tab has now, and then clears only those
    // rows, so a row that a poll adds while the dialog is open stays. The strip and Clear all are
    // only on Reviewed and Closed.
    @Test func clearAllClearsOnlyTheCountedRows() async throws {
        let p = Parts()
        let rows = try reviewedRows()
        p.feed.snapshot.reviewed = rows
        let gate = TestGate()
        defer { gate.openAll() }
        let asked = Recorder<ConfirmText>()
        p.panels.links.confirm = { text in
            asked.record(text)
            await gate.pass()
            return true
        }
        let model = try p.model()
        #expect(!model.showsClearStrip)
        model.clearAll()
        #expect(model.clearing == nil && asked.values.isEmpty)
        model.tab = .reviewed
        #expect(model.showsClearStrip)
        expectEqual(ReviewsPanelModel.clearHint, "Kept until you clear them.")
        expectEqual(ReviewsPanelModel.clearAllText, "Clear all")
        model.clearAll()
        #expect(await gate.waitUntilHolding(1))
        p.feed.snapshot.reviewed.append(try kept("owner-a/repo-d#399"))
        gate.open()
        await model.clearing?.value
        let text = ConfirmText(
            title: "Clear 7 pull requests?",
            body: "They'll only come back if you review them again.", confirm: "Clear all")
        expectEqual(asked.values, [text])
        expectEqual(p.feed.commands, [.clear(rows.map(\.id))])
    }

    // Cancel clears nothing. Closed has its own confirm, here for one row.
    @Test func cancelClearsNothing() async throws {
        let p = Parts()
        p.feed.snapshot.closed = [try kept("owner-a/repo-d#307", closure: .merged)]
        let asked = Recorder<ConfirmText>()
        p.panels.links.confirm = { text in
            asked.record(text)
            return false
        }
        let model = try p.model()
        model.tab = .closed
        #expect(model.showsClearStrip)
        model.clearAll()
        await model.clearing?.value
        let text = ConfirmText(
            title: "Clear 1 pull request?", body: "They won't come back.", confirm: "Clear all")
        #expect(asked.values == [text] && p.feed.commands.isEmpty)
    }

    // A Reviewed or Closed row's menu has Open on GitHub, Open session while the PR has one, and
    // Clear, and the row has no buttons. Clear, from the menu or the x, sends only the clear of
    // its row: it opens nothing on GitHub and no chat. A plain click and Cmd+click work as on
    // the other tabs.
    @Test func theRowMenuOfAReviewedRowHasClear() async throws {
        let p = Parts()
        let reviewed = try kept("owner-a/repo-d#301")
        let merged = try kept("owner-a/repo-d#307", closure: .merged)
        p.feed.snapshot.reviewed = [reviewed]
        p.feed.snapshot.closed = [merged]
        let model = try p.model()
        expectEqual(model.menuItems(reviewed.id), [.openInBifrost, .openOnGitHub, .clear])
        expectEqual(model.menuItems(merged.id), [.openInBifrost, .openOnGitHub, .clear])
        expectEqual(ReviewsMenuItem.clear.label, "Clear")
        #expect(ReviewsMenu.buttons(reviewed).isEmpty && ReviewsMenu.buttons(merged).isEmpty)
        expectEqual(model.tip(.clear, reviewed), "Clear from Bifrost.")
        let session = SessionRow.test(sessionId: "bifrost-test-pr-301", state: .working)
        p.feed.sessions[reviewed.id] = session
        expectEqual(
            model.menuItems(reviewed.id), [.openInBifrost, .openOnGitHub, .openSession, .clear])
        model.choose(.clear, for: reviewed.id)
        model.choose(.clear, for: merged.id)
        expectEqual(p.feed.commands, [.clear([reviewed.id]), .clear([merged.id])])
        #expect(model.opening == nil && p.opener.calls.isEmpty && p.feed.chats.isEmpty)
        model.click(reviewed.id, command: false)
        expectEqual(p.feed.chats, ["bifrost-test-pr-301"])
        model.click(merged.id, command: true)
        await model.opening?.value
        expectEqual(p.opener.calls, [.browse("https://github.com/owner-a/repo-d/pull/307")])
        expectEqual(p.feed.commands.count, 2)
    }

    // Each new tab has its own text in place of its rows, and no Clear all strip.
    @Test func eachNewTabHasItsEmptyText() async throws {
        let p = Parts()
        let model = try p.model()
        let texts: [(ReviewsTab, String)] = [
            (.toReview, "Nothing needs you here."), (.mine, "Nothing needs you here."),
            (.reviewed, "Pull requests you've reviewed show here until you clear them."),
            (.closed, "Pull requests you've reviewed show here when they merge or close."),
        ]
        for (tab, text) in texts {
            model.tab = tab
            #expect(model.body == .empty && !model.showsClearStrip)
            expectEqual(ReviewsPanelModel.emptyText(for: tab), text)
        }
    }

    // A tight tab bar shows the time of the last check alone, then none. Refresh's tip then says
    // it, and says only Refresh before the first good poll.
    @Test func aTightBarMovesTheLastCheckToRefreshsTip() async throws {
        let p = Parts()
        let model = try p.model()
        #expect(model.lastChecked == "Last checked 12:00" && model.lastCheckedTime == "12:00")
        expectEqual(model.refreshTip(hidesLastChecked: false), "Refresh")
        expectEqual(model.refreshTip(hidesLastChecked: true), "Refresh. Last checked 12:00.")
        p.feed.snapshot.lastPoll = nil
        #expect(model.lastChecked == nil && model.lastCheckedTime == nil)
        expectEqual(model.refreshTip(hidesLastChecked: true), "Refresh")
    }

    // The size of a row in a panel of the width.
    private func size(_ row: ReviewRow, _ model: ReviewsPanelModel, width: CGFloat) -> CGSize {
        let view = ReviewRowView(
            model: model, row: row, first: true, rowFlash: false, style: model.style,
            clears: ItemFrames())
        return NSHostingController(rootView: view).sizeThatFits(
            in: CGSize(width: width, height: 1000))
    }

    // A row of each tab stays inside the panel at the width of the Fixed layout's column and in
    // the smallest frame, where the status and the buttons have a line of their own. A wide panel
    // keeps the two lines.
    @Test func aRowStaysInsideANarrowPanel() async throws {
        let model = try Parts().model()
        var draft = try toReview("owner-a/repo-a#482", .draftReady)
        draft.draft = .comment
        var changed = try kept("owner-a/repo-d#301")
        changed.notes = ["user-a", "reviewed 2h ago"]
        changed.since = RowLabel(text: "2 new commits", tone: .amber, tip: nil)
        var closed = try kept("owner-a/repo-d#307", closure: .merged)
        closed.review = RowLabel(text: "Merged", tone: .green, tip: nil)
        closed.notes = ["a-rather-long-user-name", "3d ago"]
        var asked = try mine("owner-a/repo-c#4", .proposals(proposals: 2, questions: 1))
        asked.reviewers = [Reviewer(name: "user-b", tone: .green)]
        asked.notes = ["Copilot: 2 more"]
        for row in [draft, asked, changed, closed] {
            let wide = size(row, model, width: 700)
            expectEqual(wide.width, 700)
            for width in [298, 198] as [CGFloat] {
                let narrow = size(row, model, width: width)
                expectEqual(narrow.width, width, "\(row.id) at \(width)")
                #expect(narrow.height > wide.height, "\(row.id) at \(width)")
            }
        }
    }

    // At no width does a row change its height while its text does: For review while a review goes
    // out, My PRs through the texts of the work that runs, and an age as it counts up.
    @Test func aRowKeepsItsHeightWhileItsTextChanges() async throws {
        let model = try Parts().model()
        let states: [ClaudeState] = [.queued, .fixing(3), .fixingCI, .resolvingConflicts]
        let working = try states.map { try mine("owner-a/repo-c#4", $0) }
        let ages = try ["just now", "5m ago", "12m ago", "3h ago", "20d ago"].map { age in
            var row = try toReview("owner-a/repo-a#1", .reviewing)
            row.notes = ["user-a", "+12 \u{2212}3", age]
            return row
        }
        let reviewed = try ["just now", "5m ago", "12m ago"].map { age in
            var row = try kept("owner-a/repo-d#301")
            row.notes = ["user-a", "reviewed \(age)"]
            return row
        }
        var heights = Set<CGFloat>()
        for rows in [working, ages, reviewed] {
            for width in stride(from: 200.0, through: 480, by: 5) {
                let sizes = Set(rows.map { size($0, model, width: width).height })
                expectEqual(sizes.count, 1, "\(rows[0].id) at \(width)")
                heights.formUnion(sizes)
            }
        }
        // Both forms were in it.
        expectEqual(heights.count, 2)
    }

    // The count of For review is red while a row flashes, and the count of My PRs while Claude
    // needs the user.
    @Test func theTabCountIsRedWhileARowFlashes() async throws {
        let p = Parts()
        p.feed.snapshot.toReview = [try toReview("owner-a/repo-a#1", .waitingForYou)]
        p.feed.snapshot.mine = [try mine("owner-a/repo-c#4", .waiting)]
        let model = try p.model()
        #expect(!model.isHot(.toReview) && !model.isHot(.mine))
        p.feed.snapshot.toReview.append(try toReview("owner-a/repo-a#2", .newRequest))
        #expect(model.isHot(.toReview) && !model.isHot(.mine))
        p.feed.snapshot.mine.append(
            try mine("owner-a/repo-c#5", .proposals(proposals: 2, questions: 0)))
        #expect(model.isHot(.mine))
        p.feed.snapshot.mine = [try mine("owner-a/repo-c#6", .waitsForYou("Your change."))]
        #expect(model.isHot(.mine))
    }

    // Reviewed and Closed show the rows of the snapshot, and a PR's row and menu are found in any
    // of the four tabs. Both tabs stay quiet, so their counts are never red, even beside a To
    // review row that flashes (user decision, 2026-12-07).
    @Test func theReviewedAndClosedTabsShowTheirRowsAndStayQuiet() async throws {
        let p = Parts()
        let reviewed = try kept("owner-a/repo-d#301")
        let merged = try kept("owner-a/repo-d#307", closure: .merged)
        p.feed.snapshot.toReview = [try toReview("owner-a/repo-a#1", .newRequest)]
        p.feed.snapshot.reviewed = [reviewed]
        p.feed.snapshot.closed = [merged]
        let model = try p.model()
        #expect(model.rows(.reviewed) == [reviewed] && model.rows(.closed) == [merged])
        #expect(model.count(.reviewed) == 1 && model.count(.closed) == 1)
        #expect(model.isHot(.toReview) && !model.isHot(.reviewed) && !model.isHot(.closed))
        #expect(model.row(reviewed.id) == reviewed && model.row(merged.id) == merged)
        expectEqual(model.menuItems(reviewed.id), [.openInBifrost, .openOnGitHub, .clear])
        expectEqual(model.menuItems(merged.id), [.openInBifrost, .openOnGitHub, .clear])
        model.tab = .reviewed
        expectEqual(model.body, .rows)
        p.feed.snapshot.reviewed = []
        #expect(model.body == .empty && model.row(reviewed.id) == nil)
    }

    // A new request that a failed check stops does not flash and does not make the count red: the
    // user cannot review it yet. When CI passes, it does both.
    @Test func aNewRequestWithFailingCIDoesNotFlashOrMakeTheCountRed() async throws {
        let p = Parts()
        var failing = try toReview("owner-a/repo-a#1", .newRequest)
        failing.ci = .failing
        failing.isStoppedByChecks = true
        p.feed.snapshot.toReview = [failing]
        let model = try p.model()
        #expect(!model.flashes(failing) && !model.isHot(.toReview))
        var passed = failing
        passed.ci = .passed
        passed.isStoppedByChecks = false
        p.feed.snapshot.toReview = [passed]
        #expect(model.flashes(passed) && model.isHot(.toReview))
        // Nor does a failure that stops nothing keep it quiet.
        var optional = passed
        optional.ci = .failing
        p.feed.snapshot.toReview = [optional]
        #expect(model.flashes(optional) && model.isHot(.toReview))
    }

    // Only a new request flashes, and only while the Row flash setting is on. The setting stops
    // the flash of the row, and the count of the tab stays red.
    @Test func rowFlashOffStopsTheFlash() async throws {
        let p = Parts()
        let new = try toReview("owner-a/repo-a#1", .newRequest)
        let waiting = try toReview("owner-a/repo-a#2", .waitingForYou)
        p.feed.snapshot.toReview = [new, waiting]
        let model = try p.model()
        #expect(model.flashes(new) && !model.flashes(waiting))
        p.feed.snapshot.rowFlash = false
        #expect(!model.flashes(new) && !model.flashes(waiting))
        #expect(model.isHot(.toReview))
    }

    // The host and each view in it take no focus and are not in the Tab loop of the window, so
    // the rows are not focusable.
    @Test func theRowsAreNotFocusable() async throws {
        let p = Parts()
        p.feed.snapshot.toReview = [
            try toReview("owner-a/repo-a#1", .newRequest),
            try toReview("owner-a/repo-b#3", .approvedByOthers),
        ]
        let host = try p.host()
        #expect(p.panels.body(for: .reviews) === host)
        #expect(p.panels.body(for: .settings) == nil)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(!host.acceptsFirstResponder && !host.canBecomeKeyView)
        window.makeFirstResponder(host)
        #expect(window.firstResponder !== host)
        var views: [NSView] = [host]
        var seen = 0
        while let view = views.popLast() {
            seen += 1
            #expect(!view.acceptsFirstResponder, "\(type(of: view))")
            #expect(!view.canBecomeKeyView, "\(type(of: view))")
            views += view.subviews
        }
        #expect(seen > 1)
        // Tab moves the focus to no view of the panel.
        window.selectNextKeyView(nil)
        let responder = window.firstResponder as? NSView
        #expect(responder == nil || responder?.isDescendant(of: host) == false)
    }

    // A plain click on a row with no session, or with a session that neither works nor needs the
    // user, does nothing: no chat, no browser and no command. A session that works opens.
    @Test func aClickOnARowWithNoSessionDoesNothing() async throws {
        let p = Parts()
        let pr = try key("owner-a/repo-a#1")
        p.feed.snapshot.toReview = [try toReview(pr.text, .reviewing)]
        let model = try p.model()
        model.click(pr, command: false)
        p.feed.sessions[pr] = SessionRow.test(sessionId: "bifrost-test-pr-1", state: .idle)
        model.click(pr, command: false)
        p.feed.sessions[pr] = SessionRow.test(sessionId: "bifrost-test-pr-1", state: .parked)
        model.click(pr, command: false)
        #expect(p.feed.chats.isEmpty && p.feed.commands.isEmpty)
        #expect(p.opener.calls.isEmpty && model.opening == nil)
        p.feed.sessions[pr] = SessionRow.test(sessionId: "bifrost-test-pr-1", state: .working)
        model.click(pr, command: false)
        p.feed.sessions[pr] = SessionRow.test(sessionId: "bifrost-test-pr-1", state: .needsYou)
        model.click(pr, command: false)
        expectEqual(p.feed.chats, ["bifrost-test-pr-1", "bifrost-test-pr-1"])
        // A PR with no row does nothing.
        model.click(try key("owner-a/repo-a#9"), command: false)
        expectEqual(p.feed.chats.count, 2)
    }

    // The round items: Review while a round can start (Try again on a failed row, as its
    // button), Cancel review for a review that waits, and Open session and Stop session while the
    // PR has a session that is not parked. Each goes to the rounds; Open session opens the chat.
    // A row whose round cannot start (CI fails, or Claude's draft is pending) has no Review.
    @Test func theRoundItemsGoToTheRounds() async throws {
        let p = Parts()
        let new = try key("owner-a/repo-a#1")
        let failed = try key("owner-a/repo-a#2")
        let queued = try key("owner-a/repo-a#3")
        let reviewing = try key("owner-a/repo-a#4")
        let blocked = try key("owner-a/repo-a#5")
        var newRow = try toReview(new.text, .newRequest)
        newRow.reviewable = true
        var failedRow = try toReview(failed.text, .failed("No result."))
        failedRow.reviewable = true
        p.feed.snapshot.toReview = [
            newRow, failedRow, try toReview(queued.text, .queued),
            try toReview(reviewing.text, .reviewing), try toReview(blocked.text, .waitingForYou),
        ]
        p.feed.sessions[reviewing] = SessionRow.test(
            sessionId: "bifrost-test-pr-4", state: .working)
        let model = try p.model()
        expectEqual(model.menuItems(new), [.openInBifrost, .openOnGitHub, .review, .pause])
        expectEqual(ReviewsMenu.buttons(newRow), [.review, .pause])
        // A new request that a failed check stops can't flash, so it has nothing to pause.
        var failingRow = newRow
        failingRow.ci = .failing
        failingRow.isStoppedByChecks = true
        failingRow.reviewable = false
        #expect(ReviewsMenu.buttons(failingRow).isEmpty)
        #expect(!ReviewsMenu.items(failingRow, hasSession: false).contains(.pause))
        expectEqual(model.menuItems(failed), [.openInBifrost, .openOnGitHub, .tryAgain])
        expectEqual(ReviewsMenu.buttons(failedRow), [.tryAgain])
        expectEqual(model.menuItems(queued), [.openInBifrost, .openOnGitHub, .cancelReview])
        expectEqual(
            model.menuItems(reviewing),
            [
                .openInBifrost, .openOnGitHub, .openSession, .stopSession,
            ])
        expectEqual(model.menuItems(blocked), [.openInBifrost, .openOnGitHub])
        #expect(ReviewsMenu.buttons(try toReview(blocked.text, .waitingForYou)).isEmpty)
        // A row that others approved has Remove on the left and the same Review on the right, and
        // only while a round can start.
        var approvedRow = try toReview(blocked.text, .approvedByOthers)
        expectEqual(ReviewsMenu.buttons(approvedRow), [.remove])
        approvedRow.reviewable = true
        expectEqual(ReviewsMenu.buttons(approvedRow), [.remove, .review])
        model.choose(.review, for: new)
        model.choose(.tryAgain, for: failed)
        model.choose(.cancelReview, for: queued)
        model.choose(.stopSession, for: reviewing)
        model.choose(.openSession, for: reviewing)
        // These items do not apply to these rows.
        model.choose(.review, for: blocked)
        model.choose(.review, for: failed)
        model.choose(.stopSession, for: new)
        expectEqual(
            p.feed.commands,
            [
                .review(new), .review(failed), .cancelReview(queued), .stopSession(reviewing),
            ])
        expectEqual(p.feed.chats, ["bifrost-test-pr-4"])
    }

    // Try again shows only where the same again can work. Elsewhere the ordinary way to start stays
    // in the menu, and a review keeps a button while something can put it right.
    @Test(arguments: NextStep.allCases)
    func tryAgainShowsOnlyWhereItCanHelp(step: NextStep) throws {
        let pr = try key("owner-a/repo-a#1")
        var review = try toReview(pr.text, .failed("A reason."))
        (review.reviewable, review.next) = (true, step)
        var own = try mine(pr.text, .error("A reason."))
        own.next = step
        let (items, mineItems) = (
            ReviewsMenu.items(review, hasSession: false),
            ReviewsMenu.mineItems(own, hasSession: false)
        )
        let again = step.offersTryAgain
        expectEqual(items, [.openInBifrost, .openOnGitHub, again ? .tryAgain : .review])
        expectEqual(mineItems, [.openInBifrost, .openOnGitHub, again ? .tryAgain : .handleNow])
        expectEqual(
            ReviewsMenu.buttons(review),
            (again ? [.tryAgain] : step == .afterChange ? [.review] : []))
        // Writes that wait look on GitHub first, so Try again stays the way to send them.
        own.unsentUpdates = true
        #expect(ReviewsMenu.mineItems(own, hasSession: false).contains(.tryAgain))
    }

    // The items of a My PRs row, in the order of the Electron menu: Review while proposals or
    // questions wait; Address now and Address Copilot comments while their items wait and Claude
    // waits, needs the user or failed; Try again on a failed row; Don't send the rest while the
    // writes of a stopped round wait; Cancel for a queued round; Stop session while a round runs.
    // A fork row has Open on GitHub only. Each item goes to the request rounds, Don't send the
    // rest with a click, and Review opens the Proposals panel.
    @Test func theMyPRsItemsGoToTheRequestRounds() async throws {
        let p = Parts()
        let waiting = try key("owner-a/repo-a#1")
        let asks = try key("owner-a/repo-a#2")
        let failed = try key("owner-a/repo-a#3")
        let queued = try key("owner-a/repo-a#4")
        let fixing = try key("owner-a/repo-a#5")
        let fork = try key("owner-a/repo-a#6")
        var waitingRow = try mine(waiting.text, .waiting)
        waitingRow.waiting = 2
        waitingRow.laterCopilot = 1
        var asksRow = try mine(asks.text, .proposals(proposals: 0, questions: 1))
        asksRow.questions = 1
        var forkRow = try mine(fork.text, .fork)
        forkRow.waiting = 3
        var failedRow = try mine(failed.text, .error("No result."))
        failedRow.unsentUpdates = true
        var queuedRow = try mine(queued.text, .queued)
        queuedRow.unsentUpdates = true
        p.feed.snapshot.mine = [
            waitingRow, asksRow, failedRow, queuedRow, try mine(fixing.text, .fixing(2)), forkRow,
        ]
        p.feed.sessions[fixing] = SessionRow.test(sessionId: "bifrost-test-pr-5", state: .working)
        let answers = Recorder<PRKey>()
        p.panels.links.openProposals = { answers.record($0) }
        let model = try p.model()
        expectEqual(
            model.menuItems(waiting), [.openInBifrost, .openOnGitHub, .handleNow, .handleCopilot])
        expectEqual(model.menuItems(asks), [.openInBifrost, .openOnGitHub, .answerClaude])
        expectEqual(
            model.menuItems(failed), [.openInBifrost, .openOnGitHub, .tryAgain, .dropUpdates])
        expectEqual(model.menuItems(queued), [.openInBifrost, .openOnGitHub, .cancel])
        expectEqual(
            model.menuItems(fixing), [.openInBifrost, .openOnGitHub, .openSession, .stopSession])
        expectEqual(model.menuItems(fork), [.openInBifrost, .openOnGitHub])
        model.choose(.handleNow, for: waiting)
        model.choose(.handleCopilot, for: waiting)
        model.choose(.answerClaude, for: asks)
        model.choose(.tryAgain, for: failed)
        model.choose(.dropUpdates, for: failed)
        model.choose(.cancel, for: queued)
        model.choose(.stopSession, for: fixing)
        // These items do not apply to these rows.
        model.choose(.handleNow, for: fork)
        model.choose(.cancel, for: fixing)
        model.choose(.dropUpdates, for: queued)
        expectEqual(
            p.feed.commands,
            [
                .handleNow(waiting), .handleCopilot(waiting), .tryAgain(failed),
                .dropUpdates(failed, click: UserClick()), .cancelRequest(queued),
                .stopSession(fixing),
            ])
        expectEqual(answers.values, [asks])
    }

    // Resolve now shows on a row whose PR has conflicts that a round can resolve, after Address
    // Copilot comments, and its choice runs the command.
    @Test func resolveNowShowsOnAConflictingRowAndRunsTheCommand() async throws {
        let p = Parts()
        let conflicts = try key("owner-a/repo-a#1")
        let plain = try key("owner-a/repo-a#2")
        var conflictsRow = try mine(conflicts.text, .conflicts("Claude couldn't resolve them."))
        conflictsRow.waiting = 1
        conflictsRow.laterCopilot = 1
        conflictsRow.resolvable = true
        p.feed.snapshot.mine = [conflictsRow, try mine(plain.text, .waiting)]
        let model = try p.model()
        expectEqual(
            model.menuItems(conflicts),
            [
                .openInBifrost, .openOnGitHub, .handleNow, .handleCopilot, .resolveNow,
            ])
        expectEqual(model.menuItems(plain), [.openInBifrost, .openOnGitHub])
        expectEqual(ReviewsMenuItem.resolveNow.label, "Resolve now")
        model.choose(.resolveNow, for: conflicts)
        // The item does not apply to a row that is not resolvable.
        model.choose(.resolveNow, for: plain)
        expectEqual(p.feed.commands, [.resolveNow(conflicts)])
    }

    // A resolved merge has its button on the row, and Push merge and Discard merge in the menu.
    // Each is about the merge that the row shows. The question about pushing them by itself is only
    // there beside one that waits.
    @Test func aResolvedMergeIsPushedOrDiscardedFromItsRow() async throws {
        let p = Parts()
        let ready = try key("owner-a/repo-a#1")
        let plain = try key("owner-a/repo-a#2")
        let (one, two) = (
            try #require(CommitID(String(repeating: "1", count: 40))),
            try #require(CommitID(String(repeating: "2", count: 40)))
        )
        var row = try mine(ready.text, .mergeReady(nil))
        row.merge = WaitingMerge(
            commit: one, head: two, base: two, branch: "topic", target: "main", files: ["a.txt"])
        p.feed.snapshot.mine = [try mine(plain.text, .waiting)]
        p.feed.snapshot.asksAboutPushes = true
        let model = try p.model()
        model.tab = .mine
        #expect(!model.asksAboutPushes)
        p.feed.snapshot.mine.append(row)
        #expect(model.asksAboutPushes)
        expectEqual(
            model.menuItems(ready), [.openInBifrost, .openOnGitHub, .pushMerge, .discardMerge])
        expectEqual(ReviewsMenu.buttons(row), [.pushMerge])
        model.choose(.pushMerge, for: ready)
        model.choose(.discardMerge, for: ready)
        model.choose(.pushMerge, for: plain)
        model.answerPushes(true)
        expectEqual(
            p.feed.commands,
            [
                .pushMerge(ready, one, click: UserClick()), .discardMerge(ready, one),
                .answerPushes(true),
            ])
    }

    // A fork row, a row with a round that runs and a row with a round that waits do not offer
    // Resolve now (their rows are not resolvable).
    @Test func resolveNowIsNotOfferedOnAForkOrWhileARoundRunsOrWaits() async throws {
        let p = Parts()
        let fork = try key("owner-a/repo-a#1")
        let running = try key("owner-a/repo-a#2")
        let waiting = try key("owner-a/repo-a#3")
        var forkRow = try mine(fork.text, .fork)
        forkRow.resolvable = true
        let runningRow = try mine(running.text, .resolvingConflicts)
        let waitingRow = try mine(waiting.text, .queued)
        p.feed.snapshot.mine = [forkRow, runningRow, waitingRow]
        let model = try p.model()
        expectEqual(model.menuItems(fork), [.openInBifrost, .openOnGitHub])
        expectEqual(model.menuItems(running), [.openInBifrost, .openOnGitHub])
        expectEqual(model.menuItems(waiting), [.openInBifrost, .openOnGitHub, .cancel])
        model.choose(.resolveNow, for: fork)
        model.choose(.resolveNow, for: running)
        model.choose(.resolveNow, for: waiting)
        #expect(p.feed.commands.isEmpty)
    }

    // A conflict round and a CI round that run offer Stop session, as a request round does, but
    // only while the PR has a session, and no Address now. A PR with conflicts and a re-run that
    // waits for its result act as a waiting row: Address now and Address Copilot comments show for
    // their items.
    @Test func theRunningKindsOfferStopSession() async throws {
        let p = Parts()
        let resolving = try key("owner-a/repo-a#1")
        let fixing = try key("owner-a/repo-a#2")
        let noSession = try key("owner-a/repo-a#3")
        let conflicts = try key("owner-a/repo-a#4")
        let retrying = try key("owner-a/repo-a#5")
        var resolvingRow = try mine(resolving.text, .resolvingConflicts)
        resolvingRow.waiting = 1
        var fixingRow = try mine(fixing.text, .fixingCI)
        fixingRow.laterCopilot = 1
        var conflictsRow = try mine(conflicts.text, .conflicts("Claude couldn't resolve them."))
        conflictsRow.waiting = 2
        conflictsRow.laterCopilot = 1
        var retryingRow = try mine(retrying.text, .retryingCI)
        retryingRow.waiting = 1
        p.feed.snapshot.mine = [
            resolvingRow, fixingRow, try mine(noSession.text, .fixingCI), conflictsRow,
            retryingRow,
        ]
        p.feed.sessions[resolving] = SessionRow.test(
            sessionId: "bifrost-test-pr-1", state: .working)
        p.feed.sessions[fixing] = SessionRow.test(sessionId: "bifrost-test-pr-2", state: .working)
        let model = try p.model()
        expectEqual(
            model.menuItems(resolving),
            [
                .openInBifrost, .openOnGitHub, .openSession, .stopSession,
            ])
        expectEqual(
            model.menuItems(fixing), [.openInBifrost, .openOnGitHub, .openSession, .stopSession])
        expectEqual(model.menuItems(noSession), [.openInBifrost, .openOnGitHub])
        expectEqual(
            model.menuItems(conflicts),
            [
                .openInBifrost, .openOnGitHub, .handleNow, .handleCopilot,
            ])
        expectEqual(model.menuItems(retrying), [.openInBifrost, .openOnGitHub, .handleNow])
        model.choose(.stopSession, for: resolving)
        model.choose(.stopSession, for: fixing)
        model.choose(.handleNow, for: conflicts)
        model.choose(.handleCopilot, for: conflicts)
        model.choose(.handleNow, for: retrying)
        // These items do not apply to these rows.
        model.choose(.stopSession, for: noSession)
        model.choose(.handleNow, for: resolving)
        model.choose(.handleCopilot, for: fixing)
        expectEqual(
            p.feed.commands,
            [
                .stopSession(resolving), .stopSession(fixing), .handleNow(conflicts),
                .handleCopilot(conflicts), .handleNow(retrying),
            ])
    }

    // A row whose work waits for the user (an own request that did not go, or changes that no
    // round made) has Address now also with no item that waits, so a click clears the reason, and
    // Try again only while the writes of its own request wait. Don't send the rest drops those
    // writes. Discard these changes shows only for files that Bifrost found in its copy, on a row
    // with a question too, and not on a row that waits with no files.
    @Test func aRowThatWaitsForTheUserGetsHandleNowAndTryAgainForItsWrites() async throws {
        let p = Parts()
        let held = try key("owner-a/repo-a#1")
        let writes = try key("owner-a/repo-a#2")
        let noFiles = try key("owner-a/repo-a#3")
        let asks = try key("owner-a/repo-a#4")
        var heldRow = try mine(held.text, .waitsForYou("Bifrost's copy has changes."))
        heldRow.waiting = 1
        heldRow.unsavedFiles = 2
        var writesRow = try mine(writes.text, .waitsForYou("Choose Try again to push it."))
        writesRow.unsentUpdates = true
        writesRow.unsavedFiles = 1
        let noFilesRow = try mine(noFiles.text, .waitsForYou("Ask Claude to try again."))
        var asksRow = try mine(asks.text, .proposals(proposals: 0, questions: 1))
        asksRow.questions = 1
        asksRow.unsavedFiles = 1
        p.feed.snapshot.mine = [heldRow, writesRow, noFilesRow, asksRow]
        let model = try p.model()
        expectEqual(
            model.menuItems(held), [.openInBifrost, .openOnGitHub, .handleNow, .discardChanges])
        expectEqual(
            model.menuItems(writes),
            [
                .openInBifrost, .openOnGitHub, .handleNow, .tryAgain, .dropUpdates,
            ])
        expectEqual(model.menuItems(noFiles), [.openInBifrost, .openOnGitHub, .handleNow])
        expectEqual(
            model.menuItems(asks),
            [
                .openInBifrost, .openOnGitHub, .answerClaude, .discardChanges,
            ])
        model.choose(.handleNow, for: held)
        model.choose(.tryAgain, for: writes)
        model.choose(.tryAgain, for: held)
        expectEqual(p.feed.commands, [.handleNow(held), .tryAgain(writes)])
    }

    // The short conflict texts have buttons on the row: Unpushed changes has Open session and
    // Discard changes, and Ask again has Discard edits. The menu keeps its own labels.
    @Test func theConflictTextsHaveRowButtons() throws {
        let pr = try key("owner-a/repo-a#1")
        var unpushed = try mine(pr.text, .unpushedChanges)
        unpushed.unsavedFiles = 2
        var asks = try mine(pr.text, .askAgain)
        asks.unsavedFiles = 1
        expectEqual(ReviewsMenu.buttons(unpushed), [.openSession, .discardChanges])
        expectEqual(ReviewsMenu.buttons(asks), [.discardChanges])
        var comments = try mine(pr.text, .unpushedComments)
        comments.unsavedFiles = 2
        expectEqual(ReviewsMenu.buttons(comments), [.openSession, .discardChanges])
        expectEqual(ReviewsMenu.buttonLabel(.discardChanges, comments), "Discard changes")
        expectEqual(ReviewsMenu.buttonLabel(.discardChanges, unpushed), "Discard changes")
        expectEqual(ReviewsMenu.buttonLabel(.discardChanges, asks), "Discard edits")
        #expect(ReviewsMenu.items(asks, hasSession: false).contains(.discardChanges))
        asks.unsavedFiles = 0
        #expect(ReviewsMenu.buttons(asks).isEmpty)
    }

    // An unused CI fix needs nothing from the user, so the row keeps its Merge button, but a click
    // on the row and Review in its menu still open the panel to read the fix.
    @Test func anUnusedFixCanStillBeRead() throws {
        let p = Parts()
        let pr = try key("owner-a/repo-c#5")
        let offer = MergeOffer(
            head: try #require(CommitID(String(repeating: "a", count: 40))), base: "main",
            method: .squash, methods: [.squash])
        var row = try mine(pr.text, .readyToMerge(offer))
        #expect(!ReviewsMenu.mineItems(row, hasSession: false).contains(.answerClaude))
        row.unusedFixes = 1
        #expect(ReviewsMenu.mineItems(row, hasSession: false).contains(.answerClaude))
        #expect(!ReviewsMenu.buttons(row).contains(.answerClaude))
        p.feed.snapshot.mine = [row]
        let opened = Recorder<PRKey>()
        p.panels.links.openProposals = { opened.record($0) }
        let model = try p.model()
        model.click(pr, command: false)
        model.choose(.answerClaude, for: pr)
        expectEqual(opened.values, [pr, pr])
    }

    // A row where proposals or questions wait has one Review button, which opens their panel as a
    // click on the row does. The menu item says Review too, but keeps its "answer-claude" ID so
    // nothing saved under it changes. Review on a For review row is a different action that starts
    // a round, and both keep working side by side.
    @Test func aRowWithProposalsHasAReviewButton() throws {
        let p = Parts()
        let pr = try key("owner-a/repo-a#1")
        let other = try key("owner-a/repo-b#2")
        var asks = try mine(pr.text, .proposals(proposals: 3, questions: 0))
        asks.questions = 3
        asks.unsavedFiles = 2
        var approved = try toReview(other.text, .approvedByOthers)
        approved.reviewable = true
        p.feed.snapshot.mine = [asks]
        p.feed.snapshot.toReview = [approved]
        let answers = Recorder<PRKey>()
        p.panels.links.openProposals = { answers.record($0) }
        let model = try p.model()
        expectEqual(ReviewsMenu.buttons(asks), [.answerClaude])
        expectEqual(ReviewsMenu.buttonLabel(.answerClaude, asks), "Review")
        expectEqual(ReviewsMenuItem.answerClaude.rawValue, "answer-claude")
        expectEqual(
            model.menuItems(pr), [.openInBifrost, .openOnGitHub, .answerClaude, .discardChanges])
        expectEqual(
            ReviewsMenu.rows([.answerClaude]),
            [.item(MenuItemSpec(id: "answer-claude", label: "Review"))])
        #expect(model.isEnabled(.answerClaude, asks))
        model.choose(.answerClaude, for: pr)
        #expect(answers.values == [pr] && p.feed.commands.isEmpty)
        expectEqual(ReviewsMenu.buttons(approved), [.remove, .review])
        model.choose(.review, for: other)
        #expect(p.feed.commands == [.review(other)] && answers.values == [pr])
        // A question on its own gets the same button, and a row with nothing waiting gets none.
        expectEqual(
            ReviewsMenu.buttons(try mine(pr.text, .proposals(proposals: 0, questions: 1))),
            [.answerClaude])
        #expect(ReviewsMenu.buttons(try mine(pr.text, .waiting)).isEmpty)
        // Proposals whose tip gives a reason (a stopped Apply, or a change Bifrost couldn't keep)
        // offer Try again too, as that reason says.
        #expect(!ReviewsMenu.mineItems(asks, hasSession: false).contains(.tryAgain))
        var stopped = try mine(
            pr.text, .proposals(proposals: 3, questions: 0, reason: "The push stopped."))
        stopped.questions = 3
        #expect(ReviewsMenu.mineItems(stopped, hasSession: false).contains(.tryAgain))
        // The workflow scope's reason is fixed by the scope and Apply, not by a round.
        var scope = try mine(
            pr.text, .proposals(proposals: 3, questions: 0, reason: ProposalTexts.noWorkflowScope))
        scope.questions = 3
        #expect(!ReviewsMenu.mineItems(scope, hasSession: false).contains(.tryAgain))
    }

    // Changes wait in the copy of a PR that has a card too. The menu offers to discard them, and no
    // Try again, as that round would stop on the same files. After a failed round it offers both,
    // and with updates that wait only Try again.
    @Test func aRowWithACardOffersDiscardForChangesInTheCopy() throws {
        let pr = try key("owner-a/repo-a#1")
        var row = try mine(
            pr.text, .proposals(proposals: 1, questions: 0, reason: "The files are still there."))
        (row.questions, row.unsavedFiles, row.copyWaits) = (1, 1, true)
        expectEqual(
            ReviewsMenu.mineItems(row, hasSession: true),
            [.openInBifrost, .openOnGitHub, .openSession, .answerClaude, .discardChanges])
        row.copyWaits = false
        expectEqual(
            ReviewsMenu.mineItems(row, hasSession: false),
            [.openInBifrost, .openOnGitHub, .answerClaude, .tryAgain, .discardChanges])
        (row.copyWaits, row.unsentUpdates) = (true, true)
        let unsent = ReviewsMenu.mineItems(row, hasSession: false)
        #expect(unsent.contains(.tryAgain) && !unsent.contains(.discardChanges))
    }

    // The safety net of a CI round acts as the one of a conflict round: the row has Open session
    // and Discard changes, and the menu has the same items as Unpushed changes.
    @Test func theCISafetyNetOffersDiscard() throws {
        let pr = try key("owner-a/repo-a#1")
        var ci = try mine(pr.text, .unpushedCI)
        ci.unsavedFiles = 2
        var unpushed = try mine(pr.text, .unpushedChanges)
        unpushed.unsavedFiles = 2
        expectEqual(ReviewsMenu.buttons(ci), [.openSession, .discardChanges])
        expectEqual(ReviewsMenu.buttonLabel(.discardChanges, ci), "Discard changes")
        let items = ReviewsMenu.items(ci, hasSession: true)
        expectEqual(items, ReviewsMenu.items(unpushed, hasSession: true))
        #expect(items.contains(.discardChanges) && items.contains(.openSession))
        ci.unsentUpdates = true
        unpushed.unsentUpdates = true
        expectEqual(
            ReviewsMenu.items(ci, hasSession: true),
            ReviewsMenu.items(unpushed, hasSession: true))
    }

    // The Merge button asks first in Bifrost's own dialog, which names the method, the PR and its
    // base branch. Cancel sends nothing. Merge reads the PR fresh and sends the merge of the head
    // the row showed, and the arrow's menu picks another allowed method. After a merge the button
    // stays off until a poll that started after it. GitHub's refusal shows in the error line, and
    // a row that moved to a new head or another base while the dialog was open sends nothing and
    // says so.
    @Test func theMergeButtonAsksFirst() async throws {
        let p = Parts()
        let pr = try key("owner-a/repo-a#1")
        let head = String(repeating: "a", count: 40)
        let offer = MergeOffer(
            head: try #require(CommitID(head)), base: "main", method: .squash,
            methods: [.merge, .squash])
        p.feed.snapshot.mine = [try mine(pr.text, .readyToMerge(offer))]
        p.feed.snapshot.mine[0].checksNote = "1 of 2 checks."
        let github = FakeGitHub()
        let fresh = #"{"data":{"repository":{"squashMergeAllowed":true,"mergeCommitAllowed":true,"#
            + #""rebaseMergeAllowed":false,"pullRequest":{"id":"PR_1","state":"OPEN","#
            + #""isDraft":false,"headRefOid":"\#(head)","baseRefName":"main","#
            + #""mergeStateStatus":"CLEAN"}}}}"#
        github.answers[MergeQueries.freshName] = .success(Data(fresh.utf8))
        let merged = #"{"data":{"mergePullRequest":{"pullRequest":{"id":"PR_1","merged":true}}}}"#
        github.answers["mergePullRequest"] = .success(Data(merged.utf8))
        let polls = Recorder<PollCount>()
        let flow = MergeFlow(
            github: GitHubClient(access: github), polls: { polls.values.last ?? PollCount() })
        p.panels.links.merger = { flow }
        let asked = Recorder<ConfirmText>()
        let answers = Recorder<Bool>()
        p.panels.links.confirm = { text in
            asked.record(text)
            return answers.values.last ?? false
        }
        let model = try p.model()
        #expect(model.mergeOffer(pr) == offer && model.canMerge(pr))
        answers.record(false)
        model.merge(pr, click: UserClick())
        #expect(model.merging == [pr] && !model.canMerge(pr))
        await model.mergeTask?.value
        expectEqual(
            asked.values,
            [MergeTexts.confirm(.squash, pr: pr, base: "main", note: "1 of 2 checks.")])
        p.feed.snapshot.mine[0].checksNote = nil
        expectEqual(asked.values.first?.title, "Squash and merge owner-a/repo-a#1 into main?")
        #expect(github.calls.isEmpty && model.merging.isEmpty)
        answers.record(true)
        model.merge(pr, method: .merge, click: UserClick())
        await model.mergeTask?.value
        expectEqual(asked.values.last?.title, "Merge commit owner-a/repo-a#1 into main?")
        let write = GitHubWrite.mergePR(
            pr: try #require(NodeID("PR_1")), head: offer.head, method: .merge,
            click: UserClick())
        expectEqual(github.calls, [.read(MergeQueries.freshName), .write(write)])
        #expect(model.error == nil && model.merging.isEmpty)
        // Until a poll that started after the merge answers, the button is off and asks nothing.
        #expect(!model.canMerge(pr))
        model.merge(pr, click: UserClick())
        expectEqual(asked.values.count, 2)
        polls.record(PollCount(started: 1, answered: 1))
        #expect(model.canMerge(pr))
        // A method the repository doesn't allow asks nothing.
        model.merge(pr, method: .rebase, click: UserClick())
        #expect(asked.values.count == 2 && model.merging.isEmpty)
        // GitHub's refusal shows in the error line, with GitHub's reason.
        let moved = "Head branch was modified. Review and try the merge again."
        github.answers["mergePullRequest"] = .failure(.refused(moved))
        model.merge(pr, click: UserClick())
        await model.mergeTask?.value
        expectEqual(model.error, "GitHub refused the request: \(moved)")
        expectEqual(github.calls.count, 4)
        // A poll during the dialog that shows a new head, or the PR retargeted to another base,
        // stops the merge before anything is read or sent.
        var newer = offer
        newer.head = try #require(CommitID(String(repeating: "c", count: 40)))
        var retargeted = offer
        retargeted.base = "release/1.0"
        for changed in [newer, retargeted] {
            let changedRow = try mine(pr.text, .readyToMerge(changed))
            p.feed.snapshot.mine = [try mine(pr.text, .readyToMerge(offer))]
            p.panels.links.confirm = { [feed = p.feed] _ in
                feed.snapshot.mine = [changedRow]
                return true
            }
            model.closeError()
            model.merge(pr, click: UserClick())
            await model.mergeTask?.value
            expectEqual(model.error, MergeRefusal.notReady.message)
        }
        expectEqual(github.calls.count, 4)
        // The arrow's menu: each allowed method, in GitHub's order.
        expectEqual(
            ReviewsPanelModel.mergeMenuRows(offer),
            [
                .item(MenuItemSpec(id: "MERGE", label: "Create a merge commit")),
                .item(MenuItemSpec(id: "SQUASH", label: "Squash and merge")),
            ])
        // A row with no Merge button has no offer.
        p.feed.snapshot.mine = [try mine(pr.text, .waiting)]
        #expect(model.mergeOffer(pr) == nil && !model.canMerge(pr))
    }

    // Discard these changes asks first in Bifrost's own dialog, which names the files. Cancel
    // changes nothing. Discard discards with a click. When the copy has no change now, or the
    // discard can't run, or it fails, the error line says why, and nothing is asked.
    @Test func discardTheseChangesAsksFirst() async throws {
        let p = Parts()
        let pr = try key("owner-a/repo-a#1")
        var row = try mine(pr.text, .waitsForYou("Bifrost's copy has changes."))
        row.unsavedFiles = 3
        p.feed.snapshot.mine = [row]
        let checks = Recorder<DiscardOutcome>()
        checks.record(.files(["notes.txt", "src/a.swift", "src/b.swift"]))
        let asked = Recorder<ConfirmText>()
        let answers = Recorder<Bool>()
        let discarded = Recorder<PRKey>()
        let results = Recorder<DiscardOutcome>()
        p.panels.links.changesToDiscard = { _ in checks.values.last ?? .notNow }
        p.panels.links.confirm = { text in
            asked.record(text)
            return answers.values.last ?? false
        }
        p.panels.links.discard = { pr, _ in
            discarded.record(pr)
            return results.values.last ?? .discarded
        }
        let model = try p.model()
        expectEqual(model.menuItems(pr)?.contains(.discardChanges), true)
        answers.record(false)
        model.choose(.discardChanges, for: pr)
        await model.discarding?.value
        let text = ConfirmText(
            title: "Discard the changes in 3 files?",
            body: "They aren't on GitHub, and you can't get them back: notes.txt, src/a.swift and "
                + "src/b.swift. Files that git ignores stay.",
            confirm: "Discard")
        expectEqual(asked.values, [text])
        #expect(discarded.values.isEmpty && model.error == nil)
        answers.record(true)
        model.choose(.discardChanges, for: pr)
        await model.discarding?.value
        #expect(discarded.values == [pr] && model.error == nil)
        results.record(.failed)
        model.choose(.discardChanges, for: pr)
        await model.discarding?.value
        expectEqual(model.error, DiscardOutcome.failed.message)
        // The changes went before the click, or the discard can't run now: no dialog, and the
        // error line says why.
        for outcome in [DiscardOutcome.nothing, .notNow] {
            checks.record(outcome)
            model.choose(.discardChanges, for: pr)
            await model.discarding?.value
            expectEqual(model.error, outcome.message)
        }
        #expect(asked.values.count == 3 && discarded.values.count == 2)
        // One file, and more files than the dialog names.
        expectEqual(
            ReviewsPanelModel.discardConfirm(["a.txt"]),
            ConfirmText(
                title: "Discard the changes in 1 file?",
                body: "They aren't on GitHub, and you can't get them back: a.txt. Files that "
                    + "git ignores stay.",
                confirm: "Discard"))
        let seven = (1...7).map { "f\($0).txt" }
        expectEqual(
            ReviewsPanelModel.discardConfirm(seven).body,
            "They aren't on GitHub, and you can't get them back: f1.txt, f2.txt, f3.txt, "
                + "f4.txt, f5.txt and 2 more. Files that git ignores stay.")
    }

    // Approve shows as a button, and in the menu while CI doesn't run; while CI runs the button
    // waits with its tip. A Looks good row with Approve has no Review button. Claude's Comment or
    // Request changes gives its button and item, which open the findings form for a result on this
    // Mac, and the draft form for one that an older Bifrost left on GitHub. Approve needs the click
    // of the user, so a choice with no click does nothing.
    @Test func theApproveAndDraftItemsFollowTheRow() async throws {
        let p = Parts()
        let ready = try key("owner-a/repo-a#1")
        let waits = try key("owner-a/repo-a#2")
        let draft = try key("owner-a/repo-a#3")
        let plain = try key("owner-a/repo-a#4")
        var readyRow = try toReview(ready.text, .reviewed)
        readyRow.reviewable = true
        readyRow.approve = .ready
        var waitsRow = try toReview(waits.text, .draftReady)
        waitsRow.approve = .waitsForCI
        var draftRow = try toReview(draft.text, .draftReady)
        draftRow.draft = .requestChanges
        var plainRow = try toReview(plain.text, .reviewed)
        plainRow.reviewable = true
        p.feed.snapshot.toReview = [readyRow, waitsRow, draftRow, plainRow]
        let findings = Recorder<PRKey>()
        p.panels.links.openReview = {
            expectEqual($1, .findings)
            findings.record($0)
        }
        let model = try p.model()
        expectEqual(ReviewsMenu.buttons(readyRow), [.approve])
        expectEqual(model.menuItems(ready), [.openInBifrost, .openOnGitHub, .approve, .review])
        #expect(model.isEnabled(.approve, readyRow))
        expectEqual(model.tip(.approve, readyRow), "Approve this pull request on GitHub.")
        expectEqual(ReviewsMenu.buttons(waitsRow), [.approve])
        expectEqual(model.menuItems(waits), [.openInBifrost, .openOnGitHub])
        #expect(!model.isEnabled(.approve, waitsRow))
        expectEqual(
            model.tip(.approve, waitsRow),
            "The checks are still running. Approve when "
                + "they've passed.")
        // With no CI result, or one Bifrost can't read, the button is off too and says why.
        for (offer, refusal) in [
            (ApproveOffer.noChecks, ApproveRefusal.noChecks), (.checksUnread, .checksUnread),
        ] {
            waitsRow.approve = offer
            #expect(!model.isEnabled(.approve, waitsRow))
            expectEqual(model.tip(.approve, waitsRow), refusal.message)
        }
        expectEqual(ReviewsMenu.buttons(draftRow), [.requestChanges])
        expectEqual(model.menuItems(draft), [.openInBifrost, .openOnGitHub, .requestChanges])
        expectEqual(
            model.tip(.requestChanges, draftRow), "Check your pending review on GitHub.")
        expectEqual(ReviewsMenu.buttons(plainRow), [.review])
        var newCommitsRow = try toReview(plain.text, .newCommits)
        newCommitsRow.reviewable = true
        expectEqual(ReviewsMenu.buttons(newCommitsRow), [.review])
        model.choose(.requestChanges, for: draft)
        model.choose(.comment, for: draft)
        model.choose(.approve, for: ready)
        await model.opening?.value
        expectEqual(p.opener.calls, [.browse(draft.webURL.absoluteString)])
        #expect(findings.values.isEmpty)
        draftRow.findingsPanel = true
        p.feed.snapshot.toReview = [readyRow, waitsRow, draftRow, plainRow]
        expectEqual(ReviewsMenu.buttons(draftRow), [.requestChanges])
        expectEqual(model.menuItems(draft), [.openInBifrost, .openOnGitHub, .requestChanges])
        expectEqual(
            model.tip(.requestChanges, draftRow),
            "Check the review, change it if you like, and send it.")
        model.choose(.requestChanges, for: draft)
        #expect(findings.values == [draft] && p.opener.calls.count == 1)
        #expect(model.approval == nil && p.feed.commands.isEmpty)
    }

    // Approve on a row where Claude found something above a nit opens the review window at
    // the findings: no approval starts, nothing goes to GitHub and no error shows.
    @Test func approveOnAFindingsRowOpensTheReviewAndWritesNothing() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        await f.setMark(.approve, draft: false, findings: [finding(.minor), finding(.nit)])
        f.answerFresh(pending: false)
        f.row.approveCheck = .findings
        f.row.findingsPanel = true
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        #expect(model.isEnabled(.approve, f.row))
        model.approve(f.pr, click: UserClick())
        expectEqual(f.reviews.values, [.init(pr: f.pr, place: .findings)])
        #expect(model.approval == nil && model.error == nil && f.opener.calls.isEmpty)
        #expect(f.github.calls.isEmpty && model.progress(f.pr) == nil)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // The PR is for another branch than at the review, so its changes may be others. Saying yes to
    // a warning isn't looking at them, so there's no dialog: nothing goes, and the reason shows
    // with the way to GitHub.
    @Test func anotherTargetStopsTheApproval() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        f.target = "basket-v2"
        await f.setMark(.approve, draft: false)
        f.answerFresh(pending: false)
        let approve = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: f.head, click: UserClick())
        f.answer(approve, state: "APPROVED")
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        let asked = Recorder<ConfirmText>()
        f.links.confirm = {
            asked.record($0)
            return true
        }
        for _ in 1...2 {
            model.approve(f.pr, click: UserClick())
            await model.approval?.value
            #expect(asked.values.isEmpty && f.written.isEmpty)
            #expect(model.error == ApproveRefusal.notWhole.message && model.errorPR == f.pr)
        }
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // Approve on a row where Claude found only nits approves at once with no text: one plain
    // approval, and no window.
    @Test func approveOnANitsOnlyRowApprovesAtOnce() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        await f.setMark(.approve, draft: false, findings: [finding(.nit), finding(.nit)])
        f.answerFresh(pending: false)
        f.row.findingsPanel = true
        f.row.nits = 2
        let approve = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: f.head, click: UserClick())
        f.answer(approve, state: "APPROVED")
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.approve(f.pr, click: UserClick())
        await model.approval?.value
        #expect(f.written == [approve] && model.error == nil)
        #expect(f.reviews.values.isEmpty && f.opened.values.isEmpty)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // A nit the user ticked in an earlier Bifrost, or a summary they typed there, wouldn't go with
    // a plain approval, so Approve on the row opens the review and sends nothing.
    @Test(arguments: [false, true])
    func approveOnARowWithEditsOpensTheReview(_ typed: Bool) async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        await f.setMark(.approve, draft: false, findings: [finding(.nit)])
        f.answerFresh(pending: false)
        f.row.findingsPanel = true
        f.row.nits = 1
        var run = try #require(f.store.files[f.pr].runs.last)
        if typed { run.editedSummary = "Nice." } else { run.findings[0].state = .included }
        f.store.files.type(f.pr) { $0.keep(run) }
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.approve(f.pr, click: UserClick())
        await model.approval?.value
        #expect(f.reviews.values == [.init(pr: f.pr, place: .findings)] && model.error == nil)
        #expect(f.github.calls.isEmpty)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // The same goes for what's in your draft, which it opens on.
    @Test func approveOnARowWithADraftOpensTheDraft() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        await f.setMark(.approve, draft: false, findings: [])
        f.answerFresh(pending: false)
        f.store.files.type(f.pr) { $0.draft.summary = "Mine." }
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.approve(f.pr, click: UserClick())
        await model.approval?.value
        #expect(f.reviews.values == [.init(pr: f.pr, place: .text)] && model.error == nil)
        #expect(f.github.calls.isEmpty)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // See Claude's review is an item of the row menu, before Review, and not a button of the row. A
    // row with Comment or Request changes has no such item, as that one opens the same place. It
    // opens the review window at the findings. While a review write of the PR runs, it is not
    // in the menu.
    @Test func viewTheAgentsReviewOpensItsFindings() async throws {
        var both = try toReview("owner-a/repo-a#3", .draftReady)
        both.draft = .comment
        both.findingsPanel = true
        both.reviewable = true
        expectEqual(
            ReviewsMenu.items(both, hasSession: false),
            [
                .openInBifrost, .openOnGitHub, .comment, .review,
            ])
        both.draft = nil
        expectEqual(
            ReviewsMenu.items(both, hasSession: false),
            [
                .openInBifrost, .openOnGitHub, .seeReview, .review,
            ])
        let f = try await ReviewRowFixture(.approve, draft: false)
        await f.setMark(.approve, draft: false, findings: [finding(.nit)])
        f.answerFresh(pending: false)
        f.row.findingsPanel = true
        f.row.nits = 1
        f.row.reviewable = true
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        expectEqual(
            model.menuItems(f.pr), [.openInBifrost, .openOnGitHub, .approve, .seeReview, .review])
        expectEqual(ReviewsMenu.buttons(f.row), [.approve])
        expectEqual(ReviewsMenuItem.seeReview.label, "View the agent's review")
        expectEqual(ReviewsMenuItem.seeReview.rawValue, "see-review")
        model.choose(.seeReview, for: f.pr)
        expectEqual(f.reviews.values, [.init(pr: f.pr, place: .findings)])
        #expect(f.github.calls.isEmpty)
        // While the approval runs, the item leaves the menu, and a choice does nothing.
        let approve = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: f.head, click: UserClick())
        f.answer(approve, state: "APPROVED")
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        model.approve(f.pr, click: UserClick())
        #expect(await gate.waitUntilHolding(1))
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub, .review])
        model.choose(.seeReview, for: f.pr)
        expectEqual(f.reviews.values.count, 1)
        gate.open()
        await model.approval?.value
        await f.endHold()
        expectEqual(model.menuItems(f.pr)?.contains(.seeReview), true)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // What you wrote can be opened from a row that offers no review, as after a push or once the PR
    // is in Reviewed or Closed, and a private note is enough for it. A row that offers the review
    // has the text there, and with no text there's no item.
    @Test func whatYouWroteCanBeOpenedWithNoReviewToShow() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        await f.setFindingsMark()
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        f.row.approve = nil
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub])
        f.store.files.type(f.pr) { $0.draft.summary = "Two points." }
        let offered = f.row
        f.row.findingsPanel = true
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub, .seeReview])
        f.row = offered
        let states: [RowState] = [
            .toReview(.newCommits), .reviewed(.comment), .closed(.merged, .comment),
        ]
        for state in states {
            f.row.state = state
            #expect(ReviewsMenu.items(f.row, hasSession: false, hasText: true).contains(.seeText))
        }
        f.row = offered
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub, .seeText])
        expectEqual(ReviewsMenuItem.seeText.label, "View your text")
        model.choose(.seeText, for: f.pr)
        expectEqual(f.reviews.values, [.init(pr: f.pr, place: .text)])
        #expect(f.opened.values.isEmpty && f.github.calls.isEmpty)
        f.store.files.type(f.pr) { $0.deleteOwnTexts() }
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub])
        f.store.files.type(f.pr) { $0.notes = [PrivateNote(anchor: nil, text: "Ask first.")] }
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub, .seeText])
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // Text for a PR that has no row any more has a line at the end of For review, which opens it to
    // read, copy or delete, and private notes count too. It goes with the text, and no other tab
    // has it.
    @Test func whatYouWroteOnAPRWithNoRowHasALineOfItsOwn() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        let gone = try #require(PRKey(text: "Owner-A/Repo-A#8"))
        let empty = try #require(PRKey(text: "Owner-A/Repo-A#9"))
        let own = try #require(PRKey(text: "Owner-A/Repo-A#10"))
        for pr in [f.pr, gone, own] {
            #expect(await f.store.files.save(pr) { $0.earlier = ["Two points."] })
        }
        #expect(await f.store.files.save(empty) { $0.goneSince = .now })
        // Before the first good poll nobody knows which PRs have a row.
        #expect(model.keptPRs.isEmpty)
        let (row, mine) = (f.row, try mine(own.text, .fixing(2)))
        f.links.snapshot = {
            ReviewsSnapshot(
                phase: .on, toReview: [row], mine: [mine],
                lastPoll: Date(timeIntervalSince1970: 0))
        }
        expectEqual(model.keptPRs, [gone])
        expectEqual(model.keptText(gone), "Unsent review of Owner-A/Repo-A#8, no longer listed")
        model.tab = .reviewed
        #expect(model.keptPRs.isEmpty)
        model.tab = .toReview
        model.openKept(gone)
        expectEqual(f.reviews.values, [.init(pr: gone, place: .text)])
        #expect(f.opened.values.isEmpty && f.github.calls.isEmpty)
        f.store.files.type(gone) { $0.deleteOwnTexts() }
        #expect(model.keptPRs.isEmpty)
        f.store.files.type(gone) { $0.notes = [PrivateNote(anchor: nil, text: "Ask first.")] }
        expectEqual(model.keptPRs, [gone])
        expectEqual(model.keptText(gone), "Your notes on Owner-A/Repo-A#8, no longer listed")
        f.store.files.type(gone) { $0.draft.summary = "Unsent." }
        expectEqual(model.keptText(gone), "Unsent review of Owner-A/Repo-A#8, no longer listed")
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // Approve on a row with Claude's old Approve draft (from before the findings) opens the PR on
    // GitHub, where that draft is: no approval starts and nothing is written.
    @Test func approveOnAnOldApproveDraftOpensGitHub() async throws {
        let f = try await ReviewRowFixture(.approve)
        #expect(f.row.approveCheck == .draft && f.row.draft == nil)
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.approve(f.pr, click: UserClick())
        await model.opening?.value
        expectEqual(f.opener.calls, [.browse(f.pr.webURL.absoluteString)])
        #expect(f.reviews.values.isEmpty)
        #expect(model.approval == nil && model.error == nil && f.github.calls.isEmpty)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // An approval that CI stops shows the reason with a link to the pull request on GitHub. Another
    // reason has no link, and closing the line ends it.
    @Test func anApprovalThatCIStopsLinksToGitHub() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        await f.setMark(.approve, draft: false)
        f.answerFresh(ci: nil, pending: false)
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.approve(f.pr, click: UserClick())
        await model.approval?.value
        #expect(model.error == ApproveRefusal.noChecks.message && model.errorPR == f.pr)
        model.closeError()
        #expect(model.errorPR == nil)
        f.answerFresh(viewer: "user-b", pending: false)
        model.approve(f.pr, click: UserClick())
        await model.approval?.value
        #expect(model.error == ApproveRefusal.otherAccount.message && model.errorPR == nil)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // The tip of Approve says what a click does: wait for CI, check Claude's findings or draft
    // first, approve with no nits, or approve.
    @Test func theApproveTipFollowsTheFindings() async throws {
        let p = Parts()
        func row(_ check: ApproveCheck?, nits: Int = 0, ci: Bool = false) throws -> ReviewRow {
            var row = try toReview("owner-a/repo-a#1", check == .draft ? .draftReady : .reviewed)
            row.approve = ci ? .waitsForCI : .ready
            row.approveCheck = check
            row.nits = nits
            return row
        }
        let model = try p.model()
        expectEqual(
            model.tip(.approve, try row(.findings, nits: 1)),
            "Check the agent's findings before you approve.")
        expectEqual(
            model.tip(.approve, try row(.draft)),
            "Check your pending review on GitHub.")
        expectEqual(
            model.tip(.approve, try row(nil, nits: 2)),
            "Approve this pull request on GitHub without posting nits.")
        expectEqual(model.tip(.approve, try row(nil)), "Approve this pull request on GitHub.")
        expectEqual(
            model.tip(.approve, try row(.findings, ci: true)),
            "The checks are still running. Approve when they've passed.")
        // The note about the checks of an older target follows what a click does.
        var noted = try row(nil)
        noted.checksNote = "1 of 2 checks."
        expectEqual(
            model.tip(.approve, noted), "Approve this pull request on GitHub. 1 of 2 checks.")
    }

    // While a review write of the PR may have gone and no read has settled it, the row's Approve
    // and draft buttons are off and those items leave the menu, so nothing goes twice. The tip
    // of Approve says why. View the agent's review stays. Two reads that don't find it end the
    // wait.
    @Test func theRowWaitsForThePollOfAnUnsureReview() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        f.answerFresh(pending: false)
        f.row.findingsPanel = true
        var draftRow = f.row
        draftRow.approve = nil
        draftRow.draft = .comment
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        try await f.unsureReview()
        #expect(!model.isEnabled(.approve, f.row))
        expectEqual(
            model.tip(.approve, f.row),
            "Bifrost can't tell whether GitHub saved your review, so click Refresh to "
                + "check.")
        #expect(!model.isEnabled(.comment, draftRow) && !model.isEnabled(.requestChanges, draftRow))
        #expect(model.isEnabled(.seeReview, f.row))
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub, .seeReview])
        model.approve(f.pr, click: UserClick())
        #expect(model.approval == nil && f.github.calls.isEmpty)
        await f.notFound()
        #expect(model.isEnabled(.approve, f.row) && model.isEnabled(.comment, draftRow))
        expectEqual(model.menuItems(f.pr), [.openInBifrost, .openOnGitHub, .approve, .seeReview])
        expectEqual(model.tip(.approve, f.row), "Approve this pull request on GitHub.")
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // When GitHub has a new review that may be the unsure one, only the user can tell. Approve then
    // sends nothing, and says why with the way to GitHub.
    @Test func approveLeadsToGitHubWhenOnlyTheUserCanTell() async throws {
        let f = try await ReviewRowFixture(.approve, draft: false)
        f.row.findingsPanel = true
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        try await f.unsureReview()
        let other = OwnReview(
            id: "PRR_other", state: .commented, commit: f.head.hex, body: "Another.", comments: [])
        f.github.answers[DraftQueries.ownReviewsName] = .success(DraftAnswers.ownReviews([other]))
        await f.pollAnswered()
        #expect(model.isEnabled(.approve, f.row))
        expectEqual(model.tip(.approve, f.row), ApproveRefusal.unclear.message)
        model.approve(f.pr, click: UserClick())
        await model.approval?.value
        #expect(model.error == ApproveRefusal.unclear.message && model.errorPR == f.pr)
        #expect(f.written.isEmpty && f.reviews.values.isEmpty)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // Cmd+click opens the https address of the PR on github.com, and only that address. It opens
    // no chat, also for a session that works. The PR number and Open on GitHub open the same
    // address.
    @Test func commandClickOpensOnlyAGitHubAddress() async throws {
        let p = Parts()
        let pr = try key("Owner-A/Repo.B#101")
        p.feed.snapshot.mine = [try mine(pr.text, .fixing(2))]
        p.feed.sessions[pr] = SessionRow.test(sessionId: "bifrost-test-pr-101", state: .working)
        let model = try p.model()
        model.click(pr, command: true)
        await model.opening?.value
        let address = "https://github.com/Owner-A/Repo.B/pull/101"
        expectEqual(p.opener.calls, [.browse(address)])
        #expect(p.feed.chats.isEmpty)
        model.choose(.openOnGitHub, for: pr)
        await model.opening?.value
        expectEqual(p.opener.calls, [.browse(address), .browse(address)])
        // A failed open shows its reason in the error line until the user closes it.
        p.opener.failure = .openFailed("The browser did not open.")
        model.click(pr, command: true)
        await model.opening?.value
        expectEqual(model.error, ActionRefusal.openFailed("The browser did not open.").message)
        model.closeError()
        #expect(model.error == nil)
        #expect(p.feed.commands.isEmpty)
    }

    // A double-click and Open in Bifrost open the review window on the PR of the row, and the
    // button in the header opens it as the menu bar does. A single click opens no window.
    @Test func theReviewWindowOpensFromThePanel() throws {
        let p = Parts()
        let pr = try key("owner-a/repo-a#1")
        p.feed.snapshot.toReview = [try toReview(pr.text, .newRequest)]
        let model = try p.model()
        var opened: [PRKey?] = []
        model.links.openWindow = { opened.append($0) }
        model.click(pr, command: false)
        #expect(opened.isEmpty)
        model.doubleClick(pr)
        model.choose(.openInBifrost, for: pr)
        model.openWindow()
        expectEqual(opened, [pr, pr, nil])
        expectEqual(model.windowTip, "Open PR Workspace")
        model.links.windowKey = { "\u{2318}P" }
        expectEqual(model.windowTip, "Open PR Workspace (\u{2318}P)")
    }

    // The row menu has only the items that apply to the row, in the order of the Electron menu,
    // and a choice that no longer applies to the row of now does nothing. The menu shows as the
    // Bifrost menu of the window.
    @Test func theMenuShowsOnlyTheItemsThatApply() async throws {
        let p = Parts()
        let new = try key("owner-a/repo-a#1")
        let paused = try key("owner-a/repo-a#2")
        let approved = try key("owner-a/repo-a#3")
        let waiting = try key("owner-a/repo-a#4")
        let own = try key("owner-a/repo-c#5")
        p.feed.snapshot.toReview = [
            try toReview(new.text, .newRequest),
            try toReview(paused.text, .paused(until: Feed.polled.addingTimeInterval(600))),
            try toReview(approved.text, .approvedByOthers),
            try toReview(waiting.text, .waitingForYou),
        ]
        p.feed.snapshot.mine = [try mine(own.text, .fork)]
        let model = try p.model()
        expectEqual(model.menuItems(new), [.openInBifrost, .openOnGitHub, .pause])
        expectEqual(model.menuItems(paused), [.openInBifrost, .openOnGitHub, .endPause])
        expectEqual(model.menuItems(approved), [.openInBifrost, .openOnGitHub, .remove])
        expectEqual(model.menuItems(waiting), [.openInBifrost, .openOnGitHub])
        expectEqual(model.menuItems(own), [.openInBifrost, .openOnGitHub])
        #expect(model.menuItems(try key("owner-a/repo-a#9")) == nil)
        expectEqual(
            ReviewsMenuItem.allCases.map(\.label),
            [
                "Open in Bifrost", "Open on GitHub", "Show in Event log", "Open session",
                "Approve", "Comment",
                "Request changes", "View the agent's review", "View your text", "Review",
                "Try again", "Remove",
                "Cancel review", "Stop session", "Snooze", "Unsnooze", "Review",
                "Address now", "Address Copilot comments",
                "Resolve now", "Push merge", "Discard merge", "Cancel", "Don't send the rest",
                "Discard these changes", "Clear",
            ])
        // A row offers the log only while something about its PR is wrong.
        var shown: [PRKey] = []
        model.links.hasProblem = { $0 == new }
        model.links.showInLog = { shown.append($0) }
        expectEqual(model.menuItems(new), [.openInBifrost, .openOnGitHub, .showInLog, .pause])
        for pr in [new, waiting] { model.choose(.showInLog, for: pr) }
        expectEqual(shown, [new])
        model.links.hasProblem = { _ in false }
        model.choose(.pause, for: new)
        model.choose(.endPause, for: paused)
        model.choose(.remove, for: approved)
        // These items do not apply to these rows.
        model.choose(.remove, for: new)
        model.choose(.pause, for: waiting)
        model.choose(.endPause, for: own)
        expectEqual(p.feed.commands, [.pause(new), .endPause(paused), .remove(approved)])
        // The Bifrost menu shows the items of the row, and follows the row of now.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        model.showMenu(new, at: NSPoint(x: 20, y: 300), in: window)
        #expect(p.menu.isOpen)
        let labels = p.menu.panels.first?.list.state.rows.map(\.spec?.label)
        expectEqual(labels, ["Open in Bifrost", "Open on GitHub", "Snooze"])
        p.feed.snapshot.toReview.removeAll { $0.id == new }
        #expect(await waitUntil { !p.menu.isOpen })
    }

    // In the window, a right-click and a Control-click on a row show its menu at the click, and
    // a Cmd+click opens its PR on GitHub. A click outside the rows does nothing.
    @Test func thePointerReachesTheRowUnderIt() async throws {
        let p = Parts()
        let pr = try key("owner-a/repo-a#1")
        p.feed.snapshot.toReview = [try toReview(pr.text, .newRequest)]
        let host = try p.host()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return host.rootView.frames.isPlaced(pr)
            })
        let rect = try #require(host.rootView.frames.items[pr])
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, y: CGFloat)
            -> NSEvent?
        {
            var point = CGPoint(x: rect.midX, y: y)
            if !host.isFlipped { point.y = host.bounds.height - point.y }
            return NSEvent.mouseEvent(
                with: type, location: host.convert(point, to: nil), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1)
        }
        host.rightMouseDown(with: try #require(event(.rightMouseDown, [], y: rect.midY)))
        #expect(p.menu.isOpen)
        p.menu.close()
        host.mouseDown(with: try #require(event(.leftMouseDown, .control, y: rect.midY)))
        #expect(p.menu.isOpen)
        p.menu.close()
        host.mouseDown(with: try #require(event(.leftMouseDown, .command, y: rect.midY)))
        await host.rootView.model.opening?.value
        expectEqual(p.opener.calls, [.browse("https://github.com/owner-a/repo-a/pull/1")])
        // Under the last row there is no row.
        let below = rect.maxY + 40
        #expect(!host.showMenu(try #require(event(.rightMouseDown, [], y: below))))
        #expect(!p.menu.isOpen && p.opener.calls.count == 1)
    }

    // A click on the x of a Reviewed or Closed row only ever clears it: a Cmd+click there clears
    // the row and opens nothing, while a Cmd+click elsewhere on the row still opens the PR.
    @Test func aCmdClickOnTheXOnlyClearsTheRow() async throws {
        let p = Parts()
        let pr = try key("owner-a/repo-d#311")
        p.feed.snapshot.closed = [try kept(pr.text, closure: .merged)]
        let host = try p.host()
        host.rootView.model.tab = .closed
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        let (frames, clears) = (host.rootView.frames, host.rootView.clears)
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return frames.isPlaced(pr) && clears.isPlaced(pr) && !clears.visible.isEmpty
            })
        let row = try #require(frames.items[pr])
        let x = try #require(clears.items[pr])
        #expect(row.contains(CGPoint(x: x.midX, y: x.midY)))
        func cmdClick(at point: CGPoint) -> NSEvent? {
            var point = point
            if !host.isFlipped { point.y = host.bounds.height - point.y }
            return NSEvent.mouseEvent(
                with: .leftMouseDown, location: host.convert(point, to: nil),
                modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1)
        }
        host.mouseDown(with: try #require(cmdClick(at: CGPoint(x: x.midX, y: x.midY))))
        #expect(p.feed.commands == [.clear([pr])] && p.opener.calls.isEmpty)
        host.mouseDown(with: try #require(cmdClick(at: CGPoint(x: row.minX + 4, y: row.midY))))
        await host.rootView.model.opening?.value
        expectEqual(p.opener.calls, [.browse("https://github.com/owner-a/repo-d/pull/311")])
        expectEqual(p.feed.commands, [.clear([pr])])
    }

    // A row that the list no longer draws can't take a right-click. With the list scrolled down,
    // the panel out of its window and rows above gone, the rows move up when it comes back, and a
    // right-click where a row was finds the row the list draws there now, or none.
    @Test func aRowTheListNoLongerDrawsTakesNoRightClick() async throws {
        let p = Parts()
        let keys = try (1...60).map { try key("owner-a/repo-a#\($0)") }
        p.feed.snapshot.toReview = try keys.map { try toReview($0.text, .teamRequest) }
        let host = try p.host()
        let frames = host.rootView.frames
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return frames.isPlaced(keys[0]) && !frames.visible.isEmpty
            })
        let scroll = try #require(firstScrollView(in: host))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 1000))
        scroll.reflectScrolledClipView(scroll.contentView)
        // The row that the list draws at the top of its view, once that's a later row.
        let top = CGPoint(x: frames.visible.midX, y: frames.visible.minY + 4)
        func atTop(_ pr: PRKey) -> Bool {
            frames.isPlaced(pr) && frames.items[pr]?.contains(top) == true
        }
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return keys[20...].contains { atTop($0) }
            })
        // Enough rows go that the old row ends up far above the view, past anything the list
        // would still draw there.
        let gone = 15
        let index = try #require(keys.firstIndex { atTop($0) })
        try #require(index >= gone && index + gone < keys.count)
        let old = keys[index]
        let place = try #require(frames.items[old])
        try #require(place.height * CGFloat(gone) > frames.visible.height * 1.5)
        window.contentView = NSView()
        #expect(host.window == nil)
        p.feed.snapshot.toReview.removeFirst(gone)
        window.contentView = host
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return frames.isPlaced(keys[index + gone])
            })
        var point = CGPoint(x: place.midX, y: place.midY)
        if !host.isFlipped { point.y = host.bounds.height - point.y }
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let found = host.row(at: event)
        #expect(found != old || frames.isPlaced(old))
        #expect(found.map { frames.isPlaced($0) } ?? true)
        host.rightMouseDown(with: event)
        expectEqual(p.menu.isOpen, (found != nil))
        p.menu.close()
    }

    // The Reviews panel over a chat, as in the report on 1.4.0. Over a My PRs row the chat's
    // frame takes no hit, no cursor update gets through to its terminal and the Reviews frame owns
    // the arrow there, so the terminal's I-beam can't show through. A right-click on the row opens
    // its menu, and it still does after another tab of the frame was in front: SwiftUI emptied
    // the row frames when the host left the window and gave none back when it returned.
    @Test func overAChatAMyPRsRowKeepsThePointerAndItsMenu() async throws {
        let p = Parts()
        let pr = try key("owner-a/repo-a#1")
        p.feed.snapshot.mine = [try mine(pr.text, .conflicts(nil))]
        let host = try p.host()
        host.rootView.model.tab = .mine
        let f = CanvasFixture()
        defer { f.close() }
        f.bodies.given[panel("reviews")] = host
        // The chat behind has a stand-in for its terminal, and the Reviews panel covers most of it.
        let chat = f.open("watchlist", at: rect(100, 100, 700, 500))
        let reviews = f.open("reviews", at: rect(300, 150, 600, 450))
        let terminal = try #require(f.bodies.views[panel("watchlist")])
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return host.rootView.frames.isPlaced(pr)
            })
        let row = try #require(host.rootView.frames.items[pr])
        var local = CGPoint(x: row.midX, y: row.midY)
        if !host.isFlipped { local.y = host.bounds.height - local.y }
        let point = f.canvas.convert(local, from: host)
        #expect(f.view(chat).frame.contains(point))
        expectEqual(f.mouse.hitView(at: point, in: f.canvas)?.isDescendant(of: host), true)
        #expect(f.view(chat).hitTest(point) == nil)
        #expect(f.view(chat).hitTest(CGPoint(x: 150, y: 300)) === terminal)
        let updated = f.mouse.send(.cursorUpdate, at: point, in: f.canvas)
        expectEqual(updated?.isDescendant(of: host), true)
        let inFrame = f.view(reviews).convert(point, from: f.canvas)
        let cursors = f.view(reviews).cursorAreas.filter { $0.rect.contains(inFrame) }
        #expect(cursors.count == 1 && cursors.first?.cursor === NSCursor.arrow)
        f.mouse.down(at: point, in: f.canvas, type: .rightMouseDown)
        #expect(p.menu.isOpen)
        p.menu.close()
        // Another tab of the frame comes to the front, so the host leaves the window, then the
        // Reviews tab comes back at the same size.
        let settings = f.open("settings", at: rect(400, 650, 300, 100))
        f.model.apply(.stack(settings, onto: reviews))
        #expect(host.window == nil)
        f.model.apply(.activate(panel("reviews")))
        #expect(host.window === f.window)
        #expect(
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return host.rootView.frames.isPlaced(pr)
            })
        f.mouse.down(at: point, in: f.canvas, type: .rightMouseDown)
        #expect(p.menu.isOpen)
        p.menu.close()
        #expect(terminal.rightPresses == 0 && terminal.passedOn.isEmpty)
    }

    // A refused store shows its message in place of the rows, with no tabs: another copy, a
    // newer version and an unknown version each have a friendly line.
    @Test func anotherCopyShowsItsLine() async throws {
        let p = Parts()
        p.feed.snapshot = ReviewsSnapshot(phase: .refused(.otherCopy))
        let model = try p.model()
        expectEqual(model.body, .notice("Reviews is running in another copy of Bifrost."))
        #expect(!model.showsTabs && model.lastChecked == nil && model.ghLine == nil)
        for failure in [ReviewsStoreError.laterVersion, .unknownVersion] {
            p.feed.snapshot = ReviewsSnapshot(phase: .refused(failure))
            expectEqual(model.body, .notice(failure.message))
        }
        expectEqual(
            ReviewsStoreError.laterVersion.message,
            "Reviews is off because a newer version of Bifrost saved its data. Update "
                + "this copy of Bifrost to use Reviews here.")
    }

    // Watch GitHub off shows the line and Open Settings. Before the first answer the panel says
    // that it checks GitHub. gh missing before the first good poll shows its line in place of
    // the rows, and a later failed poll keeps the rows with the gh line under them.
    @Test func eachStateOfReviewsHasItsBody() async throws {
        let p = Parts()
        p.feed.snapshot = ReviewsSnapshot(phase: .off)
        let model = try p.model()
        #expect(model.body == .off && !model.showsTabs)
        expectEqual(
            ReviewsPanelModel.offText,
            "Watch GitHub is off. Turn it on in Settings to see your pull requests.")
        model.openSettings()
        expectEqual(p.feed.settingsOpens, 1)
        p.feed.snapshot = ReviewsSnapshot(phase: .starting)
        #expect(model.body == .starting && !model.showsTabs)
        // With no claude, Reviews does not start in this run, and the panel says why.
        p.feed.snapshot = ReviewsSnapshot(phase: .noClaude)
        #expect(model.body == .notice(ReviewsPanelModel.noClaudeText) && !model.showsTabs)
        expectEqual(
            ReviewsPanelModel.noClaudeText,
            "Reviews needs Claude Code, and Bifrost can't find it. Install it, then open "
                + "Bifrost again.")
        #expect(model.lastChecked == nil && model.ghLine == nil)
        p.feed.snapshot = ReviewsSnapshot(phase: .on)
        #expect(model.body == .starting && !model.showsTabs)
        p.feed.snapshot.problem = .notInstalled
        #expect(model.body == .notice(GitHubError.notInstalled.message) && model.showsTabs)
        #expect(model.ghLine == nil)
        p.feed.snapshot.problem = .timedOut
        #expect(model.body == .failed && model.ghLine == "GitHub didn't answer in time.")
        p.feed.snapshot.lastPoll = Feed.polled
        p.feed.snapshot.toReview = [try toReview("owner-a/repo-a#1", .waitingForYou)]
        #expect(model.body == .rows && model.ghLine == "GitHub didn't answer in time.")
        p.feed.snapshot.problem = .notLoggedIn
        #expect(model.body == .rows && model.ghLine == GitHubError.notLoggedIn.message)
        model.refresh()
        expectEqual(p.feed.commands, [.refresh])
    }

    // GitHub answers with an error and leaves out a PR. The line stays until a whole answer, and a
    // failed poll has its own.
    @Test func aPartialAnswerSaysSoInThePanel() async throws {
        let p = Parts()
        let model = try p.model()
        p.feed.snapshot.mine = [try mine("owner-a/repo-a#7", .waiting)]
        #expect(model.gapLine == nil)
        p.feed.snapshot.mine = []
        p.feed.snapshot.gaps = PollAnswer(viewer: "user-v", errors: ["Something went wrong"]).gaps
        for tab in ReviewsPanelModel.tabs {
            model.tab = tab
            expectEqual(model.gapLine, "Some pull requests couldn't be read.")
        }
        p.feed.snapshot.problem = .timedOut
        #expect(model.gapLine == nil && model.ghLine == GitHubError.timedOut.message)
        p.feed.snapshot.problem = nil
        p.feed.snapshot.gaps = PollAnswer(viewer: "user-v").gaps
        #expect(model.gapLine == nil && model.ghLine == nil)
    }

    // GitHub has more than 50 PRs of yours. Only the tab with that list says so.
    @Test func aCutListSaysSo() async throws {
        let p = Parts()
        let model = try p.model()
        p.feed.snapshot.gaps = PollAnswer.Gaps(mine: 50)
        #expect(model.gapLine == nil)
        model.tab = .mine
        expectEqual(model.gapLine, "Showing only 50 of your pull requests.")
        p.feed.snapshot.gaps = PollAnswer.Gaps(toReview: 50)
        #expect(model.gapLine == nil)
        model.tab = .toReview
        expectEqual(model.gapLine, "Showing only 50 of the review requests.")
    }

    // A failed poll keeps the cross of the last good one, dimmed, and its tip says from when and
    // for which commit it is.
    @Test func anOldAnswerDimsItsMarks() async throws {
        let p = Parts()
        let model = try p.model()
        var row = try mine("owner-a/repo-a#7", .waiting)
        row.tag = RowLabel(text: "\u{2715}", tone: .red, tip: "2 checks failed")
        row.head = "4f2a91c"
        p.feed.snapshot.mine = [row]
        #expect(!model.marksAreOld && model.markTip(row) == "2 checks failed")
        p.feed.snapshot.problem = .timedOut
        #expect(model.marksAreOld)
        expectEqual(
            model.markTip(row),
            "2 checks failed. That was at 12:00 for commit 4f2a91c, and Bifrost couldn't "
                + "refresh since.")
        p.feed.snapshot.problem = nil
        #expect(!model.marksAreOld && model.markTip(row) == "2 checks failed")
    }

    // The hint of the automatic comment handling shows on My PRs until the consent, with Open
    // Settings.
    @Test func theHintShowsOnMyPRsUntilTheConsent() async throws {
        let p = Parts()
        p.feed.snapshot.needsConsent = true
        let model = try p.model()
        #expect(!model.showsHint)
        model.tab = .mine
        #expect(model.body == .empty && model.showsHint)
        expectEqual(
            ReviewsPanelModel.autoFixHint,
            "Want the agent to fix and answer new review comments for you? Turn on Address "
                + "comments on my PRs automatically in Settings.")
        p.feed.snapshot.needsConsent = false
        #expect(!model.showsHint)
    }

    // The Refresh icon turns only while the snapshot says that a refresh of the user runs, and
    // only while Reviews is on. With Reduce Motion on, or with no refresh, the icon stays still.
    @Test func theRefreshIconTurnsOnlyWhileARefreshOfTheUserRuns() throws {
        let p = Parts()
        let model = try p.model()
        #expect(!model.isRefreshing)
        p.feed.snapshot.refreshing = true
        #expect(model.isRefreshing)
        p.feed.snapshot.phase = .starting
        #expect(!model.isRefreshing)
        // The Refresh button of the panel gets the flag of the model.
        p.feed.snapshot.phase = .on
        p.feed.snapshot.refreshing = false
        #expect(!RefreshButton(model: model).turning)
        p.feed.snapshot.refreshing = true
        #expect(RefreshButton(model: model).turning)
        #expect(TurningIcon.turns(true, reduceMotion: false))
        #expect(!TurningIcon.turns(true, reduceMotion: true))
        #expect(!TurningIcon.turns(false, reduceMotion: false))
        expectEqual(TurningIcon.turn, WriteProgressLabel.turn)
        // The loader mark of a My PRs row is the one the row view turns with that same rule.
        #expect(RowText.ciRunningMark.loader && RowText.ciRunningMark.text.isEmpty)
    }

    // The display clock asks for new time texts at the start and at each tick, with no poll, and
    // "Last checked" follows the time of the panel. A release stops the clock.
    @Test func theDisplayClockRefreshesTheTimeTexts() async throws {
        let p = Parts()
        let model = try p.model()
        expectEqual(p.feed.timeRefreshes, 1)
        expectEqual(model.lastChecked, "Last checked 12:00")
        await p.clock.waitForSleepers(1)
        p.wall.date = Feed.polled.addingTimeInterval(86_400)
        let tick = model.tickTask
        p.clock.advance(by: ReviewsPanelModel.tick)
        await tick?.value
        expectEqual(p.feed.timeRefreshes, 2)
        expectEqual(model.lastChecked, "Last checked Tue 12:00")
        #expect(p.feed.commands.isEmpty)
        p.panels.releaseBody(for: .reviews)
        await p.clock.waitUntilNoSleepers()
    }
}
