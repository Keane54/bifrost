import AppKit
import BifrostChatTestSupport
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// The sessions inside an Overview, in the canvas (docs/behaviour/windows.md, "Sessions in the
// Overview"): the bodies in their places, the tabs, the drag and the line. OverviewSessionsTests
// has the rules of where a session goes.
@MainActor
@Suite("the sessions in an Overview on the canvas", .serialized, .testTimeLimit, .tags(.window))
struct SessionPanesTests {
    private static let overview = "overview:1"
    private static let ids = (1...4).map { "chat:123e4567-e89b-12d3-a456-42661417400\($0)" }
    private let one = panel(ids[0])
    private let two = panel(ids[1])
    private let three = panel(ids[2])

    // An Overview of 1100 by 600 at 50, 100. Inside its border the sessions are at the left, 458
    // wide, and the tiles have the 640 at the right.
    private func fixture(_ actions: [WindowAction]) -> CanvasFixture {
        let f = CanvasFixture()
        for (index, id) in Self.ids.enumerated() {
            f.bodies.titles[panel(id)] = "Session \(index + 1)"
        }
        f.open(Self.overview, at: rect(50, 100, 1100, 600))
        for action in actions { f.model.apply(action) }
        f.canvas.layoutSubtreeIfNeeded()
        return f
    }

    private func panes(_ f: CanvasFixture) -> SessionPanes { f.view(FrameID(number: 1)).panes }

    // Where a body is on the canvas, or nil while it's nowhere.
    private func place(_ panel: PanelID, _ f: CanvasFixture) -> CGRect? {
        f.bodies.views[panel].flatMap { body in
            body.window == nil ? nil : f.canvas.convert(body.bounds, from: body)
        }
    }

    private func inside(_ f: CanvasFixture) -> OverviewSessions {
        f.model.layout.inside[panel(Self.overview)] ?? OverviewSessions()
    }

    // The middle of the sign of a tab.
    private func tab(_ index: Int, _ f: CanvasFixture) -> CGPoint {
        let shown = panes(f).panes[0].header.shown
        let left = shown.widths.prefix(index).reduce(0, +)
        return CGPoint(x: 51 + left + 17, y: 101 + 14)
    }

    private func click(_ point: CGPoint, _ f: CanvasFixture) {
        f.mouse.down(at: point, in: f.canvas)
        f.mouse.up(at: point, in: f.canvas)
    }

    @Test func eachSessionHasItsPlaceBesideTheTiles() {
        let f = fixture([.open(one), .open(two), .beside(three)])
        defer { f.close() }
        // The two that show are below each other, each under a header of 28.
        expectEqual(place(two, f), CGRect(x: 51, y: 129, width: 458, height: 271))
        expectEqual(place(three, f), CGRect(x: 51, y: 429, width: 458, height: 270))
        expectEqual(place(one, f), nil)
        expectEqual(place(panel(Self.overview), f), CGRect(x: 509, y: 129, width: 640, height: 570))
        expectEqual(panes(f).panes[0].header.shown.heads.map(\.name), ["Session 1", "Session 2"])
        #expect(panes(f).panes[1].hasFocus)
    }

    @Test func aBodyNeverLeavesTheWindowOnItsWay() throws {
        let f = fixture([.open(one)])
        defer { f.close() }
        let body = try #require(f.bodies.views[one])
        #expect(f.window.makeFirstResponder(body))
        for action: WindowAction in [
            .open(two), .beside(one), .ownPanel(one), .tab(one), .beside(three), .open(one),
        ] {
            f.model.apply(action)
            // Behind another tab it's in no window, as a tab of a stack.
            if inside(f).tabs.contains(one), inside(f).front != one { continue }
            #expect(body.window === f.window, "\(action)")
        }
        // Only the first step put it behind another tab.
        expectEqual(body.leftWindow, 1)
        expectEqual(f.bodies.released, [])
    }

    @Test func aTabComesToTheFrontAndCloses() {
        let f = fixture([.open(one), .open(two)])
        defer { f.close() }
        click(tab(0, f), f)
        expectEqual(inside(f).front, one)
        expectEqual(f.model.layout.focusedPanel, one)
        let widths = panes(f).panes[0].header.shown.widths
        click(CGPoint(x: 51 + widths[0] - 13, y: 115), f)
        expectEqual(inside(f).all, [two])
        expectEqual(f.bodies.released, [one])
    }

    @Test func aPressInASessionGivesItTheKeyboard() {
        let f = fixture([.open(one), .beside(two)])
        defer { f.close() }
        click(CGPoint(x: 200, y: 250), f)
        expectEqual(f.model.layout.focusedPanel, one)
        expectEqual(panes(f).panes.map(\.hasFocus), [true, false])
    }

    // MARK: - Dragging

    @Test func aTabDraggedOutGetsAPanelOfItsOwn() throws {
        let f = fixture([.open(one), .open(two)])
        defer { f.close() }
        f.mouse.down(at: tab(1, f), in: f.canvas)
        f.mouse.drag(to: CGPoint(x: tab(1, f).x + 3, y: 118), in: f.canvas)
        expectEqual(f.model.sessionDrag, nil)
        f.mouse.drag(to: CGPoint(x: 250, y: 40), in: f.canvas)
        expectEqual(f.model.sessionDrag?.drop?.place, .ownPanel)
        // Nothing has moved yet.
        expectEqual(inside(f).tabs, [one, two])
        f.mouse.up(at: CGPoint(x: 250, y: 40), in: f.canvas)
        expectEqual(f.model.sessionDrag, nil)
        expectEqual(inside(f).tabs, [one])
        let own = try #require(f.model.layout.frame(of: two))
        // Its folder puts it back.
        let button = f.view(own.id).titleBar.moveButton
        #expect(!button.isHidden)
        button.performClick(nil)
        expectEqual(inside(f).tabs, [one, two])
    }

    @Test func aTabDraggedOntoASessionGoesBesideIt() {
        let f = fixture([.open(one), .open(two)])
        defer { f.close() }
        f.mouse.down(at: tab(0, f), in: f.canvas)
        f.mouse.drag(to: CGPoint(x: 200, y: 400), in: f.canvas)
        expectEqual(f.model.sessionDrag?.drop?.place, .beside)
        f.mouse.up(at: CGPoint(x: 200, y: 400), in: f.canvas)
        expectEqual(inside(f).beside, [one])
        expectEqual(inside(f).tabs, [two])
    }

    @Test func aDropOnTheTilesChangesNothing() {
        let f = fixture([.open(one), .open(two)])
        defer { f.close() }
        let before = f.model.layout
        f.mouse.down(at: tab(0, f), in: f.canvas)
        f.mouse.drag(to: CGPoint(x: 800, y: 400), in: f.canvas)
        expectEqual(f.model.sessionDrag?.drop, nil)
        f.mouse.up(at: CGPoint(x: 800, y: 400), in: f.canvas)
        expectEqual(f.model.layout.inside, before.inside)
        expectEqual(f.model.layout.frames, before.frames)
    }

    // MARK: - The line

    @Test func theLineMakesTheTilesSmaller() {
        let f = fixture([.open(one)])
        defer { f.close() }
        f.mouse.down(at: CGPoint(x: 509, y: 300), in: f.canvas)
        f.mouse.drag(to: CGPoint(x: 649, y: 300), in: f.canvas)
        f.mouse.up(at: CGPoint(x: 649, y: 300), in: f.canvas)
        expectEqual(inside(f).tiles.width, 501)
        expectEqual(place(one, f)?.width, 597)
        // The frame is as it was.
        expectEqual(f.frame(FrameID(number: 1))?.rect, rect(50, 100, 1100, 600))
    }
}

@Suite("the widths of session tabs")
struct SessionTabsTests {
    @Test func theyAreAsWideAsTheyWantWhileThereIsRoom() {
        expectEqual(SessionTabs.widths([100, 300], in: 500), [100, 230])
    }

    @Test func thenEachGivesUpTheSameShare() {
        expectEqual(SessionTabs.widths([100, 200], in: 150), [50, 100])
        // A short one stops at the least, and the others give up the rest.
        expectEqual(SessionTabs.widths([60, 200, 200], in: 244), [44, 100, 100])
    }

    @Test func allOfThemStayInView() {
        let widths = SessionTabs.widths(Array(repeating: 200, count: 20), in: 400)
        expectEqual(widths, Array(repeating: 20, count: 20))
    }
}
