import AppKit
import BifrostChatTestSupport
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostWindows

// Where the card of a session is and what closes it (docs/behaviour/overview.md, "The card").
// What's in it is Selected Item's (SelectedItemTests).
@Suite("Overview card", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct OverviewCardTests {
    private static let now = TestWallClock().milliseconds

    // The tiles fill the window, with the card's layer over them as on the canvas.
    private func parts(_ size: NSSize) async throws -> OverviewParts {
        let names = (0..<12).map { overviewRow($0 + 10, name: "idle \($0)") }
        let p = try await OverviewParts(
            rows: [
                overviewRow(1, "asks", .testQuestion(now: Self.now)),
                overviewRow(2, "wants", .testApproval(now: Self.now)),
            ] + names, size: size)
        p.panels.card.frame = p.content.bounds
        p.content.addSubview(p.panels.card)
        return p
    }

    private func card(_ p: OverviewParts) async throws -> CGRect {
        await waitUntil {
            p.panels.card.layoutSubtreeIfNeeded()
            return (p.panels.card.card?.height ?? 0) > 0
        }
        return try #require(p.panels.card.card)
    }

    // Right under its row, or above it, and always whole inside the window.
    @Test func itIsNextToItsRow() async throws {
        let p = try await parts(NSSize(width: 880, height: 600))
        p.click("wants")
        let row = p.panels.card.convert(try #require(p.frame("wants")), from: p.list)
        let under = try await card(p)
        expectEqual(under.minX, row.minX)
        #expect(under.minY > row.maxY && under.minY - row.maxY < 5)
        p.model.closeCard()
        await waitUntil { p.panels.card.card == nil }
        p.click("idle 11")
        let last = p.panels.card.convert(try #require(p.frame("idle 11")), from: p.list)
        let above = try await card(p)
        #expect(above.maxY < last.minY && last.minY - above.maxY < 5)
        #expect(p.panels.card.bounds.insetBy(dx: 7, dy: 7).contains(above))
    }

    // What comes in moves the rows and never the card, as somebody's reading it or about to press a
    // button in it.
    @Test func itStaysWhereItIsWhenAQuestionComesIn() async throws {
        let p = try await parts(NSSize(width: 880, height: 600))
        p.click("idle 3")
        await p.endClick()
        let before = try await card(p)
        var row = p.frame("idle 3")
        func stays(_ rows: [SessionRow]) async {
            await p.apply(p.source.rows + rows)
            #expect(p.frame("idle 3") != row)
            row = p.frame("idle 3")
            for _ in 0..<12 {
                p.panels.card.layoutSubtreeIfNeeded()
                expectEqual(p.panels.card.card, before)
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
        await stays([overviewRow(40, "fails", .testError(now: Self.now))])
        #expect(p.model.card != nil)
        // Also once they've pressed a key, as in its field.
        p.panels.letGo()
        await stays([overviewRow(41, "asks too", .testQuestion(now: Self.now))])
        // The next one they select has it again.
        p.model.select(.row(p.source.rows[0].sessionId))
        await waitUntil {
            p.panels.card.layoutSubtreeIfNeeded()
            return p.panels.card.card.map { $0.minY < before.minY } == true
        }
    }

    // In a small window it's as wide and as high as there's room.
    @Test func itFitsASmallWindow() async throws {
        let p = try await parts(NSSize(width: 300, height: 240))
        p.click("Needs attention")
        p.click("asks")
        let card = try await card(p)
        #expect(p.panels.card.bounds.contains(card), "\(card)")
    }

    // Only the card itself takes the pointer. A press anywhere else closes it, but the tiles do
    // that themselves, as a click on its own row closes it for good.
    @Test func aPressOutsideClosesIt() async throws {
        let p = try await parts(NSSize(width: 880, height: 600))
        let layer = p.panels.card
        func press(_ point: NSPoint, in view: NSView) throws {
            _ = layer.pressed(
                try #require(
                    NSEvent.mouseEvent(
                        with: .leftMouseDown, location: view.convert(point, to: nil),
                        modifierFlags: [], timestamp: 0, windowNumber: p.window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        p.click("wants")
        let card = try await card(p)
        let inside = NSPoint(x: card.midX, y: card.midY)
        #expect(layer.hitTest(p.content.convert(inside, from: layer)) != nil)
        #expect(layer.hitTest(p.content.convert(NSPoint(x: 860, y: 590), from: layer)) == nil)
        try press(inside, in: layer)
        #expect(p.model.card != nil)
        try press(NSPoint(x: 860, y: 300), in: p.list)
        #expect(p.model.card != nil)
        // Beside the tiles, as on another panel.
        p.body.frame.size.width = 600
        p.body.autoresizingMask = []
        p.body.layoutSubtreeIfNeeded()
        try press(NSPoint(x: 860, y: 590), in: layer)
        #expect(p.model.card == nil)
    }

    // The session went, or was answered elsewhere and has gone on.
    @Test func itGoesWithItsSession() async throws {
        let p = try await parts(NSSize(width: 880, height: 600))
        p.click("wants")
        _ = try await card(p)
        await p.apply(p.source.rows.filter { $0.name != "wants" })
        await waitUntil { p.panels.card.card == nil }
        #expect(p.model.card == nil)
        p.click("asks")
        _ = try await card(p)
        var rows = p.source.rows
        rows[0] = overviewRow(1, "asks", .testWorking(now: Self.now))
        await p.apply(rows)
        await waitUntil { p.panels.card.card == nil }
        // The selection stays with it.
        expectEqual(p.selected, "asks")
    }
}
