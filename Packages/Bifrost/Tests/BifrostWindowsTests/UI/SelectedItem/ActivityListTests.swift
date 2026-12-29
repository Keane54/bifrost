// The list of Selected Item in its panel (docs/behaviour/actions.md, "What runs and what
// happened"): where its lines are while things happen, and the keyboard in it.
import AppKit
import BifrostChatTestSupport
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

private let now = 1_800_000_000_000

@MainActor
private final class ListParts {
    let h: ActionsHarness
    let source = FakeRowSource()
    let part: SelectedItemPanels
    let window: NSWindow
    let body: SelectedItemPanel

    init(height: Double = 500) async throws {
        h = try await ActionsHarness()
        h.list.read(from: source)
        let overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: h.clock, now: { Date(timeIntervalSince1970: Double(now) / 1000) })
        part = SelectedItemPanels(runner: h.runner, overviews: overviews, look: h.look)
        let size = NSSize(width: 370, height: height)
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        body = try #require(part.body(for: .selectedItem) as? SelectedItemPanel)
        body.frame = NSRect(origin: .zero, size: size)
        window.contentView = body
        h.selection.selectedId = s1
    }

    // So many turns in both sessions, and so many running agents in the first.
    func show(events: Int, agents: Int = 2) {
        for id in [s1, s2] {
            source.history[id] = (1...events).reversed().map { number in
                SessionEvent(
                    id: number, at: now - 60_000, kind: .finished,
                    text: "\(id == s1 ? "one" : "two") \(number)")
            }
        }
        let running = (0..<agents).map { number in
            SessionAgent(
                id: "a\(number)", task: "Shelf \(number)", tool: ToolRun("reading", since: now),
                lastActivityAt: now, startedAt: now - 60_000 + number)
        }
        let rows = [s1, s2].map { id in
            var row = SessionRow.test(sessionId: id, name: id, cwd: "/work/shop", state: .working)
            row.activity = SessionActivity(
                state: .waitingForAgents, since: now, agents: id == s1 ? running : [])
            return row
        }
        source.apply(rows: rows, error: nil)
    }

    var scroll: NSScrollView? { body.reader.scrolled?.enclosingScrollView }

    // Where the line with this text is in the panel, from the top. Its tooltip has the text.
    func place(_ text: String) -> Double? {
        all(TipAnchorView.self, in: body).first { $0.text == text }.map {
            $0.convert($0.bounds, to: body).minY.rounded()
        }
    }

    func layOut() async {
        body.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(20))
        body.layoutSubtreeIfNeeded()
    }

    func scroll(to y: Double) async throws {
        await waitUntil {
            body.layoutSubtreeIfNeeded()
            return (scroll?.documentView?.frame.height ?? 0) > y + 400
        }
        let scroll = try #require(scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        await waitUntil { abs(body.reader.offset - y) < 1 }
        await layOut()
    }

    // Every place that a line has while the panel shows a change, and a moment longer.
    func places(of text: String) async -> Set<Double?> {
        var places: Set<Double?> = []
        for _ in 0..<12 {
            body.layoutSubtreeIfNeeded()
            places.insert(place(text))
            try? await Task.sleep(for: .milliseconds(15))
        }
        return places
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

@MainActor
private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
    view.subviews.flatMap { [$0 as? Kind].compactMap(\.self) + all(kind, in: $0) }
}

@Suite("the list in Selected Item", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct ActivityListTests {
    // New ones come in above, one at a time and many at once, and the line that somebody's reading
    // stays where it is on the screen. In a low panel the header scrolls along, and the same goes.
    @Test(arguments: [500.0, 220])
    func whatComesInMovesNothingForAReader(height: Double) async throws {
        let p = try await ListParts(height: height)
        defer { p.close() }
        p.show(events: 60)
        try await p.scroll(to: 600)
        let seen = try #require((1...60).last { (p.place("one \($0)") ?? -1) > 40 })
        let text = "one \(seen)"
        let before = p.place(text)
        for events in [61, 62, 70] {
            p.show(events: events)
            expectEqual(await p.places(of: text), [before], "with \(events)")
        }
        p.show(events: 70, agents: 4)
        expectEqual(await p.places(of: text), [before])
        // One that ended stays until somebody has left the list.
        p.show(events: 70, agents: 1)
        expectEqual(await p.places(of: text), [before])
        expectEqual(p.body.reader.shown.running.count, 4)
        try await p.scroll(to: 0)
        await waitUntil { p.body.reader.shown.running.count == 1 }
    }

    // The same after E, whether what comes in is a response or an agent. The stripe stays with the
    // line it was on from the start, so an arrow goes on from there.
    @Test(arguments: [0, 2])
    func whatComesInMovesNothingForTheKeyboard(agents: Int) async throws {
        let p = try await ListParts()
        defer { p.close() }
        p.show(events: 60, agents: agents)
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.place("one 60") != nil
        }
        p.part.toggleActivity(s1)
        await p.layOut()
        let first: ActivityPart.Line.ID = agents == 0 ? .event(60) : .agent("a0")
        try await p.scroll(to: 600)
        let seen = try #require((1...60).last { (p.place("one \($0)") ?? -1) > 40 })
        let before = p.place("one \(seen)")
        for more in 1...2 {
            p.show(events: 60 + more, agents: agents == 0 ? 0 : agents + more)
            expectEqual(await p.places(of: "one \(seen)"), [before], "with \(more) more")
        }
        expectEqual(p.part.model.picked(in: s1), first)
        // At the top it stays there too, and the new line is above the one with the stripe.
        try await p.scroll(to: 0)
        p.show(events: 63, agents: agents)
        await waitUntil { p.body.reader.shown.happened.first?.id == .event(63) }
        await p.layOut()
        expectEqual(p.scroll?.contentView.bounds.minY, 0)
        expectEqual(p.part.model.picked(in: s1), first)
    }

    // An error is above the list, and the lines stay where they are for somebody who reads them.
    @Test func anErrorMovesNothingForAReader() async throws {
        let p = try await ListParts()
        defer { p.close() }
        p.show(events: 60)
        try await p.scroll(to: 600)
        let seen = try #require((1...60).last { (p.place("one \($0)") ?? -1) > 220 })
        let before = p.place("one \(seen)")
        let messages = p.h.runner.messages
        messages.sendFailed(messages.sendStarts(s1), .noMessages)
        let top = p.scroll?.frame.height
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.scroll?.frame.height != top
        }
        await p.layOut()
        expectEqual(p.place("one \(seen)"), before)
        messages.closeError()
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.scroll?.frame.height == top
        }
        await p.layOut()
        expectEqual(p.place("one \(seen)"), before)
    }

    // There can be a lot of it, and the other sessions report all the time.
    @Test func anotherSessionDoesNotWorkTheListOutAgain() async throws {
        let p = try await ListParts()
        defer { p.close() }
        p.show(events: 60)
        func shown() -> Int? {
            guard case .details(let details) = p.part.model.content else { return nil }
            return details.activity.happened.count
        }
        expectEqual(shown(), 60)
        let made = p.part.model.pastsMade
        for tick in 1...5 {
            var rows = p.source.rows
            rows[1].activity.tool = ToolRun("step \(tick)", since: now)
            p.source.apply(rows: rows, error: nil)
            expectEqual(shown(), 60)
        }
        expectEqual(p.part.model.pastsMade, made)
        p.show(events: 61)
        expectEqual(shown(), 61)
        expectEqual(p.part.model.pastsMade, made + 1)
    }

    // Another session starts at the top of its own, with nothing of the one before.
    @Test func anotherSessionStartsAtItsTop() async throws {
        let p = try await ListParts()
        defer { p.close() }
        p.show(events: 60)
        try await p.scroll(to: 600)
        p.h.selection.selectedId = s2
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.place("two 60") != nil
        }
        await p.layOut()
        expectEqual(p.scroll?.contentView.bounds.minY, 0)
        expectEqual(p.body.reader.shown.happened.count, 60)
        #expect(p.body.reader.shown.running.isEmpty && p.place("one 60") == nil)
    }

    // The arrows go on past what's in sight, and the line they're on is always there to see.
    @Test func theLineOfTheKeyboardIsInSight() async throws {
        let p = try await ListParts()
        defer { p.close() }
        p.show(events: 60)
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.place("one 60") != nil
        }
        p.part.toggleActivity(s1)
        #expect(p.window.firstResponder === p.body.list)
        let down = try #require(
            USKeyboard.keyEvent(
                down: true, id: "ArrowDown", mods: [], isRepeat: false, window: p.window))
        for _ in 0..<30 {
            p.body.list.keyDown(with: down)
            await p.layOut()
        }
        expectEqual(p.part.model.picked(in: s1), .event(32))
        let scroll = try #require(p.scroll)
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            guard let place = p.place("one 32") else { return false }
            let frame = scroll.convert(scroll.bounds, to: p.body)
            return place >= frame.minY && place < frame.maxY
        }
    }
}
