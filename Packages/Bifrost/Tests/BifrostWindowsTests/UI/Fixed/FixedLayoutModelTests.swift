// The Fixed layout's model: the picked session, the tabs in the middle, the right column's fold
// and where each window action goes while the model is the layout's router.
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

@MainActor
@Suite("the Fixed layout model", .testTimeLimit)
struct FixedLayoutModelTests {
    // The model on a list with the rows s1, s2 and s3 and a UI store in a new folder, as
    // ActionsHarness sets them up, with the layout routing through it over an Overview frame.
    @MainActor
    private final class Parts {
        let rows = FakeRowSource()
        let selection: SelectionModel
        let folder: TemporaryFolder
        let store: UIStateStore
        let layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1200, h: 800)))
        let model: FixedLayoutModel
        private(set) var changes = 0

        init(folded: Bool = false) async throws {
            rows.apply(ids: [s1, s2, s3])
            selection = SelectionModel(list: .reading(rows))
            folder = try TemporaryFolder()
            store = await UIStateStore.open(
                file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
                log: Recorder<StoreEvent>())
            if folded { store.change { $0.fixedRightFolded = true } }
            model = FixedLayoutModel(selection: selection, store: store)
            model.onChange = { [weak self] in self?.changes += 1 }
            layout.apply(.open(.overview(1)))
            layout.router = model
        }

        deinit { folder.remove() }
    }

    @Test func anOpenOfAChatPicksItsSessionAndLeavesTheLayout() async throws {
        let p = try await Parts()
        #expect(p.layout.router === p.model)
        let before = p.layout.layout
        let session = try #require(SessionID(s2))
        p.layout.apply(.open(.chat(session)))
        expectEqual(p.selection.selectedId, s2)
        expectEqual(p.model.chatSession, session)
        expectEqual(p.model.front, .chat)
        #expect(p.model.topPanel == nil)
        expectEqual(p.layout.layout, before)
        expectEqual(p.changes, 1)
    }

    @Test func aPanelOpensInTheMiddleAndCloseActiveClosesIt() async throws {
        let p = try await Parts()
        let before = p.layout.layout
        p.layout.apply(.open(.dailyUpdate))
        expectEqual(p.model.opened, [.dailyUpdate])
        expectEqual(p.model.front, .panel(.dailyUpdate))
        expectEqual(p.model.topPanel, .dailyUpdate)
        p.layout.apply(.closeActive)
        #expect(p.model.opened.isEmpty)
        expectEqual(p.model.front, .chat)
        // With the chat in front Close Panel does nothing, and the Overview stays put.
        p.layout.apply(.closeActive)
        expectEqual(p.layout.layout, before)
        // The Watchlist and the Overviews are hidden in Fixed, and nothing moves a hidden frame.
        let frame = try #require(before.frame(of: .overview(1))).id
        p.layout.apply(.open(.watchlist))
        p.layout.apply(.open(.overview(2)))
        p.layout.apply(.setRect(frame, LayoutRect(x: 40, y: 40, w: 500, h: 300)))
        p.layout.apply(.dropFocus)
        expectEqual(p.layout.layout, before)
        #expect(p.model.opened.isEmpty)
    }

    @Test func twoPanelsStackAndClosingTheFrontShowsTheOneBelow() async throws {
        let p = try await Parts()
        p.layout.apply(.open(.dailyUpdate))
        p.layout.apply(.open(.eventLog))
        expectEqual(p.model.opened, [.dailyUpdate, .eventLog])
        expectEqual(p.model.front, .panel(.eventLog))
        // An open of a tab that's already there moves it last, in front.
        p.layout.apply(.open(.dailyUpdate))
        expectEqual(p.model.opened, [.eventLog, .dailyUpdate])
        expectEqual(p.model.front, .panel(.dailyUpdate))
        p.layout.apply(.close(.dailyUpdate))
        expectEqual(p.model.opened, [.eventLog])
        expectEqual(p.model.front, .panel(.eventLog))
        // Closing a tab behind the chat leaves the chat in front, and only a tab can come forward.
        p.model.showFront(.chat)
        p.model.close(.eventLog)
        p.model.showFront(.panel(.trust))
        #expect(p.model.opened.isEmpty)
        expectEqual(p.model.front, .chat)
    }

    @Test func aPickBringsTheChatToTheFrontAndKeepsTheTabs() async throws {
        let p = try await Parts()
        p.layout.apply(.open(.dailyUpdate))
        p.model.pick(s1)
        expectEqual(p.selection.selectedId, s1)
        expectEqual(p.model.chatSession, SessionID(s1))
        expectEqual(p.model.front, .chat)
        expectEqual(p.model.opened, [.dailyUpdate])
    }

    @Test func aSelectionFromElsewhereBringsTheChatToTheFront() async throws {
        let p = try await Parts()
        p.layout.apply(.open(.dailyUpdate))
        let opened = p.changes
        p.selection.selectedId = s3
        await waitUntil { p.model.front == .chat }
        expectEqual(p.model.chatSession, SessionID(s3))
        expectEqual(p.model.opened, [.dailyUpdate])
        expectEqual(p.changes, opened + 1)
        // Losing the row is a change of the chat too, but it leaves the panel in front.
        p.model.showFront(.panel(.dailyUpdate))
        let shown = p.changes
        p.rows.apply(ids: [s1, s2])
        await waitUntil { p.changes == shown + 1 }
        #expect(p.model.chatSession == nil)
        expectEqual(p.model.front, .panel(.dailyUpdate))
    }

    @Test func aPickThenAnOpenKeepsThePanelInFront() async throws {
        let p = try await Parts()
        p.model.pick(s2)
        p.layout.apply(.open(.dailyUpdate))
        // Dropping the row gives a change the observation can only report after it has seen the
        // pick's selection.
        let before = p.changes
        p.rows.apply(ids: [s1, s3])
        await waitUntil { p.changes == before + 1 }
        expectEqual(p.model.front, .panel(.dailyUpdate))
    }

    // Only a change of what the columns show calls onChange: asking again for what already shows
    // doesn't, and nor does a row update that keeps the picked row.
    @Test func nothingNewShownCallsNoOnChange() async throws {
        let p = try await Parts()
        p.model.pick(s2)
        p.model.pick(s2)
        p.model.showFront(.chat)
        p.layout.apply(.open(.dailyUpdate))
        p.layout.apply(.open(.dailyUpdate))
        p.model.setWidth(1440)
        p.model.setWidth(1440)
        expectEqual(p.changes, 3)
        let changed = TestSignal()
        p.model.onChange = { changed.send() }
        p.rows.apply(ids: [s2, s3])
        await expectEqual(changed.value(within: .milliseconds(300)), false)
        expectEqual(p.model.chatSession, SessionID(s2))
    }

    @Test func anOpenOfReviewsShowsAFoldedRightColumn() async throws {
        let p = try await Parts(folded: true)
        p.model.setWidth(1440)
        #expect(p.model.fold.folded)
        #expect(!p.model.rightShows)
        let before = p.layout.layout
        p.layout.apply(.open(.reviews))
        #expect(p.model.rightShows)
        #expect(!p.store.state.fixedRightFolded)
        #expect(p.model.opened.isEmpty)
        expectEqual(p.layout.layout, before)
        // Opened on a wide window, the column still folds by itself when the window narrows.
        p.model.setWidth(900)
        #expect(!p.model.rightShows)
        // On a narrow window an open shows it there.
        let narrow = try await Parts()
        narrow.model.setWidth(900)
        #expect(!narrow.model.rightShows)
        narrow.layout.apply(.open(.serviceStatus))
        #expect(narrow.model.rightShows)
    }

    @Test func aToggleSavesTheFoldInTheUIState() async throws {
        let p = try await Parts()
        p.model.setWidth(1440)
        #expect(p.model.rightShows)
        p.model.toggleRight()
        #expect(!p.model.rightShows)
        #expect(p.store.state.fixedRightFolded)
        #expect(FixedLayoutModel(selection: p.selection, store: p.store).fold.folded)
        p.model.toggleRight()
        #expect(p.model.rightShows)
        #expect(!p.store.state.fixedRightFolded)
        p.model.setWidth(900)
        #expect(!p.model.rightShows)
        #expect(!p.model.fold.folded)
        #expect(!p.store.state.fixedRightFolded)
    }

    // Opening a module from Settings > Modules opens each of its panels (ModuleHub.open), and in
    // Fixed each one becomes a tab after those already there, the last in front, with the hidden
    // layout left as it was. Heimdall's approval panel opens in the middle the same way, so an
    // approval for the module shows in Fixed too.
    @Test func openingEveryPanelOfAModuleAddsATabEach() async throws {
        let p = try await Parts()
        let before = p.layout.layout
        let panels = ["main", "inbox", "archive"].map { PanelID.module(id: "notes", panel: $0) }
        p.layout.apply(.open(.dailyUpdate))
        for panel in panels { p.layout.apply(.open(panel)) }
        expectEqual(p.model.opened, [.dailyUpdate] + panels)
        expectEqual(p.model.front, .panel(panels[2]))
        expectEqual(p.model.topPanel, panels[2])
        expectEqual(Array(p.model.panels.suffix(4)), [.dailyUpdate] + panels)
        // Opening one that's already a tab brings it to the front, last, as for any tab.
        p.layout.apply(.open(panels[0]))
        expectEqual(p.model.opened, [.dailyUpdate, panels[1], panels[2], panels[0]])
        expectEqual(p.model.front, .panel(panels[0]))
        p.layout.apply(.open(.heimdall))
        expectEqual(p.model.front, .panel(.heimdall))
        expectEqual(p.layout.layout, before)
    }

    // Developer mode going off, or a Remove, closes each of the module's open panels through the
    // layout (ModuleHub.closeAll). In Fixed each close takes its tab away, and it still reaches
    // the hidden layout, so a frame that held the panel before the switch goes too and nothing of
    // the module is left for the switch back. The other tabs and frames stay.
    @Test func aModuleCloseClosesItsTab() async throws {
        let p = try await Parts()
        let main = PanelID.module(id: "notes", panel: "main")
        let inbox = PanelID.module(id: "notes", panel: "inbox")
        p.layout.router = nil
        p.layout.apply(.open(inbox))
        p.layout.router = p.model
        let held = p.layout.layout
        p.layout.apply(.open(.dailyUpdate))
        p.layout.apply(.open(main))
        p.layout.apply(.open(inbox))
        expectEqual(p.model.opened, [.dailyUpdate, main, inbox])
        expectEqual(p.layout.layout, held)
        for panel in [main, inbox].sorted() {
            expectEqual(
                FixedRouting.route(.close(panel), opened: p.model.opened), .closeInMiddle(panel))
            p.layout.apply(.close(panel))
        }
        expectEqual(p.model.opened, [.dailyUpdate])
        expectEqual(p.model.front, .panel(.dailyUpdate))
        #expect(p.layout.layout.frame(of: inbox) == nil)
        #expect(p.layout.layout.frame(of: .overview(1)) != nil)
        // A close of a module panel that's no tab still reaches the hidden layout.
        p.layout.router = nil
        p.layout.apply(.open(main))
        p.layout.router = p.model
        p.layout.apply(.close(main))
        #expect(p.layout.layout.frame(of: main) == nil)
        expectEqual(p.model.opened, [.dailyUpdate])
    }

    // Closing the picked chat, from Close window or after a Stop or a Delete, clears the pick and
    // still reaches the hidden layout, where a frame may hold the chat too. Closing another chat
    // leaves the pick alone.
    @Test func closingThePickedChatClearsThePick() async throws {
        let p = try await Parts()
        let one = try #require(SessionID(s1))
        let two = try #require(SessionID(s2))
        p.layout.router = nil
        p.layout.apply(.open(.chat(one)))
        p.layout.apply(.open(.chat(two)))
        p.layout.router = p.model
        p.model.pick(s1)
        expectEqual(p.model.shownChat, one)
        p.layout.apply(.close(.chat(two)))
        expectEqual(p.selection.selectedId, s1)
        #expect(p.layout.layout.frame(of: .chat(two)) == nil)
        p.layout.apply(.close(.chat(one)))
        #expect(p.selection.selectedId == nil)
        #expect(p.model.shownChat == nil)
        #expect(p.layout.layout.frame(of: .chat(one)) == nil)
    }

    // Every pick tells the shell, also one of the session already picked, so its chat can take the
    // focus again.
    @Test func everyPickTellsTheShell() async throws {
        let p = try await Parts()
        let two = try #require(SessionID(s2))
        var picks = 0
        p.model.onPick = { picks += 1 }
        p.model.pick(s1)
        p.model.pick(s1)
        expectEqual(picks, 2)
        p.layout.apply(.open(.chat(two)))
        expectEqual(picks, 3)
    }

    @Test func closeAllEmptiesTheMiddle() async throws {
        let p = try await Parts()
        let session = try #require(SessionID(s1))
        p.model.pick(s1)
        p.layout.apply(.open(.dailyUpdate))
        p.layout.apply(.open(.eventLog))
        let held = [PanelID.chat(session)] + FixedLayoutModel.rightPanels
        expectEqual(p.model.panels, held + [.dailyUpdate, .eventLog])
        p.model.closeAll()
        #expect(p.model.opened.isEmpty)
        expectEqual(p.model.front, .chat)
        #expect(p.model.topPanel == nil)
        expectEqual(p.model.panels, held)
    }

    @Test func sendMessageShowsTheSelectedChat() async throws {
        let p = try await Parts()
        p.layout.apply(.open(.dailyUpdate))
        // As Send message from a row's menu does it: select, then open the Selected Item.
        p.selection.selectedId = s2
        p.layout.apply(.open(.selectedItem))
        expectEqual(p.model.front, .chat)
        expectEqual(p.model.chatSession, SessionID(s2))
        #expect(p.layout.layout.frame(of: .selectedItem) == nil)
        // That selection counts as seen, so its late observation leaves a newer tab in front.
        p.layout.apply(.open(.eventLog))
        let before = p.changes
        p.rows.apply(ids: [s1])
        await waitUntil { p.changes == before + 1 }
        expectEqual(p.model.front, .panel(.eventLog))
    }
}
