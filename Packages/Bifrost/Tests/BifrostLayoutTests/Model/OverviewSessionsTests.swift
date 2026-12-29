import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostLayout

// The sessions inside an Overview (docs/behaviour/windows.md, "Sessions in the Overview"): where
// Open, Open beside and Open in own panel put one that's in no place yet, a tab, beside the tabs or
// in a panel of its own.

private let area = size(h: 900, w: 1400)
private let overview = panel("overview:1")
private let other = panel("overview:2")
private let chats = (1...5).map { panel("chat:123e4567-e89b-12d3-a456-42661417400\($0)") }
private let (one, two, three, four) = (chats[0], chats[1], chats[2], chats[3])

private func run(_ actions: [WindowAction], from start: WindowLayout? = nil) -> WindowLayout {
    var layout = start ?? WindowLayout(bounds: area)
    for action in actions { layout.apply(action) }
    return layout
}

private func inside(_ layout: WindowLayout, _ overview: PanelID = overview) -> OverviewSessions {
    layout.inside[overview] ?? OverviewSessions()
}

@Suite("the sessions inside an Overview")
struct OverviewSessionsTests {
    // MARK: - Open

    @Test func aSessionOpensAsATabAndClosesNothing() {
        let layout = run([.open(overview), .open(one), .open(two)])
        expectEqual(inside(layout).tabs, [one, two])
        expectEqual(inside(layout).front, two)
        expectEqual(layout.focusedPanel, two)
        expectEqual(layout.frames.count, 1)
    }

    @Test func withNoOverviewItHasAPanel() {
        expectEqual(run([.open(one)]).frames.map(\.panels), [[one]])
        let minimised = run([.open(overview), .minimise(frameID(1)), .open(one)])
        expectEqual(minimised.frame(of: one)?.active, one)
    }

    @Test func openGoesToWhereItIs() {
        let start = run([.open(overview), .open(one), .open(two), .beside(three), .ownPanel(four)])
        for chat in [one, two, three, four] {
            let layout = run([.open(chat)], from: start)
            expectEqual(layout.focusedPanel, chat)
            expectEqual(Set(layout.openPanels), Set(start.openPanels))
            expectEqual(layout.frame(of: four)?.panels, [four])
        }
        // One that's in view already lights up, and a tab doesn't.
        expectEqual(start.place(from: .open(one)), nil)
        expectEqual(start.place(from: .open(three)), three)
        expectEqual(start.place(from: .open(four)), four)
        expectEqual(start.place(from: .ownPanel(four)), four)
        expectEqual(start.place(from: .beside(three)), three)
        expectEqual(start.place(from: .beside(one)), nil)
    }

    @Test func theOverviewUsedLastTakesIt() {
        let two = run([.open(overview), .open(other), .open(one)])
        expectEqual(inside(two, other).tabs, [one])
        let clicked = run([.open(overview), .open(other), .focus(frameID(1)), .open(one)])
        expectEqual(inside(clicked).tabs, [one])
    }

    // MARK: - Beside

    @Test func aThirdBesidePutsTheFirstOneBackWithTheTabs() {
        let layout = run([.open(overview), .open(one)] + [two, three, four].map { .beside($0) })
        expectEqual(inside(layout).tabs, [one, two])
        expectEqual(inside(layout).beside, [three, four])
        expectEqual(layout.focusedPanel, four)
    }

    @Test func thereIsAlwaysATab() {
        let only = run([.open(overview), .beside(one)])
        expectEqual(inside(only).tabs, [one])
        expectEqual(inside(only).beside, [])
        let closed = run([.open(overview), .open(one), .beside(two), .close(one)])
        expectEqual(inside(closed).tabs, [two])
        expectEqual(inside(closed).front, two)
    }

    // MARK: - A panel of its own, and back

    @Test func aPanelOfItsOwnComesOutOfTheOverviewAndGoesBack() {
        let place = rect(h: 400, w: 500, x: 40, y: 60)
        let out = run([.open(overview), .open(one), .open(two), .ownPanel(one, at: place)])
        expectEqual(inside(out).tabs, [two])
        expectEqual(out.frame(of: one)?.rect, place)
        let back = run([.tab(one)], from: out)
        expectEqual(back.frame(of: one), nil)
        expectEqual(inside(back).tabs, [two, one])
        // Its next panel is where the last one was.
        expectEqual(run([.ownPanel(one)], from: back).frame(of: one)?.rect, place)
        let beside = run([.beside(one)], from: out)
        expectEqual(beside.frame(of: one), nil)
        expectEqual(inside(beside).beside, [one])
    }

    @Test func onlyAChatGoesInside() {
        let layout = run([.open(overview), .tab(panel("event-log")), .beside(panel("watchlist"))])
        expectEqual(inside(layout).all, [])
        expectEqual(layout.frames.count, 1)
    }

    // MARK: - Closing

    @Test func theTabToTheLeftComesAfterAClose() {
        let start = run([.open(overview)] + [one, two, three].map { .open($0) })
        let last = run([.closeActive], from: start)
        expectEqual(inside(last).front, two)
        expectEqual(last.focusedPanel, two)
        let first = run([.open(one), .closeActive], from: start)
        expectEqual(inside(first).front, two)
        // With the keyboard in the tiles it's the Overview that closes.
        let tiles = run([.focusList(overview), .closeActive], from: start)
        #expect(tiles.frames.isEmpty)
    }

    @Test func aClosedOverviewKeepsItsSessions() {
        let closed = run([.open(overview), .open(one), .beside(two), .close(overview)])
        #expect(!closed.isOpen(one))
        expectEqual(closed.openPanels, [])
        let back = run([.open(overview)], from: closed)
        expectEqual(inside(back).tabs, [one])
        expectEqual(inside(back).beside, [two])
        // Meanwhile it opens like any other session, and is in one place.
        let own = run([.open(one)], from: closed)
        expectEqual(own.frame(of: one)?.panels, [one])
        expectEqual(inside(own).all, [two])
    }

    // MARK: - While somebody types

    @Test func whatNobodyWaitsForStaysBehind() {
        let layout = run([.open(overview), .open(one), .show(two)])
        expectEqual(inside(layout).tabs, [one, two])
        expectEqual(layout.focusedPanel, one)
        expectEqual(inside(layout).front, one)
    }

    @Test func anotherSessionTakesItsPlace() {
        let layout = run([.open(overview), .open(one), .beside(two), .replace(two, with: three)])
        expectEqual(inside(layout).beside, [three])
        expectEqual(layout.focusedPanel, three)
    }

    // MARK: - Saving

    @Test func theyAreBackAfterARestart() throws {
        let layout = run([
            .open(overview), .open(one), .open(two), .open(one), .beside(three),
            .sizeTiles(overview, TilesSize(width: 520)), .ownPanel(four),
        ])
        var state = UIState()
        state.current = layout.snapshot
        let file = try JSONFile.encode(state)
        let read = try #require(JSONDecoder().decode(UIState.self, from: file).current)
        let back = run([.load(read)])
        expectEqual(inside(back).tabs, [one, two])
        expectEqual(inside(back).front, one)
        expectEqual(inside(back).beside, [three])
        expectEqual(inside(back).tiles, TilesSize(width: 520))
        expectEqual(back.frame(of: four)?.panels, [four])
        // Nobody clicked in one yet.
        expectEqual(inside(back).focus, nil)
    }

    // What can't be right goes alone: no session, a session twice, one that's in a frame too, more
    // beside than there's room for, and an Overview or a size that isn't one.
    @Test func aBadSavedSessionGoesAlone() throws {
        let text = """
            {"version": 1, "current": {"frames": [
              {"panels": ["overview:1"], "active": "overview:1", "minimised": false,
               "locked": false, "rect": {"x": 0, "y": 0, "w": 900, "h": 600}},
              {"panels": ["\(four.text)"], "active": "\(four.text)", "minimised": false,
               "locked": false, "rect": {"x": 900, "y": 0, "w": 400, "h": 600}}
            ], "memory": {}, "inside": {
              "overview:1": {"tabs": ["\(one.text)", "chat:", 7, "\(one.text)", "settings"],
                "active": "\(two.text)", "beside": ["\(four.text)", "\(three.text)"],
                "tilesWidth": -3, "tilesHeight": 300},
              "settings": {"tabs": ["\(two.text)"]}, "overview:2": 5
            }}}
            """
        let read = try JSONDecoder().decode(UIState.self, from: Data(text.utf8))
        let layout = run([.load(try #require(read.current))])
        expectEqual(inside(layout).tabs, [one])
        expectEqual(inside(layout).front, one)
        expectEqual(inside(layout).beside, [three])
        expectEqual(inside(layout).tiles, TilesSize(height: 300))
        expectEqual(layout.frame(of: four)?.panels, [four])
        expectEqual(Array(layout.inside.keys), [overview])
    }

    // An older Bifrost reads it as it always did.
    @Test func aFileWithoutSessionsInsideIsAsBefore() throws {
        var state = UIState()
        state.current = run([.open(overview), .ownPanel(one)]).snapshot
        let text = String(decoding: try JSONFile.encode(state), as: UTF8.self)
        #expect(!text.contains("inside"))
    }

    // A layout that an older Bifrost saved has its sessions in frames, also with an Overview there.
    @Test func anOlderLayoutKeepsItsFrames() {
        let old = LayoutSnapshot(
            frames: [
                SavedFrame(
                    panels: [overview], active: overview, rect: rect(h: 400, w: 700, x: 0, y: 0),
                    minimised: false, locked: false),
                SavedFrame(
                    panels: [one, two], active: two, rect: rect(h: 500, w: 600, x: 700, y: 0),
                    minimised: false, locked: false),
            ], memory: [:])
        let layout = run([.load(old)])
        expectEqual(layout.frames.map(\.panels), [[overview], [one, two]])
        expectEqual(run([.open(one)], from: layout).frame(of: one)?.panels, [one, two])
        #expect(layout.inside.isEmpty)
    }
}
