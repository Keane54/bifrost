import BifrostLayout
import BifrostTestSupport
import Testing

// How an Overview shares out its panel, and where a session goes that's dropped on it
// (docs/behaviour/windows.md, "Sessions in the Overview").

private let overview = panel("overview:1")
private let chats = (1...4).map { panel("chat:123e4567-e89b-12d3-a456-42661417400\($0)") }

private func room(
    _ w: Double, _ h: Double, tabs: Int = 1, beside: Int = 0, list: OverviewList = .tiles,
    tiles: TilesSize = TilesSize(), isStack: Bool = false
) -> OverviewRoom {
    let sessions = OverviewSessions(
        tabs: Array(chats.prefix(tabs)), front: nil,
        beside: Array(chats.dropFirst(tabs).prefix(beside)), tiles: tiles)
    return OverviewRoom(size(h: h, w: w), list: list, sessions: sessions, isStack: isStack)
}

// Every part is in the panel, and no two of them share a place.
private func expectNoOverlap(_ room: OverviewRoom, _ w: Double, _ h: Double) {
    let parts = [room.list] + room.panes.map(\.rect)
    for (index, part) in parts.enumerated() {
        #expect(part.x >= 1 && part.y >= 1 && part.x + part.w <= w - 1 && part.y + part.h <= h - 1)
        #expect(part.w > 0 && part.h > 0)
        for other in parts[(index + 1)...] {
            let isApart =
                part.x + part.w <= other.x || other.x + other.w <= part.x
                || part.y + part.h <= other.y || other.y + other.h <= part.y
            #expect(isApart, "\(part) and \(other) in \(w) by \(h)")
        }
    }
}

@Suite("the room in an Overview")
struct OverviewRoomTests {
    @Test func withNoSessionTheTilesHaveAllOfIt() {
        let room = room(900, 700, tabs: 0)
        expectEqual(room.list, rect(h: 698, w: 898, x: 1, y: 1))
        expectEqual(room.panes, [])
        expectEqual(room.line, nil)
    }

    @Test func theTilesAreAtTheRightOrAbove() {
        let wide = room(1300, 700)
        expectEqual(wide.list, rect(h: 698, w: 640, x: 659, y: 1))
        #expect(!wide.tilesAreAbove)
        let narrow = room(600, 900)
        #expect(narrow.tilesAreAbove)
        expectEqual(narrow.list, rect(h: 431, w: 598, x: 1, y: 1))
        expectEqual(narrow.panes.map(\.rect), [rect(h: 467, w: 598, x: 1, y: 432)])
    }

    @Test func theLineStopsWhereTheSessionsStillHaveRoom() {
        expectEqual(room(1300, 700, tiles: TilesSize(width: 5000)).list.w, 998)
        expectEqual(room(1300, 700, tiles: TilesSize(width: 10)).list.w, 360)
        expectEqual(room(600, 900, tiles: TilesSize(height: 5000)).list.h, 698)
        expectEqual(room(600, 900, tiles: TilesSize(height: 10)).list.h, 220)
    }

    @Test func sessionsAreBesideEachOtherOrBelow() {
        let wide = room(1800, 700, beside: 2)
        #expect(!wide.isStacked)
        expectEqual(Set(wide.panes.map(\.rect.y)), [1])
        let high = room(1100, 900, beside: 2)
        #expect(high.isStacked)
        expectEqual(Set(high.panes.map(\.rect.x)), [1])
    }

    @Test func nothingOverlaps() {
        for (w, h) in [(1290.0, 740.0), (700, 740), (600, 900), (420, 500), (2400, 1300)] {
            for list in [OverviewList.tiles, .top(33), .side(210), .side(38)] {
                for beside in 0...2 {
                    for isStack in [false, true] {
                        expectNoOverlap(
                            room(w, h, beside: beside, list: list, isStack: isStack), w, h)
                    }
                }
            }
        }
    }

    @Test func folderTabsNeedNoTitle() {
        let top = room(1200, 700, list: .top(33))
        #expect(!top.hasTitleBar)
        expectEqual(top.titleBar, top.list)
        expectEqual(top.listBody, rect(h: 33, w: 1198, x: 1, y: 1))
        let stack = room(1200, 700, list: .side(210), isStack: true)
        #expect(stack.hasTitleBar)
        expectEqual(stack.titleBar, rect(h: 28, w: 1198, x: 1, y: 1))
        expectEqual(stack.list, rect(h: 670, w: 210, x: 989, y: 29))
    }
}

@Suite("dropping a session")
struct SessionDropTests {
    // An Overview of 1200 by 700 at 100, 50 on a canvas with room around it: the sessions are at
    // the left, 558 wide, and the tiles at the right.
    private func layout(_ actions: [WindowAction] = []) -> WindowLayout {
        var layout = WindowLayout(bounds: size(h: 1000, w: 1800))
        layout.apply(.open(overview))
        layout.apply(.setRect(frameID(1), rect(h: 700, w: 1200, x: 100, y: 50)))
        for action in actions { layout.apply(action) }
        return layout
    }

    @Test func ontoTheTabsItsATab() throws {
        let start = layout([.open(chats[0])])
        let drop = try #require(start.drop(of: chats[1], at: point(x: 200, y: 60)))
        expectEqual(drop.place, .tab)
        expectEqual(drop.rect, rect(h: 28, w: 558, x: 101, y: 51))
        var after = start
        after.apply(drop.action)
        expectEqual(after.inside[overview]?.tabs, [chats[0], chats[1]])
        // It's a tab already.
        expectEqual(start.drop(of: chats[0], at: point(x: 200, y: 60)), nil)
    }

    @Test func ontoASessionItsBeside() throws {
        let start = layout([.open(chats[0])])
        let drop = try #require(start.drop(of: chats[1], at: point(x: 200, y: 400)))
        expectEqual(drop.place, .beside)
        var after = start
        after.apply(drop.action)
        expectEqual(after.inside[overview]?.beside, [chats[1]])
        // The only session has nothing to be beside of.
        expectEqual(start.drop(of: chats[0], at: point(x: 200, y: 400)), nil)
    }

    @Test func withNoSessionItsATabAnywhereInTheOverview() {
        expectEqual(layout().drop(of: chats[0], at: point(x: 900, y: 600))?.place, .tab)
    }

    @Test func ontoTheTilesItDoesNothing() {
        let start = layout([.open(chats[0])])
        expectEqual(start.drop(of: chats[1], at: point(x: 1200, y: 400)), nil)
        expectEqual(start.drop(of: chats[1], at: point(x: -5, y: 400)), nil)
    }

    @Test func outsideItHasAPanelWhereItsDropped() throws {
        let start = layout([.open(chats[0]), .open(chats[1])])
        let drop = try #require(start.drop(of: chats[1], at: point(x: 1500, y: 800)))
        expectEqual(drop.place, .ownPanel)
        var after = start
        after.apply(drop.action)
        expectEqual(after.frame(of: chats[1])?.rect, drop.rect)
        #expect(Geometry.contains(drop.rect, point(x: 1500, y: 800)))
        expectEqual(after.inside[overview]?.tabs, [chats[0]])
    }

    // The title of a panel, dragged into the Overview.
    @Test func aPanelOfItsOwnGoesBackIn() throws {
        var start = layout([.open(chats[0]), .ownPanel(chats[1])])
        let own = try #require(start.frame(of: chats[1]))
        start.apply(.setRect(own.id, rect(h: 300, w: 400, x: 1350, y: 600)))
        var drag = try #require(
            FrameDrag(
                layout: start, frame: own.id, mode: .move, at: point(x: 1400, y: 610), snap: 8))
        let view = drag.move(to: point(x: 200, y: 60), layout: &start)
        expectEqual(view.drop?.place, .tab)
        let end = drag.end(at: point(x: 200, y: 60), layout: start)
        expectEqual(end, .drop(try #require(view.drop)))
    }
}
