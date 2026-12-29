import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// The folder tabs of an Overview as somebody uses them (docs/behaviour/overview.md, "Folder tabs").
// Where each tab goes is in FolderTabsTests.
@Suite("Overview folder tabs view", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct FolderTabsViewTests {
    private static let now = TestWallClock().milliseconds
    private nonisolated static let looks = TabsPosition.allCases.flatMap { position in
        TabsSize.allCases.map { OverviewLook(style: .tabs, position: position, size: $0) }
    }

    // Two that wait, a response, one that works and an idle one.
    private static let five = [
        overviewRow(1, "alpha", .testWorking(now: now)),
        overviewRow(2, "bravo", .testQuestion(now: now)),
        overviewRow(3, "charlie", .testFinished(now: now)), overviewRow(4, name: "delta"),
        overviewRow(5, "echo", .testApproval(now: now)),
    ]
    private static let fiveShown = [
        "echo", "bravo", "New responses 1", "Working 1", "Idle 1",
    ]

    private func parts(
        _ look: OverviewLook = OverviewLook(style: .tabs), rows: [SessionRow] = five
    ) async throws -> OverviewParts {
        let p = try await OverviewParts(rows: rows, size: NSSize(width: 1100, height: 600)) {
            $0.overviewLook = look
        }
        p.panels.card.frame = p.content.bounds
        p.content.addSubview(p.panels.card)
        return p
    }

    private func names(_ p: OverviewParts) -> [String] {
        p.list.tabsScene.faces.map { face in
            [face.name, face.count].compactMap(\.self).joined(separator: " ")
        }
    }

    private func tab(_ name: String, _ p: OverviewParts) throws -> NSRect {
        let face = try #require(p.list.tabsScene.faces.first { $0.name == name })
        return p.list.tabsScene.metrics.points(face.rect)
    }

    private func click(_ name: String, _ p: OverviewParts, clicks: Int = 1) throws {
        let rect = try tab(name, p)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            p.list.mouse(type, at: NSPoint(x: rect.midX, y: rect.midY), clicks: clicks)
        }
    }

    private func card(_ p: OverviewParts) async throws -> CGRect {
        await waitUntil {
            p.panels.card.layoutSubtreeIfNeeded()
            return (p.panels.card.card?.height ?? 0) > 0
        }
        return try #require(p.panels.card.card)
    }

    @Test(arguments: looks)
    func whatWaitsHasATabAndTheRestIsCounted(_ look: OverviewLook) async throws {
        let p = try await parts(look)
        expectEqual(names(p), Self.fiveShown)
    }

    @Test func nothingMovesWhileThePointerIsOverTheTabs() async throws {
        let p = try await parts()
        let bravo = try tab("bravo", p)
        p.list.mouse(.mouseMoved, at: NSPoint(x: bravo.midX, y: bravo.midY))
        var rows = Self.five
        rows[0] = overviewRow(1, "alpha", .testFinished(now: Self.now))
        await p.apply(rows)
        // Only the numbers are those of now.
        expectEqual(names(p), ["echo", "bravo", "New responses 2", "Working 0", "Idle 1"])
        p.list.hover(at: nil)
        await p.settle()
        expectEqual(names(p), ["echo", "bravo", "New responses 2", "Idle 1"])
    }

    // It comes last and moves none of the ones that wait already.
    @Test func whatNeedsAttentionHasItsTabAtOnce() async throws {
        let p = try await parts()
        let bravo = try tab("bravo", p)
        p.list.mouse(.mouseMoved, at: NSPoint(x: bravo.midX, y: bravo.midY))
        var rows = Self.five
        rows[0] = overviewRow(1, "alpha", .testError(now: Self.now))
        rows[2] = overviewRow(3, "charlie", .testWorking(now: Self.now))
        await p.apply(rows)
        expectEqual(names(p), ["echo", "bravo", "alpha", "New responses 0", "Idle 1"])
        expectEqual(try tab("bravo", p), bravo)
    }

    // It reads as one thing with its tab, so it starts at the tab's edge.
    @Test func theCardHangsFromItsTab() async throws {
        let top = try await parts()
        try click("bravo", top)
        let under = try await card(top)
        let tab = try tab("bravo", top)
        expectEqual(under.minX, max(8, tab.minX))
        expectEqual(under.minY, tab.maxY - 1)
        let side = try await parts(OverviewLook(style: .tabs, position: .side))
        try click("bravo", side)
        let beside = try await card(side)
        expectEqual(beside.maxX, try self.tab("bravo", side).minX + 1)
        expectEqual(beside.minY, try self.tab("bravo", side).minY)
    }

    // A click on a category shows its sessions, one of those its card, and the tab closes either.
    @Test func aCategoryOpensItsList() async throws {
        let p = try await parts()
        try click("Idle", p)
        expectEqual(p.model.card?.list, .heading(.idle))
        expectEqual(p.list.tabsScene.list(of: .heading(.idle)).map(\.line.name), ["delta"])
        let delta = OverviewSpot.row(Self.five[3].sessionId)
        p.list.pick(.spot(delta))
        expectEqual(p.selected, "delta")
        expectEqual(p.model.card?.spot, delta)
        await p.settle()
        expectEqual(p.list.tabsScene.open, .heading(.idle))
        try click("Idle", p)
        #expect(p.model.card == nil)
    }

    // The card of the first click can be lower than the list was, and the second one is for the
    // session all the same.
    @Test func aDoubleClickInAListOpensTheSession() async throws {
        let p = try await parts()
        try click("Idle", p)
        p.list.pick(.spot(.row(Self.five[3].sessionId)))
        let layer = p.panels.card
        let under = layer.convert(NSPoint(x: 5, y: layer.bounds.maxY - 5), to: nil)
        let second = NSEvent.mouseEvent(
            with: .leftMouseDown, location: under, modifierFlags: [], timestamp: 0,
            windowNumber: p.window.windowNumber, context: nil, eventNumber: 0, clickCount: 2,
            pressure: 1)
        #expect(layer.pressed(try #require(second)))
        expectEqual(p.sinks.opened, [Self.five[3].sessionId])
        #expect(p.model.card == nil)
    }

    @Test func aDoubleClickOpensTheSession() async throws {
        let p = try await parts()
        try click("bravo", p)
        await p.settle()
        try click("bravo", p, clicks: 2)
        expectEqual(p.sinks.opened, [Self.five[1].sessionId])
        // With the keyboard in the strip, what's selected gets its card, but not here.
        await p.settle()
        #expect(p.model.card == nil)
    }

    // There's no room for a line in the strip, so it's a tab, and that goes with the error.
    @Test func whatWentWrongHasATab() async throws {
        let p = try await parts()
        p.source.apply(rows: Self.five, error: .commandFailed(detail: "exit 1"))
        await waitUntil { p.list.tabsScene.faces.contains { $0.id == .problem } }
        #expect(p.body.errorLine.isHidden)
        try click("Error", p)
        expectEqual(p.model.card?.list, .problem)
        p.source.apply(rows: Self.five, error: nil)
        await waitUntil { p.model.card == nil }
        await p.settle()
        expectEqual(names(p), Self.fiveShown)
    }

    // Left and right go from one session to the next, also through those behind a number.
    @Test func theArrowsGoThroughAllSessions() async throws {
        let p = try await parts()
        p.list.focus()
        p.model.select(.row(Self.five[1].sessionId))
        p.send("ArrowRight")
        expectEqual(p.selected, "charlie")
        await p.settle()
        // A tab says little more than a name, so its card opens.
        await waitUntil { p.model.card != nil }
        expectEqual(p.model.card?.spot, .row(Self.five[2].sessionId))
    }

    @Test func tilesComeBackWithTheSetting() async throws {
        let p = try await parts()
        try click("Idle", p)
        p.model.overviewLook = OverviewLook()
        await p.settle()
        #expect(p.model.card == nil)
        #expect(p.shown.contains("# Idle"))
    }

    // The strip has the place of the title bar, so what's between the tabs moves the panel.
    @Test func theFrameMovesByTheStrip() async throws {
        let c = try await OverviewCanvas(rows: Self.five)
        defer { c.close() }
        let look = OverviewLook(style: .tabs)
        c.model.overviewLook = look
        c.layout.apply(.list(look.list))
        let frame = c.open("overview:1")
        c.layout.apply(.setRect(frame, rect(40, 40, 1000, 600)))
        let list = try #require(c.list(1))
        await waitUntil { !list.tabsScene.faces.isEmpty }
        c.canvas.layoutSubtreeIfNeeded()
        let view = try #require(c.frameView(frame))
        #expect(view.titleBar.isHidden)
        // After the last session and before the first number.
        let urgent = list.tabsScene.faces.last { $0.edge == .attention }
        let between = try #require(urgent).rect
        let point = list.convert(NSPoint(x: between.x + between.w + 30, y: 20), to: c.canvas)
        let mouse = MouseDriver(window: c.window)
        mouse.down(at: point, in: c.canvas)
        mouse.drag(to: CGPoint(x: point.x + 60, y: point.y + 50), in: c.canvas)
        mouse.up(at: CGPoint(x: point.x + 60, y: point.y + 50), in: c.canvas)
        expectEqual(c.layout.layout.frames.first?.rect, rect(100, 90, 1000, 600))
    }
}
