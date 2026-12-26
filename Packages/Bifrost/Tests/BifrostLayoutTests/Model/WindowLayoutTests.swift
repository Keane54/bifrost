import BifrostLayout
import BifrostTestSupport
import Testing

// The layout of the window: the frames, the panels and the actions (docs/behaviour/windows.md).
// An action that changes nothing makes apply give false, and the layout stays the same. A panel
// ID or a frame ID that is not good cannot reach apply: the types refuse it.

private let bounds = size(h: 800, w: 1200)
private let chat = "chat:123e4567-e89b-12d3-a456-426614174000"

private func run(
    _ actions: [WindowAction], from start: WindowLayout = WindowLayout(bounds: bounds)
) -> WindowLayout {
    var layout = start
    for action in actions { layout.apply(action) }
    return layout
}

private func open(_ raw: String) -> WindowAction { .open(panel(raw)) }

// True when the action changes nothing: apply gives false and the layout stays the same.
private func unchanged(_ layout: WindowLayout, _ action: WindowAction) -> Bool {
    var copy = layout
    return !copy.apply(action) && copy == layout
}

// A layout with this memory and no frames.
private func withMemory(_ memory: [PanelID: LayoutRect], bounds area: LayoutSize = bounds)
    -> WindowLayout
{
    run([.load(LayoutSnapshot(frames: [], memory: memory))], from: WindowLayout(bounds: area))
}

private func kind(_ raw: String) -> PanelKind? { PanelID(raw)?.kind }

// The active panel and the tabs of a frame, to compare both in one check.
private struct Tabs: Equatable {
    var active: PanelID
    var panels: [PanelID]
}

private func tabs(_ frame: LayoutFrame?) -> Tabs? {
    frame.map { Tabs(active: $0.active, panels: $0.panels) }
}

private func tabs(_ active: String, _ panels: [String]) -> Tabs {
    Tabs(active: panel(active), panels: panels.map(panel))
}

private func defaultSize(_ kind: PanelKind) -> LayoutSize { kind.defaultSize }

private func openedSize(_ raw: String) -> LayoutSize? {
    run([open(raw)]).frames.first.map { size(h: $0.rect.h, w: $0.rect.w) }
}

@Suite("the layout actions")
struct WindowLayoutTests {
    @Test
    func selectedItemSize() {
        expectEqual(defaultSize(.selectedItem), size(h: 300, w: 360))
        expectEqual(openedSize("selected-item"), size(h: 300, w: 360))
    }

    @Test("the event log is a panel kind")
    func eventLog() {
        expectEqual(kind("event-log"), .eventLog)
        expectEqual(defaultSize(.eventLog), size(h: 360, w: 640))
        expectEqual(openedSize("event-log"), size(h: 360, w: 640))
    }

    @Test("the service status is a panel kind")
    func serviceStatus() {
        expectEqual(kind("service-status"), .serviceStatus)
        expectEqual(defaultSize(.serviceStatus), size(h: 240, w: 420))
        expectEqual(openedSize("service-status"), size(h: 240, w: 420))
    }

    @Test("trust is a panel kind")
    func trust() {
        expectEqual(kind("trust"), .trust)
        expectEqual(defaultSize(.trust), size(h: 380, w: 640))
        expectEqual(openedSize("trust"), size(h: 380, w: 640))
    }

    @Test("reviews is a panel kind")
    func reviews() {
        expectEqual(kind("reviews"), .reviews)
        expectEqual(defaultSize(.reviews), size(h: 420, w: 480))
        expectEqual(openedSize("reviews"), size(h: 420, w: 480))
    }

    @Test("performance is a panel kind")
    func performance() {
        expectEqual(kind("performance"), .performance)
        expectEqual(defaultSize(.performance), size(h: 460, w: 520))
        expectEqual(openedSize("performance"), size(h: 460, w: 520))
    }

    @Test("the daily update is a panel kind")
    func dailyUpdate() {
        expectEqual(kind("daily-update"), .dailyUpdate)
        expectEqual(defaultSize(.dailyUpdate), size(h: 520, w: 560))
        expectEqual(openedSize("daily-update"), size(h: 520, w: 560))
    }

    @Test("the usage HUD is a panel kind")
    func usageHUD() {
        expectEqual(kind("usage-hud"), .usageHud)
        expectEqual(defaultSize(.usageHud), size(h: 286, w: 360))
        expectEqual(openedSize("usage-hud"), size(h: 286, w: 360))
    }

    // It opens whole in the middle of a small laptop's window, and of about what the smallest
    // window has at the largest interface scale. A size that was saved, such as the 200 it opened
    // at before, stays.
    @Test
    func theUsageHUDFitsASmallScreenAndKeepsASavedSize() {
        let hud = panel("usage-hud")
        for (area, place) in [
            (size(h: 740, w: 1230), rect(h: 286, w: 360, x: 435, y: 227)),
            (size(h: 290, w: 480), rect(h: 286, w: 360, x: 60, y: 2)),
        ] {
            let layout = run([.open(hud)], from: WindowLayout(bounds: area))
            expectEqual(layout.frames.first?.rect, place)
        }
        let saved = rect(h: 200, w: 360, x: 40, y: 50)
        var layout = withMemory([hud: saved])
        layout.apply(.open(hud))
        expectEqual(layout.frames.first?.rect, saved)
        expectEqual(Geometry.minSize, size(h: 120, w: 200))
    }

    @Test
    func fixedIDs() {
        expectEqual(kind("overview:1"), .overview)
        expectEqual(kind("overview:99"), .overview)
        expectEqual(kind("overview-settings:1"), .overviewSettings)
        expectEqual(kind("overview-settings:99"), .overviewSettings)
        expectEqual(kind("selected-item"), .selectedItem)
        expectEqual(kind("watchlist"), .watchlist)
        expectEqual(defaultSize(.watchlist), size(h: 280, w: 320))
        expectEqual(kind("settings"), .settings)
        expectEqual(kind(chat), .chat)
        let upper = chat.uppercased().replacing("CHAT", with: "chat", maxReplacements: 1)
        expectEqual(kind(upper), .chat)
        let bad = [
            "overview:0", "overview:100", "overview:x", "chat:abc", "foo", "overview:01",
            "overview-settings:0", "overview-settings:100", "overview-settings",
        ]
        #expect(bad.allSatisfy { PanelID($0) == nil })
    }

    @Test("show info takes a session ID and refuses a bad one")
    func showInfo() {
        let id = "0f8fad5b-d9cb-469f-a165-70867728950e"
        expectEqual(kind("show-info:\(id)"), .showInfo)
        expectEqual(kind("show-info:\(id.uppercased())"), .showInfo)
        let bad = ["show-info:x", "show-info:", "show-info", "show-info:\(id)0", "info:\(id)"]
        #expect(bad.allSatisfy { PanelID($0) == nil })
        expectEqual(defaultSize(.showInfo), size(h: 560, w: 460))
    }

    @Test("the overview settings panel has its own ID and the size 360 by 420")
    func overviewSettings() {
        expectEqual(panel("overview-settings:12"), .overviewSettings(12))
        expectEqual(defaultSize(.overviewSettings), size(h: 420, w: 360))
        let s = run([open("overview-settings:2")])
        expectEqual(s.frames.first?.rect, Geometry.centreRect(size(h: 420, w: 360), bounds: bounds))
    }

    @Test
    func openAddsACentredFrame() {
        let s = run([open("settings")])
        expectEqual(s.frames.count, 1)
        // A frame has no opacity field.
        expectEqual(
            s.frames.first,
            LayoutFrame(
                id: frameID(1), panels: [panel("settings")], active: panel("settings"),
                rect: Geometry.centreRect(defaultSize(.settings), bounds: bounds),
                minimised: false, locked: false))
        expectEqual(s.nextFrame, 2)
    }

    // No integration panel exists. The Settings panel has the Live details section.
    @Test("integration is not a panel kind")
    func refusesIntegration() {
        #expect(PanelID("integration") == nil)
        #expect(PanelKind(rawValue: "integration") == nil)
        // open ignores a panel ID that is not valid: the type refuses it, so no open can run and
        // no frame opens.
        #expect(run(PanelID("integration").map { [.open($0)] } ?? []).frames.isEmpty)
    }

    @Test("settings is a panel kind")
    func acceptsSettings() {
        expectEqual(kind("settings"), .settings)
        #expect(PanelID("settings:2") == nil)
    }

    @Test("opening settings uses the default size 720 x 540")
    func settingsSize() {
        expectEqual(defaultSize(.settings), size(h: 540, w: 720))
        let s = run([open("settings")])
        expectEqual(s.frames.first?.rect, Geometry.centreRect(size(h: 540, w: 720), bounds: bounds))
    }

    @Test
    func openUsesTheMemory() {
        let base = withMemory([panel("overview:1"): rect(h: 360, w: 760, x: 1000, y: 10)])
        let s = run([open("overview:1")], from: base)
        expectEqual(s.frames.first?.rect, rect(h: 360, w: 760, x: 440, y: 10))
    }

    @Test
    func openFocusesAnOpenPanel() {
        var s = run([open("overview:1"), open("overview:2")])
        s = run([.stack(frameID(1), onto: frameID(2))], from: s)
        s = run([.minimise(frameID(2)), open("overview:1")], from: s)
        let f = s.frame(of: panel("overview:1"))
        expectEqual(f?.active, panel("overview:1"))
        expectEqual(f?.minimised, false)
        expectEqual(s.frames.count, 1)

        var t = run([open("overview:1"), open("overview:2"), .minimise(frameID(1))])
        t = run([open("overview:1")], from: t)
        expectEqual(t.frames.map(\.id), [frameID(2), frameID(1)])
        expectEqual(t.frames.last?.minimised, false)
    }

    @Test("a new panel without memory opens 24 pixels from a frame with the same rect")
    func openSteps24() {
        let centre = Geometry.centreRect(defaultSize(.overview), bounds: bounds)
        let s = run([open("overview:1"), open("overview:2"), open("overview:3")])
        expectEqual(
            s.frames.map(\.rect),
            [
                centre,
                LayoutRect(x: centre.x + 24, y: centre.y + 24, w: centre.w, h: centre.h),
                LayoutRect(x: centre.x + 48, y: centre.y + 48, w: centre.w, h: centre.h),
            ])
        // A minimised frame is not on the screen, so it does not count.
        let min = run([open("overview:1"), .minimise(frameID(1)), open("overview:2")])
        expectEqual(min.frames.last?.rect, centre)
        // A saved position from memory does not move.
        let saved = withMemory([panel("overview:2"): centre])
        let reopened = run([open("overview:1"), open("overview:2")], from: saved)
        expectEqual(reopened.frames.last?.rect, centre)
    }

    @Test
    func openStopsAtTheEdge() {
        let area = size(h: 380, w: 780)
        let s = run(
            [open("overview:1"), open("overview:2"), open("overview:3")],
            from: WindowLayout(bounds: area))
        expectEqual(
            s.frames.map(\.rect),
            [
                rect(h: 360, w: 760, x: 10, y: 10),
                rect(h: 360, w: 760, x: 20, y: 20),
                rect(h: 360, w: 760, x: 20, y: 20),
            ])
    }

    @Test
    func openIgnoresABadID() {
        // The type refuses the ID, so no open can run.
        #expect(PanelID("nope") == nil)
    }

    @Test
    func closeKeepsTheMemory() {
        let s = run([open("settings")])
        let r = s.frames.first?.rect
        let c = run([.close(panel("settings"))], from: s)
        #expect(c.frames.isEmpty)
        expectEqual(c.memory[panel("settings")], r)
        expectEqual(run([open("settings")], from: c).frame(of: panel("settings"))?.rect, r)
    }

    @Test
    func closeOfOneTab() {
        var s = run([open("overview:1"), open("overview:2"), open("overview:3")])
        s = run(
            [.stack(frameID(2), onto: frameID(1)), .stack(frameID(3), onto: frameID(1))], from: s)
        expectEqual(s.frames.first?.panels, ["overview:1", "overview:2", "overview:3"].map(panel))
        s = run([.close(panel("overview:3"))], from: s)
        expectEqual(tabs(s.frames.first), tabs("overview:2", ["overview:1", "overview:2"]))
        s = run([.activate(panel("overview:1")), .close(panel("overview:1"))], from: s)
        expectEqual(tabs(s.frames.first), tabs("overview:2", ["overview:2"]))
    }

    @Test("close active closes the active panel of the top frame")
    func closeActive() {
        let s = run([open("overview:1"), open("settings"), .minimise(frameID(2))])
        let c = run([.closeActive], from: s)
        expectEqual(c.frames.map(\.id), [frameID(2)])
        expectEqual(s.topFrame?.id, frameID(1))
    }

    @Test("focusing a frame moves it to the top")
    func focus() {
        let s = run([open("overview:1"), open("overview:2"), .focus(frameID(1))])
        expectEqual(s.frames.map(\.id), [frameID(2), frameID(1)])
    }

    // A panel that comes by itself leaves the focus with the frame somebody types in: a chat opens
    // below it, and any other panel on top, until a click or an open moves the focus.
    @Test func aPanelThatComesByItselfLeavesTheFocus() {
        let typed = run([open("overview:1"), open("event-log")])
        let below = run([.show(panel(chat))], from: typed)
        expectEqual(below.frames.map(\.id), [frameID(1), frameID(3), frameID(2)])
        expectEqual(below.focusedFrame?.id, frameID(2))
        #expect(unchanged(below, .show(panel(chat))))

        let above = run([.show(panel("trust"))], from: typed)
        expectEqual(above.frames.map(\.id), [frameID(1), frameID(2), frameID(3)])
        expectEqual(above.focusedFrame?.id, frameID(2))
        expectEqual(above.topFrame?.id, frameID(2))
        expectEqual(run([.focus(frameID(3))], from: above).focusedFrame?.id, frameID(3))
        expectEqual(run([open("trust")], from: above).focusedFrame?.id, frameID(3))
        expectEqual(run([.closeActive], from: above).frames.map(\.id), [frameID(1), frameID(3)])

        // A tab behind the one with the focus stays there, and a minimised panel comes back.
        let stacked = run([.stack(frameID(1), onto: frameID(2))], from: typed)
        #expect(unchanged(stacked, .show(panel("event-log"))))
        let back = run([.minimise(frameID(1)), .show(panel("overview:1"))], from: typed)
        expectEqual(back.frame(of: panel("overview:1"))?.minimised, false)
        expectEqual(back.focusedFrame?.id, frameID(2))

        // With the focus in no frame, the new one doesn't get it either.
        #expect(run([.show(panel(chat))]).focusedFrame == nil)
        #expect(run([.dropFocus, .show(panel(chat))], from: typed).focusedFrame == nil)
    }

    // A click on the background takes the focus from the frames. The frames keep their z-order.
    // A second drop changes nothing. A close, a minimise, a tab change, a load and a focus of a
    // minimised frame keep the frames without the focus. A focus, an open and a restore give the
    // focus back, also for the frame that is on top already.
    @Test func aDroppedFocusStaysUntilAFrameComesToTheFront() {
        // Frame 2 is on top, with the tabs overview:2 and settings (active).
        let s = run([
            open("overview:1"), open("overview:2"), open("settings"),
            .stack(frameID(3), onto: frameID(2)),
        ])
        #expect(s.hasFocus)
        expectEqual(s.focusedFrame?.id, frameID(2))
        let dropped = run([.dropFocus], from: s)
        #expect(!dropped.hasFocus)
        #expect(dropped.focusedFrame == nil)
        expectEqual(dropped.topFrame?.id, frameID(2))
        expectEqual(dropped.frames, s.frames)
        #expect(unchanged(dropped, .dropFocus))
        let kept: [WindowAction] = [
            .close(panel("settings")), .closeActive, .minimise(frameID(2)),
            .activate(panel("overview:2")), .load(s.snapshot),
        ]
        for action in kept {
            var next = dropped
            let changed = next.apply(action)
            #expect(changed)
            #expect(!next.hasFocus)
        }
        var hidden = run([.minimise(frameID(1))], from: dropped)
        hidden.apply(.focus(frameID(1)))
        #expect(!hidden.hasFocus)
        let back: [WindowAction] = [
            .focus(frameID(2)), .focus(frameID(1)), open("settings"), open("event-log"),
            .restore(frameID(2)),
        ]
        for action in back {
            var next = dropped
            let changed = next.apply(action)
            #expect(changed)
            #expect(next.focusedFrame != nil)
            expectEqual(next.focusedFrame, next.topFrame)
        }
        #expect(unchanged(dropped, .focus(frameID(99))))
    }

    @Test("setting a rect clamps it and ignores a locked or minimised frame")
    func setRect() {
        var s = run([open("overview:1")])
        s = run([.setRect(frameID(1), rect(h: 300, w: 400, x: 5000, y: -20))], from: s)
        expectEqual(s.frames.first?.rect, rect(h: 300, w: 400, x: 800, y: 0))
        let locked = run([.lock(frameID(1), true)], from: s)
        let move = WindowAction.setRect(frameID(1), rect(h: 300, w: 400, x: 1, y: 1))
        #expect(unchanged(locked, move))
        let min = run([.minimise(frameID(1))], from: s)
        #expect(unchanged(min, move))
    }

    // A small window shows a large panel smaller, and moving it there keeps the size it has.
    @Test func aMovedPanelGrowsBackWithTheWindow() {
        let small = size(h: 500, w: 600)
        var s = run([
            open("overview:1"), .setRect(frameID(1), rect(h: 700, w: 900, x: 100, y: 50)),
            .bounds(small),
        ])
        expectEqual(s.shownFrames.first?.rect, rect(h: 500, w: 600, x: 0, y: 0))
        s = run([.setRect(frameID(1), rect(h: 500, w: 600, x: 0, y: 0))], from: s)
        expectEqual(s.frames.first?.rect, rect(h: 700, w: 900, x: 0, y: 0))
        // Only the side that was resized gets a new size.
        s = run([.setRect(frameID(1), rect(h: 500, w: 400, x: 0, y: 0))], from: s)
        expectEqual(s.frames.first?.rect, rect(h: 700, w: 400, x: 0, y: 0))
    }

    // Every session adds a chat, so only the newest places stay, in the layout and from a file.
    @Test func theOldestPlacesOfSessionsGo() throws {
        let most = WindowLayout.maxSessionPlaces
        let chats = try (0...most).map {
            try #require(PanelID("chat:123e4567-e89b-12d3-a456-\(426_614_000_000 + $0)"))
        }
        var s = run([open("watchlist"), .close(panel("watchlist"))])
        for chat in chats { s = run([.open(chat), .close(chat)], from: s) }
        #expect(s.memory[chats[0]] == nil)
        #expect(s.memory[chats[1]] != nil && s.memory[chats[most]] != nil)
        #expect(s.memory[panel("watchlist")] != nil)

        let place = rect(h: 300, w: 400, x: 1, y: 1)
        var memory = Dictionary(uniqueKeysWithValues: chats.map { ($0, place) })
        memory[panel("watchlist")] = place
        let read = LayoutSnapshot(frames: [], memory: memory).memory
        expectEqual(read.count, most + 1)
        expectEqual(read[panel("watchlist")], place)
    }

    @Test("stacking moves the panels of the source into the target")
    func stack() {
        let s = run([open("overview:1"), open("overview:2"), open("overview:3")])
        let t = run([.stack(frameID(1), onto: frameID(2))], from: s)
        expectEqual(t.frames.map(\.id), [frameID(3), frameID(2)])
        expectEqual(tabs(t.frames.last), tabs("overview:1", ["overview:2", "overview:1"]))
    }

    @Test
    func stackKeepsTheMemory() {
        var s = run([open("overview:1"), open("settings")])
        let own = rect(h: 356, w: 420, x: 700, y: 40)
        s = run([.setRect(frameID(2), own)], from: s)
        s = run([.stack(frameID(2), onto: frameID(1))], from: s)
        expectEqual(s.memory[panel("settings")], own)
        #expect(s.memory[panel("overview:1")] == nil)
    }

    @Test("stacking refuses the same frame, a minimised frame or a locked source")
    func stackRefusals() {
        let s = run([open("overview:1"), open("overview:2")])
        #expect(unchanged(s, .stack(frameID(1), onto: frameID(1))))
        let min = run([.minimise(frameID(2))], from: s)
        #expect(unchanged(min, .stack(frameID(1), onto: frameID(2))))
        #expect(unchanged(min, .stack(frameID(2), onto: frameID(1))))
        let locked = run([.lock(frameID(1), true)], from: s)
        #expect(unchanged(locked, .stack(frameID(1), onto: frameID(2))))
    }

    @Test("unstacking makes a new frame on top")
    func unstack() {
        var s = run([open("overview:1"), open("overview:2"), .stack(frameID(2), onto: frameID(1))])
        let old = s.frames.first?.rect
        s = run([.unstack(panel("overview:2"), rect(h: 300, w: 400, x: 50, y: 60))], from: s)
        expectEqual(s.frames.map(\.id), [frameID(1), frameID(3)])
        expectEqual(tabs(s.frames.first), tabs("overview:1", ["overview:1"]))
        let created = s.frames.last
        #expect(
            created?.locked == false && created?.panels == [panel("overview:2")]
                && created?.rect == rect(h: 300, w: 400, x: 50, y: 60))
        expectEqual(s.memory[panel("overview:2")], old)
        expectEqual(s.nextFrame, 4)
    }

    @Test("unstacking refuses a frame with one panel or a locked frame")
    func unstackRefusals() {
        let r = rect(h: 300, w: 400, x: 50, y: 60)
        let one = run([open("overview:1")])
        #expect(unchanged(one, .unstack(panel("overview:1"), r)))
        let two = run([
            open("overview:1"), open("overview:2"), .stack(frameID(2), onto: frameID(1)),
        ])
        let locked = run([.lock(frameID(1), true)], from: two)
        #expect(unchanged(locked, .unstack(panel("overview:2"), r)))
    }

    @Test
    func boundsKeepsTheRects() {
        let before = run([open("overview:1"), open("settings")])
        let s = run([.bounds(size(h: 400, w: 600))], from: before)
        expectEqual(s.bounds, size(h: 400, w: 600))
        expectEqual(s.frames.map(\.rect), before.frames.map(\.rect))
        for f in s.frames {
            let shown = Geometry.shownRect(f.rect, bounds: s.bounds)
            #expect(shown.x >= 0)
            #expect(shown.y >= 0)
            #expect(shown.x + shown.w <= 600)
            #expect(shown.y + shown.h <= 400)
        }
    }

    @Test
    func layoutFromALargeArea() {
        let large = size(h: 900, w: 1440)
        let small = size(h: 500, w: 800)
        let saved = [
            rect(h: 360, w: 760, x: 16, y: 16),
            rect(h: 356, w: 420, x: 1004, y: 528),
            rect(h: 900, w: 1440, x: 0, y: 0),
        ]
        let frames = saved.enumerated().map { i, r in
            SavedFrame(
                panels: [panel("overview:\(i + 1)")], active: panel("overview:\(i + 1)"), rect: r,
                minimised: false, locked: false)
        }
        var s = run(
            [.load(LayoutSnapshot(frames: frames, memory: [:]))], from: WindowLayout(bounds: small))
        expectEqual(s.frames.map(\.rect), saved)
        for f in s.shownFrames {
            #expect(f.rect.x + f.rect.w <= small.w)
            #expect(f.rect.y + f.rect.h <= small.h)
        }
        #expect(s.shownFrames.map(\.rect) != saved)
        // The save keeps the saved rects, not the shown rects.
        expectEqual(s.snapshot.frames.map(\.rect), saved)
        s = run([.bounds(large)], from: s)
        expectEqual(s.shownFrames.map(\.rect), saved)
    }

    @Test
    func shownFramesKeepTheFrames() {
        var s = run([open("overview:1"), open("settings")])
        s = run([.setRect(frameID(2), rect(h: 300, w: 400, x: 700, y: 400))], from: s)
        let shown = run([.bounds(size(h: 600, w: 1000))], from: s).shownFrames
        // A frame is a value: the same frame is an equal frame.
        expectEqual(shown.first, s.frames.first)
        expectEqual(shown.last?.rect, rect(h: 300, w: 400, x: 600, y: 300))
    }

    @Test("loading replaces the frames, drops invalid and repeated panels and keeps the rects")
    func load() {
        let base = run([open("settings")])
        let r = rect(h: 300, w: 400, x: 5000, y: 5000)
        let mk = { (panels: [String], active: String) in
            SavedFrame(
                panels: panels.map(panel), active: panel(active), rect: r, minimised: false,
                locked: false)
        }
        let memory = [panel("overview:9"): rect(h: 200, w: 200, x: 1, y: 1)]
        // The saved frames are [overview:1, bad] (active bad), [bad], [overview:1] and
        // [overview:2, selected-item]. A SavedFrame cannot hold "bad", so the first frame has
        // only overview:1, and the frame [bad] is not there. The active panel of the first frame
        // is a panel that the frame does not hold (as "bad"), so the load makes the first panel
        // active.
        var s = base
        let changed = s.apply(
            .load(
                LayoutSnapshot(
                    frames: [
                        mk(["overview:1"], "settings"),
                        mk(["overview:1"], "overview:1"),
                        mk(["overview:2", "selected-item"], "selected-item"),
                    ], memory: memory)))
        #expect(changed)
        expectEqual(s.frames.map(\.id), [frameID(2), frameID(3)])
        expectEqual(tabs(s.frames.first), tabs("overview:1", ["overview:1"]))
        expectEqual(s.frames.first?.rect, r)
        expectEqual(s.shownFrames.first?.rect, rect(h: 300, w: 400, x: 800, y: 500))
        expectEqual(s.frames.last?.panels, [panel("overview:2"), panel("selected-item")])
        expectEqual(s.memory, memory)
        expectEqual(s.nextFrame, 4)
    }

    // Closing the trust panel says no to its question, so a layout without it leaves it open.
    @Test func aLoadKeepsAnOpenTrustPanel() {
        func saved(_ raw: String) -> SavedFrame {
            SavedFrame(
                panels: [panel(raw)], active: panel(raw), rect: rect(h: 300, w: 400, x: 20, y: 20),
                minimised: false, locked: false)
        }
        let place = rect(h: 300, w: 500, x: 40, y: 60)
        let asks = run([open("overview:1"), open("trust"), .setRect(frameID(2), place)])
        let s = run([.load(LayoutSnapshot(frames: [saved("watchlist")], memory: [:]))], from: asks)
        expectEqual(s.frames.map(\.panels), [[panel("watchlist")], [panel("trust")]])
        expectEqual(s.topFrame?.rect, place)
        // A layout with the panel puts it where it was saved.
        let own = run([.load(LayoutSnapshot(frames: [saved("trust")], memory: [:]))], from: asks)
        expectEqual(own.frames.map(\.rect), [rect(h: 300, w: 400, x: 20, y: 20)])
    }

    // Settings was a panel, and a saved layout can still have it. It goes at the load, with its
    // frame when nothing else is in it, and the saved layout itself stays as it was.
    @Test("a saved layout with the Settings panel opens without it")
    func loadWithSettings() {
        func saved(_ panels: [String], active: String) -> SavedFrame {
            SavedFrame(
                panels: panels.map(panel), active: panel(active),
                rect: rect(h: 300, w: 400, x: 20, y: 20), minimised: false, locked: false)
        }
        let snapshot = LayoutSnapshot(
            frames: [
                saved(["overview:1"], active: "overview:1"),
                saved(["settings"], active: "settings"),
                saved(["event-log", "settings", "watchlist"], active: "settings"),
                saved(["settings", "usage-hud"], active: "usage-hud"),
            ], memory: [:])
        let s = run([.load(snapshot)])
        expectEqual(
            s.frames.map(\.panels),
            [
                [panel("overview:1")], [panel("event-log"), panel("watchlist")],
                [panel("usage-hud")],
            ])
        expectEqual(
            s.frames.map(\.active),
            [panel("overview:1"), panel("event-log"), panel("usage-hud")])
        expectEqual(s.shownFrames.count, 3)
    }

    // Closing Heimdall's panel answers No to what it asks, so a load leaves it open in a frame of
    // its own, on top. A saved layout that has the panel puts it where it was saved.
    @Test("a load keeps Heimdall's panel")
    func loadKeepsHeimdall() throws {
        let r = rect(h: 300, w: 400, x: 20, y: 20)
        func saved(_ name: String) -> SavedFrame {
            SavedFrame(
                panels: [panel(name)], active: panel(name), rect: r, minimised: false,
                locked: false)
        }
        let asking = run([open("event-log"), open("heimdall")])
        let frame = try #require(asking.frame(of: panel("heimdall")))
        let loaded = run(
            [.load(LayoutSnapshot(frames: [saved("overview:1")], memory: [:]))], from: asking)
        expectEqual(loaded.frames.map(\.panels), [[panel("overview:1")], [panel("heimdall")]])
        expectEqual(loaded.frames.last?.rect, frame.rect)
        #expect(loaded.frame(of: panel("event-log")) == nil)

        let placed = run(
            [.load(LayoutSnapshot(frames: [saved("heimdall")], memory: [:]))], from: asking)
        expectEqual(placed.frames.map(\.panels), [[panel("heimdall")]])
        expectEqual(placed.frames.last?.rect, r)
    }

    @Test("an action that changes nothing returns the same state")
    func noChange() throws {
        let s = run([open("overview:1"), open("overview:2")])
        let f2 = try #require(s.frames.last)
        // An ID that is not good cannot reach apply. An unknown frame is f99,
        // and an unknown panel is a panel with no frame.
        let actions: [WindowAction] = [
            open("overview:2"),
            .close(panel("settings")),
            .focus(frameID(99)),
            .focus(frameID(2)),
            .setRect(frameID(2), f2.rect),
            .stack(frameID(2), onto: frameID(99)),
            .unstack(panel("settings"), f2.rect),
            .activate(panel("overview:2")),
            .restore(frameID(2)),
            .lock(frameID(2), false),
            .bounds(bounds),
        ]
        #expect(actions.allSatisfy { unchanged(s, $0) })
        #expect(unchanged(WindowLayout(bounds: bounds), .closeActive))
        let min = run([.minimise(frameID(1))], from: s)
        #expect(unchanged(min, .minimise(frameID(1))))
    }

    @Test
    func closeOfAStackTab() {
        var s = run([open("overview:1"), open("settings")])
        s = run([.stack(frameID(2), onto: frameID(1))], from: s)
        let moved = rect(h: 300, w: 400, x: 120, y: 90)
        s = run([.setRect(frameID(1), moved)], from: s)
        let rectAtClose = s.frames.first?.rect
        s = run([.close(panel("settings"))], from: s)
        expectEqual(s.frames.count, 1)
        s = run([open("settings")], from: s)
        expectEqual(s.frame(of: panel("settings"))?.rect, rectAtClose)
        expectEqual(s.frame(of: panel("settings"))?.rect, moved)
    }

    @Test("apply does not change its input")
    func noMutation() {
        // A layout is a value. Each action changes only its own copy.
        let base = run([open("overview:1"), open("settings"), open("selected-item")])
        let stacked = run([.stack(frameID(2), onto: frameID(1))], from: base)
        let s = run([.close(panel("selected-item"))], from: stacked)
        expectEqual(s.frames.count, 1)
        #expect(!s.memory.isEmpty)
        let second = run([open("overview:2")], from: s)
        let first = second.frames[0].id
        let other = second.frames[1].id
        let r = rect(h: 250, w: 350, x: 40, y: 50)
        let actions: [WindowAction] = [
            open(chat),
            open("selected-item"),
            .close(panel("settings")),
            .closeActive,
            .focus(first),
            .setRect(first, r),
            .stack(other, onto: first),
            .unstack(panel("settings"), r),
            .activate(panel("settings")),
            .minimise(first),
            .restore(first),
            .lock(first, true),
            .bounds(size(h: 400, w: 500)),
            .load(LayoutSnapshot(frames: [], memory: [:])),
        ]
        let copy = second
        var results: [WindowLayout] = []
        for action in actions {
            var changed = second
            changed.apply(action)
            results.append(changed)
        }
        expectEqual(second, copy)
        expectEqual(results.count, actions.count)
    }

    @Test("bounds under 1 in width or height change nothing")
    func boundsUnder1() {
        let s = run([open("settings")])
        let sizes = [
            size(h: 800, w: 0), size(h: 0, w: 1200), size(h: -5, w: -5), size(h: 0.5, w: 900),
        ]
        #expect(sizes.allSatisfy { unchanged(s, .bounds($0)) })
    }
}

private let oldChat = "chat:11111111-1111-4111-8111-111111111111"
private let newChat = "chat:22222222-2222-4222-8222-222222222222"

private func replace(_ old: String, _ new: String) -> WindowAction {
    .replace(panel(old), with: panel(new))
}

@Suite("replacing a panel")
struct ReplaceTests {
    @Test
    func putsTheNewPanel() throws {
        let before = run([open(oldChat)])
        let after = run([replace(oldChat, newChat)], from: before)
        expectEqual(after.frames.count, 1)
        var expected = try #require(before.frames.first)
        expected.active = panel(newChat)
        expected.panels = [panel(newChat)]
        expectEqual(after.frames.first, expected)
        #expect(after.frame(of: panel(oldChat)) == nil)
    }

    @Test
    func keepsTheTabPlace() throws {
        let s = run([open("watchlist"), open(oldChat), open("reviews")])
        let id = { (raw: String) in s.frame(of: panel(raw))?.id ?? frameID(0) }
        let stacked = run(
            [
                .stack(id(oldChat), onto: id("watchlist")),
                .stack(id("reviews"), onto: id("watchlist")),
                .activate(panel(oldChat)),
            ], from: s)
        let before = try #require(stacked.frame(of: panel(oldChat)))
        expectEqual(before.panels.count, 3)
        let after = run([replace(oldChat, newChat)], from: stacked).frame(of: panel(newChat))
        expectEqual(after?.panels, before.panels.map { $0 == panel(oldChat) ? panel(newChat) : $0 })
        expectEqual(after?.active, panel(newChat))
        expectEqual(after?.id, before.id)
    }

    @Test
    func keepsAnotherActiveTab() {
        let s = run([open("watchlist"), open(oldChat)])
        let stacked = run([.stack(s.frames[1].id, onto: s.frames[0].id)], from: s)
        let after = run([.activate(panel("watchlist")), replace(oldChat, newChat)], from: stacked)
        expectEqual(after.frame(of: panel(newChat))?.active, panel("watchlist"))
        expectEqual(after.frame(of: panel(newChat))?.panels, [panel("watchlist"), panel(newChat)])
    }

    @Test
    func closesOnlyTheOldPanel() {
        let s = run([open(oldChat), open(newChat)])
        let after = run([replace(oldChat, newChat)], from: s)
        expectEqual(after.frames.map(\.panels), [[panel(newChat)]])
        expectEqual(after.frames.first?.id, s.frames.last?.id)
    }

    @Test
    func unknownOldPanel() {
        let s = run([open(newChat)])
        #expect(unchanged(s, replace(oldChat, newChat)))
    }

    @Test
    func refusedNewPanel() {
        // The type refuses the new ID, so no replace can run.
        #expect(PanelID("nonsense") == nil)
    }
}

// The restore of a minimised chat. A double-click on an Overview row runs the
// open action. These tests prove that open restores a minimised chat.
private func minimise(_ layout: WindowLayout, _ raw: String) throws -> WindowLayout {
    let frame = try #require(layout.frame(of: panel(raw)))
    return run([.minimise(frame.id)], from: layout)
}

@Suite("open restores a minimised chat")
struct RestoreOpenTests {
    @Test
    func restoresAndFocuses() throws {
        let s = run([open(chat), open("watchlist")])
        let minimised = try minimise(s, chat)
        expectEqual(minimised.frame(of: panel(chat))?.minimised, true)
        let next = run([open(chat)], from: minimised)
        expectEqual(next.frame(of: panel(chat))?.minimised, false)
        expectEqual(next.topFrame?.active, panel(chat))
    }

    @Test
    func restoresABackTab() throws {
        let s = run([open("watchlist"), open(chat)])
        let target = try #require(s.frame(of: panel("watchlist")))
        let source = try #require(s.frame(of: panel(chat)))
        let stacked = run([.stack(source.id, onto: target.id)], from: s)
        let back = run([open("watchlist")], from: stacked)
        expectEqual(back.frame(of: panel(chat))?.active, panel("watchlist"))
        let minimised = try minimise(back, chat)
        let next = run([open(chat)], from: minimised)
        let frame = next.frame(of: panel(chat))
        expectEqual(frame?.minimised, false)
        expectEqual(frame?.active, panel(chat))
        expectEqual(next.topFrame?.id, frame?.id)
    }

    @Test
    func restoresTheRightFrame() throws {
        let s = run([open(chat), open("watchlist"), open("event-log")])
        let minimised = try minimise(s, chat)
        let next = run([open(chat)], from: minimised)
        expectEqual(next.topFrame?.active, panel(chat))
        #expect(next.frames.filter(\.minimised).isEmpty)
        expectEqual(next.frames.count, 3)
    }
}
