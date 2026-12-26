import BifrostFoundation
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import Synchronization
import Testing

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

    @Test func anUpdateSavesTheConfigThroughTheStore() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "ui-state.json")
        let store = await openStore(file)
        let (model, _) = model(store)
        model.update(Self.one, .addTab)
        model.update(Self.one, .rename("Mine"))
        var expected = OverviewConfig.standard
        expected.apply(.addTab)
        expected.apply(.rename("Mine"))
        expectEqual(model.config(Self.one), expected)
        expectEqual(store.state.overviews[Self.one], expected.json)
        // Only the config of the panel changes. An action with no effect writes nothing.
        #expect(store.state.overviews[Self.two] == nil)
        model.update(Self.two, .activate("t99"))
        #expect(store.state.overviews[Self.two] == nil)
        await store.saveNow()
        await expectEqual(openStore(file).state.overviewConfig(Self.one), expected)
    }

    // An edit gives the config of now to a rule of the Overview Settings panel, inside the
    // change of the store. An edit with no effect writes nothing, and only an Overview panel
    // has a config.
    @Test func anEditChangesTheConfigOfNowThroughTheStore() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let store = await openStore(folder.url.appending(path: "ui-state.json"))
        let (model, _) = model(store)
        model.update(Self.one, .activate("t3"))
        model.edit(Self.one) { config in
            config = OverviewSettingsRules.setBoxOnly(config, tab: config.active, true)
        }
        #expect(model.config(Self.one).activeTab.filter.boxOnly)
        expectEqual(model.config(Self.one).active, "t3")
        expectEqual(store.state.overviews[Self.one], model.config(Self.one).json)
        model.edit(Self.two) { _ in }
        #expect(store.state.overviews[Self.two] == nil)
        model.edit(panel("overview-settings:1")) { $0.apply(.addTab) }
        #expect(store.state.overviews[panel("overview-settings:1")] == nil)
    }

    // A reader of a config gets a change of the store from any writer, also a write that does
    // not go through the model (for example the import or a later writer).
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
        var renamed = OverviewConfig.standard
        renamed.apply(.rename("Theirs"))
        store.change { $0.overviews[Self.one] = renamed.json }
        expectEqual(changes.withLock { $0 }, 1)
        expectEqual(model.config(Self.one).name, "Theirs")
    }

    @Test func aPanelWithNoConfigUsesTheStandardConfig() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (model, _) = model(await openStore(folder.url.appending(path: "ui-state.json")))
        expectEqual(model.config(Self.one), .standard)
        expectEqual(model.config(panel("overview:99")), .standard)
        // The active tab of the standard config is All.
        expectEqual(model.config(Self.one).activeTab.name, "All")
    }

    // The view rows are the rows of the active tab: its filter, then its sort. A change of the
    // active tab or of the sort changes them at once.
    @Test func theViewRowsFollowTheActiveTab() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let rows = FakeRowSource()
        rows.apply(
            rows: [
                SessionRow.test(sessionId: "b", name: "bravo"),
                SessionRow.test(sessionId: "p", name: "papa", state: .parked),
                SessionRow.test(sessionId: "a", name: "alpha", state: .working),
            ], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: rows)
        // All shows the sessions that run, by name.
        expectEqual(model.viewRows(Self.one).map(\.sessionId), ["a", "b"])
        model.update(Self.one, .sortBy("t1", .name))
        expectEqual(model.viewRows(Self.one).map(\.sessionId), ["b", "a"])
        model.update(Self.one, .activate("t5"))
        expectEqual(model.viewRows(Self.one).map(\.sessionId), ["p"])
        // The other Overview keeps its own config.
        expectEqual(model.viewRows(Self.two).map(\.sessionId), ["a", "b"])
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
            if opens { _ = model.nextAlertToOpen() } else { model.selectNextAlert(Self.one) }
            let session = try #require(model.selection.selectedId)
            seen.append(session)
            // In a chat it's the row that's selected, whatever line is above the table.
            if opens { model.select(.row(session)) }
            source.apply(rows: rows(looked: Set(seen).subtracting(["x", "y"])), error: nil)
        }
        expectEqual(seen, ["x", "y", "a", "b", "x"])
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

    // D takes the box of the finished session, and N goes on from there. A question and an error
    // keep theirs.
    @Test func dismissTakesTheBoxOfAFinishedSession() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        var failed = SessionRow.test(sessionId: "f", name: "f", state: .error)
        failed.alert = .red(.error, since: 20)
        source.apply(
            rows: [
                Self.alert("q", .question, since: 10), failed,
                Self.alert("a", .finished, since: 30), Self.alert("b", .finished, since: 40),
            ], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        func hint(_ canDismiss: Bool) -> KeyHints.Subject {
            .session(hasAgents: false, canMessage: true, canDismiss: canDismiss)
        }
        for spot in [OverviewSpot.ask("q"), .row("q"), .row("f")] {
            model.select(spot)
            model.dismiss()
        }
        expectEqual(source.looks, [])
        expectEqual(model.hintSubject, hint(false))
        model.select(.row("a"))
        expectEqual(model.hintSubject, hint(true))
        model.dismiss()
        expectEqual(source.looks, ["a"])
        expectEqual(model.selection.selectedId, "a")
        expectEqual(model.hintSubject, hint(false))
        model.selectNextAlert(Self.one)
        expectEqual(model.selection.selectedId, "b")
    }

    // A message to a busy session gets there once the session reads it.
    @Test func aWorkingSessionTakesAMessage() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = FakeRowSource()
        source.apply(rows: [SessionRow.test(state: .working)], error: nil)
        let (model, _) = model(
            await openStore(folder.url.appending(path: "ui-state.json")), rows: source)
        model.select(.row("s1"))
        expectEqual(model.hintSubject, .session(hasAgents: false, canMessage: true))
    }

    private static func alert(
        _ id: String, _ state: SessionActivity.State, since: Int
    ) -> SessionRow {
        var row = SessionRow.test(sessionId: id, name: id, state: .needsYou)
        row.activity = SessionActivity(state: state, since: since)
        row.alert = state == .question ? .red(.prompt, since: since) : .yellow(since: since)
        return row
    }
}
