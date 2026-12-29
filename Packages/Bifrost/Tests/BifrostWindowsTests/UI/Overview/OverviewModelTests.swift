import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Observation
import Synchronization
import Testing

@testable import BifrostSessions
@testable import BifrostWindows

// The Overview model: the config of each Overview through the UI state store, and the default
// open action of a double-click.
@Suite("Overview model", .testTimeLimit)
@MainActor
struct OverviewModelTests {
    private static let one = panel("overview:1")
    private static let two = panel("overview:2")

    private func openStore(_ file: URL) async -> UIStateStore {
        await UIStateStore.open(file: file, clock: ManualClock(), log: Recorder<StoreEvent>())
    }

    private func model(_ store: UIStateStore, rows: FakeRowSource = FakeRowSource())
        -> (OverviewModel, WindowLayoutModel)
    {
        let sessions = SessionListModel.reading(rows)
        let layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1200, h: 800)))
        let model = OverviewModel(
            store: store, sessions: sessions, selection: SelectionModel(list: sessions),
            layout: layout, clock: ManualClock(), now: { Date(timeIntervalSince1970: 0) })
        return (model, layout)
    }

    // What one Overview shows is saved, and the other keeps its own.
    @Test func aChangeOfOneOverviewIsSaved() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "ui-state.json")
        let store = await openStore(file)
        let (model, _) = model(store)
        model.edit(Self.one) { $0.showsDetails = true }
        var expected = OverviewConfig.standard
        expected.showsDetails = true
        expectEqual(model.config(Self.one), expected)
        expectEqual(model.config(Self.two), .standard)
        model.edit(Self.two) { _ in }
        #expect(store.state.overviews[Self.two] == nil)
        await store.saveNow()
        await expectEqual(openStore(file).state.overviewConfig(Self.one), expected)
        // Only an Overview has one.
        model.edit(panel("watchlist")) { $0.showsDetails = true }
        #expect(store.state.overviews[panel("watchlist")] == nil)
    }

    // A reader of a config gets a change of the store from any writer, also a write that does
    // not go through the model.
    @Test func aReaderOfAConfigGetsAChangeFromAnyWriter() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let store = await openStore(folder.url.appending(path: "ui-state.json"))
        let (model, _) = model(store)
        let changes = Mutex(0)
        withObservationTracking {
            _ = model.config(Self.one)
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        store.change { $0.overviews[Self.one] = ["details": true] }
        expectEqual(changes.withLock { $0 }, 1)
        #expect(model.config(Self.one).showsDetails)
    }

    // The default open action opens the chat of an owned session that is not parked. Another row
    // opens nothing.
    @Test func theOpenActionOpensOnlyTheChatOfAnOwnedSession() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let owned = "5a0e0001-0000-4000-8000-000000000001"
        let external = "5a0e0002-0000-4000-8000-000000000002"
        let parked = "5a0e0003-0000-4000-8000-000000000003"
        let rows = FakeRowSource()
        rows.apply(
            rows: [
                SessionRow.test(sessionId: owned),
                SessionRow.test(sessionId: external, kind: .external),
                SessionRow.test(sessionId: parked, state: .parked),
            ], error: nil)
        let (model, layout) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: rows)
        model.open(external)
        model.open(parked)
        #expect(layout.layout.frames.isEmpty)
        model.open(owned)
        expectEqual(layout.layout.topFrame?.active, panel("chat:\(owned)"))
        expectEqual(model.openChats, [try #require(SessionID(owned))])
    }

    // MARK: - The next alert

    // Two questions and two finished sessions. A look takes the box of a finished one away, so by
    // the next press it isn't in the list any more, and the key still goes on after it.
    @Test(arguments: [false, true])
    func theNextAlertKeepsItsPlaceWhenTheBoxGoes(opens: Bool) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        func rows(looked: Set<String> = []) -> [SessionRow] {
            [
                Self.alert("b", .finished, since: 40), Self.alert("x", .question, since: 10),
                Self.alert("a", .finished, since: 30), Self.alert("y", .question, since: 20),
            ].map { row in
                var row = row
                if looked.contains(row.sessionId) { row.alert = .none }
                return row
            }
        }
        source.apply(rows: rows(), error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        var seen: [String] = []
        for _ in 0..<5 {
            if opens { _ = model.nextAlertToOpen() } else { model.selectNextAlert() }
            let session = try #require(model.selection.selectedId)
            seen.append(session)
            // In a chat it's the row that's selected.
            if opens { model.select(.row(session)) }
            source.apply(rows: rows(looked: Set(seen).subtracting(["x", "y"])), error: nil)
        }
        expectEqual(seen, ["x", "y", "b", "a", "x"])
    }

    // An answered question goes, and what came after it is next. From a session that no key went
    // to, it's the top of the list.
    @Test func theNextAlertGoesOnAfterAnAnswer() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        let (x, y) = (Self.alert("x", .question, since: 10), Self.alert("y", .question, since: 10))
        let quiet = SessionRow.test(sessionId: "z", name: "z", state: .working)
        source.apply(rows: [x, y, quiet], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        expectEqual(model.nextAlertToOpen()?.session, "x")
        source.apply(
            rows: [SessionRow.test(sessionId: "x", name: "x", state: .working), y, quiet],
            error: nil)
        expectEqual(model.nextAlertToOpen()?.session, "y")
        source.apply(rows: [x, y, quiet], error: nil)
        model.select(.row("z"))
        expectEqual(model.nextAlertToOpen()?.session, "x")
    }

    // D dismisses or marks as read, whichever fits what's selected, and Undo takes them back one by
    // one, the last one first.
    @Test func dDismissesAndUndoTakesItBack() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        source.apply(
            rows: [
                Self.alert("q", .question, since: 10), Self.alert("a", .finished, since: 30),
                Self.alert("b", .finished, since: 40),
            ], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        var groups: [SessionGroup] { source.rows.map(\.group) }
        model.select(.row("q"))
        model.dismissSelected()
        expectEqual(groups, [.dismissed, .newResponse, .newResponse])
        expectEqual(model.noticeText, "Dismissed q")
        expectEqual(model.blocked, 0)
        // It was the last one, so another D does nothing. On the dismissed one it takes it back.
        model.dismissSelected()
        expectEqual(groups, [.dismissed, .newResponse, .newResponse])
        model.select(.row("q"))
        model.dismissSelected()
        expectEqual(groups, [.attention, .newResponse, .newResponse])
        expectEqual(model.blocked, 1)
        model.select(.row("q"))
        model.dismissSelected()
        model.mark(.markRead, ["q", "a", "b"])
        expectEqual(groups, [.dismissed, .idle, .idle])
        expectEqual(model.noticeText, "Marked 2 as read")
        // It never undoes itself with a second D.
        model.select(.row("a"))
        model.dismissSelected()
        expectEqual(groups, [.dismissed, .idle, .idle])
        model.undoMark()
        expectEqual(groups, [.dismissed, .newResponse, .newResponse])
        model.undoMark()
        expectEqual(groups, [.attention, .newResponse, .newResponse])
        model.undoMark()
        expectEqual(groups, [.dismissed, .newResponse, .newResponse])
    }

    // Undo leaves a session alone that has gone on since, and takes back the one before it.
    @Test func undoSkipsWhatHasGoneOn() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        let rows = [Self.alert("q", .question, since: 10), Self.alert("a", .finished, since: 30)]
        source.apply(rows: rows, error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        model.mark(.dismiss, ["q"])
        model.mark(.markRead, ["a"])
        // The next response of a came, and somebody opened it.
        var next = source.rows
        next[1] = Self.alert("a", .finished, since: 90)
        source.apply(rows: next, error: nil)
        model.look("a")
        model.undoMark()
        expectEqual(source.rows.map(\.group), [.attention, .idle])
        model.undoMark()
        expectEqual(source.rows.map(\.group), [.attention, .idle])
        // Undoing a Restore never dismisses the question that came after it.
        model.mark(.dismiss, ["q"])
        model.mark(.restore, ["q"])
        next = source.rows
        next[0] = Self.alert("q", .question, since: 95)
        source.apply(rows: next, error: nil)
        model.undoMark()
        expectEqual(source.rows.map(\.group), [.attention, .idle])
    }

    // The number on the Dock icon and the red dot count what can't go on without the user: not a
    // response, an error or the pull requests, and nothing that was dismissed.
    @Test func whatWasDismissedDoesNotCount() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        source.apply(
            rows: [
                Self.alert("q", .question, since: 10), Self.alert("p", .approval, since: 20),
                Self.alert("a", .finished, since: 30), Self.alert("e", .error, since: 40),
            ], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        model.pulls = PullsWaiting(toReview: ["one"])
        expectEqual(model.blocked, 2)
        model.mark(.dismiss, ["q"])
        expectEqual(model.blocked, 1)
        // A folder to trust counts, and nothing takes that away.
        let start = StartingSession(
            id: 1, name: "new", cwd: "/work/demo/web",
            refused: RefusedFolder(path: "/work/demo/web"))
        model.starting = { [start] }
        expectEqual(model.blocked, 2)
        model.select(.trust)
        model.dismissSelected()
        expectEqual(model.blocked, 2)
        #expect(model.attentionAction(.trust) == nil)
    }

    // The next question isn't the one that was dismissed, so it shows and counts.
    @Test func theNextQuestionShowsAgain() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        source.apply(rows: [Self.alert("q", .question, since: 10)], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        model.mark(.dismiss, ["q"])
        expectEqual(model.tiles.tiles.map(\.kind), [.dismissed])
        #expect(model.tiles.alerts.isEmpty)
        source.apply(rows: [Self.alert("q", .question, since: 50)], error: nil)
        expectEqual(model.tiles.tiles.map(\.kind), [.attention])
        expectEqual(model.blocked, 1)
    }

    // Pull requests are dismissed as one. They stay so while there are fewer, and one that's new
    // brings them back.
    @Test func dismissedPullRequestsComeBackWithANewOne() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (model, _) = model(await openStore(folder.url.appending(path: "ui-state.json")))
        model.pulls = PullsWaiting(toReview: ["a", "b"], failedChecks: ["c"])
        model.select(.pulls(.failedChecks))
        model.dismissSelected()
        #expect(model.arePullsDismissed)
        // They all went at once, so there's nothing to go on to.
        #expect(model.selectedSpot == nil)
        model.undoMark()
        #expect(!model.arePullsDismissed)
        model.mark(.pulls(.review))
        model.pulls = PullsWaiting(toReview: ["a"])
        #expect(model.arePullsDismissed)
        // B went and came back, and that's new too.
        model.pulls = PullsWaiting(toReview: ["a", "b"])
        #expect(!model.arePullsDismissed)
        model.mark(.pulls(.review))
        model.pulls = PullsWaiting(toReview: ["a"], failedChecks: ["a"])
        #expect(!model.arePullsDismissed)
        // An Undo from before that leaves it as it is.
        model.mark(.pulls(.review))
        model.mark(.pulls(.review))
        model.pulls = PullsWaiting(toReview: ["a", "z"], failedChecks: ["a"])
        model.undoMark()
        #expect(!model.arePullsDismissed)
    }

    // From the menu of the panel and from the heading, and Undo takes all of them back at once.
    @Test func allOfThemAtOnce() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        let rows = [
            Self.alert("q", .question, since: 10), Self.alert("a", .finished, since: 30),
            Self.alert("b", .finished, since: 40),
        ]
        source.apply(rows: rows, error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        var groups: [SessionGroup] { source.rows.map(\.group) }
        model.markAllRead(model.tiles[.newResponse]?.spots ?? [])
        expectEqual(groups, [.attention, .idle, .idle])
        model.undoMark()
        expectEqual(groups, [.attention, .newResponse, .newResponse])
        model.mark(.dismiss, ["q"])
        model.pulls = PullsWaiting(toReview: ["one"])
        model.mark(.pulls(.review))
        expectEqual(model.dismissedCount, 2)
        model.restoreAll()
        expectEqual(model.dismissedCount, 0)
        expectEqual(groups, [.attention, .newResponse, .newResponse])
    }

    // A response that somebody marked as unread is only that, so it's under New responses again
    // and nothing waits for the user.
    @Test func markedAsUnreadIsOnlyThat() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        source.apply(rows: [Self.alert("a", .finished, since: 30)], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        model.look("a")
        expectEqual(source.rows[0].group, .idle)
        expectEqual(model.attentionAction(.row("a")), .markUnread)
        // It's only in the menus, so D leaves it as it is.
        model.select(.row("a"))
        model.dismissSelected()
        expectEqual(source.rows[0].group, .idle)
        model.mark(.row("a"))
        expectEqual(source.rows[0].group, .newResponse)
        expectEqual(source.rows[0].alert.since, 30)
        expectEqual(model.blocked, 0)
    }

    // MARK: - The card

    // It's about what's selected. In Needs attention it goes on to the next one, so somebody can
    // answer them one after the other, and it closes with the last.
    @Test func theCardGoesOnToTheNextOne() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        source.apply(
            rows: [
                Self.alert("q", .question, since: 10), Self.alert("p", .approval, since: 20),
                Self.alert("a", .finished, since: 30), Self.alert("b", .finished, since: 40),
            ], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        // Nothing's selected, so there's nothing to show.
        model.showCard(in: Self.one)
        #expect(model.card == nil)
        model.select(.row("q"))
        model.showCard(in: Self.one)
        expectEqual(model.card, OverviewCard(subject: .spot(.row("q")), panel: Self.one))
        model.dismissSelected()
        expectEqual(model.card?.spot, .row("p"))
        model.dismissSelected()
        #expect(model.card == nil)
        // A response that's read is dealt with, and the selection still goes on.
        model.select(.row("b"))
        model.showCard(in: Self.one)
        model.dismissSelected()
        #expect(model.card == nil)
        expectEqual(model.selectedSpot, .row("a"))
        // The selection takes an open card along, and so does the next alert.
        source.apply(rows: [Self.alert("q", .question, since: 90)] + source.rows, error: nil)
        model.showCard(in: Self.one)
        model.selectNextAlert()
        expectEqual(model.card?.spot, .row("q"))
        // Something else that selects a session takes it from under the card.
        model.selection.selectedId = "a"
        #expect(model.card == nil)
    }

    // The card has what there is to read, also beside Selected Item. Details that open take its
    // place, and they stay when another card comes.
    @Test func theCardShowsBesideSelectedItemAndTheDetails() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        source.apply(rows: [Self.alert("q", .question, since: 10)], error: nil)
        let (model, layout) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        layout.apply(.open(.selectedItem))
        model.select(.row("q"))
        model.showCard(in: Self.one)
        #expect(model.card != nil)
        layout.apply(.close(.selectedItem))
        #expect(model.card != nil)
        model.toggleDetails(Self.one)
        #expect(model.card == nil && model.config(Self.one).showsDetails)
        model.showCard(in: Self.one)
        #expect(model.card != nil && model.config(Self.one).showsDetails)
        // It opens the session, and then there's no more use for the card.
        model.open(.row("q"))
        #expect(model.card == nil)
    }

    private static func alert(
        _ id: String, _ state: SessionActivity.State, since: Int
    ) -> SessionRow {
        var row = SessionRow.test(sessionId: id, name: id, state: .needsYou)
        row.activity = SessionActivity(state: state, since: since)
        row.alert =
            switch state {
            case .question, .approval: .red(.prompt, since: since)
            case .error: .red(.error, since: since)
            default: .yellow(since: since)
            }
        if state == .error { row.state = .error }
        return row
    }
}
