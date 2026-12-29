import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostKeyboard
@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// What a card has in it and where that leaves its row (docs/behaviour/overview.md, "The card"),
// with the model of Selected Item behind it as in the app.
@Suite("Overview card content", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct OverviewCardContentTests {
    private nonisolated static let now = DetailsParts.now

    private static func said(_ text: String, _ state: SessionActivity.State? = .finished)
        -> SessionActivity
    {
        SessionActivity(
            state: state, since: now - 60_000, lastResponse: text, respondedAt: now - 60_000)
    }

    // The card of the first row by itself, as wide as it is over the canvas.
    private func card(_ p: DetailsParts) -> NSView {
        let spot = OverviewSpot.row(p.h.selection.selectedId ?? "")
        let style = PanelStyle(metrics: p.h.look.metrics, transparency: 0, isSoft: true)
        let view = OverviewCardView(
            spot: spot, model: p.overviews.model, item: p.model, sendBox: nil, style: style)
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        host.frame = NSRect(x: 0, y: 0, width: OverviewCardView.width, height: 400)
        // The window would make its own content view as wide as itself.
        let content = NSView()
        p.window.contentView = content
        content.addSubview(host)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func buttons(_ card: NSView) -> [(name: String, frame: NSRect)] {
        elements(card).compactMap { item in
            guard item.accessibilityRole?() == .button,
                let name = item.accessibilityLabel?() ?? nil, name != "Close",
                let frame = item.accessibilityFrame?()
            else { return nil }
            return (name, frame)
        }
        .sorted { $0.frame.minX < $1.frame.minX }
    }

    // SwiftUI's elements answer these calls without declaring the protocol.
    private func elements(_ view: NSView) -> [AnyObject] {
        var (next, found): ([AnyObject], [AnyObject]) = ([view], [])
        while let item = next.popLast() {
            found.append(item)
            next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
        }
        return found
    }

    // Also with keys that somebody made long, and never one over another or over the edge.
    @Test(arguments: [false, true])
    func allItsButtonsFit(hasLongKeys: Bool) async throws {
        let p = try await DetailsParts([
            overviewRow(1, "asks", .testQuestion(now: Self.now)),
            overviewRow(2, "wants", .testApproval(now: Self.now)),
        ])
        defer { p.close() }
        if hasLongKeys {
            let long = KeyBinding.chord(chord("Ctrl+Alt+Shift+Cmd+F12"))
            p.overviews.model.keys = KeyMap([
                keySlot("open:key2"): long, .openBeside: long, .dismiss: long, .nextAlert: long,
            ])
        }
        let card = card(p)
        let buttons = buttons(card)
        expectEqual(buttons.map(\.name), ["Open", "Open beside", "Dismiss", "Next"])
        let edge = card.window?.convertToScreen(card.convert(card.bounds, to: nil)) ?? .zero
        #expect(buttons.allSatisfy { edge.contains($0.frame) }, "\(buttons) in \(edge)")
        for (one, next) in zip(buttons, buttons.dropFirst()) {
            #expect(one.frame.maxX < next.frame.minX, "\(one) and \(next)")
        }
    }

    // It puts the session beside the one that's open, and the card is done then.
    @Test func openBesideOpensItThere() async throws {
        let open = overviewRow(2, "open", .testWorking(now: Self.now))
        let p = try await DetailsParts([overviewRow(1, "done", Self.said("It's done.")), open])
        defer { p.close() }
        p.h.layout.openChat(open.sessionId)
        p.overviews.model.showCard(in: .overview(1))
        let button = elements(card(p)).first { ($0.accessibilityLabel?() ?? nil) == "Open beside" }
        expectEqual(button?.accessibilityPerformPress?(), true)
        let id = try #require(p.h.selection.selectedId.flatMap(SessionID.init))
        expectEqual(p.h.layout.layout.inside[.overview(1)]?.beside, [.chat(id)])
        #expect(p.overviews.model.card == nil)
    }

    // A parked one has no chat, and one in another terminal has it there.
    @Test func onlyASessionOfOursOpensBeside() async throws {
        var external = overviewRow(1, "elsewhere", Self.said("It's done."))
        external.kind = .external
        for row in [external, overviewRow(1, "parked", SessionActivity(state: .parked))] {
            let p = try await DetailsParts([row])
            defer { p.close() }
            #expect(!buttons(card(p)).map(\.name).contains("Open beside"))
        }
    }

    // What it does now first, and then what it said in the turn before.
    @Test func aSessionAtWorkHasItsLastResponseToo() async throws {
        let p = try await DetailsParts([overviewRow(1, "works", .testWorking(now: Self.now))])
        defer { p.close() }
        let text = try #require(texts(card(p)).first)
        #expect(text.string.contains("I'll round once"))
        let colour = text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil)
        expectEqual(colour as? NSColor, Look.second.nsColor)
    }

    // A question in ordinary words is the end of a response, and the rest of that is there too.
    @Test func whatCameBeforeAQuestionIsThere() async throws {
        var asks = Self.said("There are three places that make a key.", .question)
        asks.request = .questions([SessionQuestion("Shall I join them?")])
        let p = try await DetailsParts([overviewRow(1, "asks", asks)])
        defer { p.close() }
        #expect(texts(card(p)).contains { $0.string.contains("three places") })
    }

    // Once somebody has scrolled into a response or selected some of it, the next one waits for its
    // button. Until then it just comes.
    @Test(arguments: [true, false])
    func aNewResponseWaitsForSomebodyWhoReads(hasScrolled: Bool) async throws {
        func long(_ word: String) -> String {
            (1...80).map { "\(word) \($0)" }.joined(separator: "\n\n")
        }
        func row(_ text: String, _ minutes: Int) -> SessionRow {
            var said = Self.said(text)
            said.respondedAt = Self.now - minutes * 60_000
            return overviewRow(1, "talks", said)
        }
        let p = try await DetailsParts([row(long("One"), 9)])
        defer { p.close() }
        let card = card(p)
        func shows(_ words: String) async {
            await waitUntil {
                card.layoutSubtreeIfNeeded()
                return texts(card).contains { $0.string.contains(words) }
            }
        }
        await shows("One 80")
        p.source.apply(rows: [row(long("Two"), 6)], error: nil)
        await shows("Two 80")
        let text = try #require(texts(card).first)
        // The text has a scroll view of its own, and what scrolls is the one of the card.
        let scroll = try #require(text.enclosingScrollView?.enclosingScrollView)
        await waitUntil { (scroll.documentView?.frame.height ?? 0) > 1000 }
        if hasScrolled {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            #expect(p.window.makeFirstResponder(text))
            text.setSelectedRange(NSRange(location: 0, length: 3))
        }
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(20))
            card.layoutSubtreeIfNeeded()
        }
        let top = scroll.contentView.bounds.minY
        p.source.apply(rows: [row("It's done.", 1)], error: nil)
        func button() -> AnyObject? {
            elements(card).first {
                $0.accessibilityRole?() == .button
                    && ($0.accessibilityLabel?() ?? nil) == "New response"
            }
        }
        await waitUntil {
            card.layoutSubtreeIfNeeded()
            return button() != nil
        }
        #expect(texts(card).contains { $0.string.contains("Two 80") })
        expectEqual(scroll.contentView.bounds.minY, top)
        expectEqual(button()?.accessibilityPerformPress?(), true)
        await shows("It's done.")
        let after = texts(card).first?.enclosingScrollView?.enclosingScrollView
        expectEqual(after?.contentView.bounds.minY, 0)
        #expect(button() == nil)
    }

    // What the card has isn't in the list of Selected Item as well, but without a card, as after a
    // click in the Watchlist, it's there like any other.
    @Test func selectedItemHasWhatNoCardShows() async throws {
        let p = try await DetailsParts([overviewRow(1, "asks", .testQuestion(now: Self.now))])
        defer { p.close() }
        let model = p.overviews.model
        p.source.history[try #require(p.h.selection.selectedId)] = [
            SessionEvent(id: 2, at: Self.now - 1, kind: .question, text: "Which one?"),
            SessionEvent(id: 1, at: Self.now - 9, kind: .finished, text: "It's done."),
        ]
        func listed() -> [String] {
            guard case .details(let details) = p.model.content else { return [] }
            return details.activity.happened.map(\.title)
        }
        expectEqual(listed(), ["Question", "New response"])
        model.showCard(in: .overview(1))
        expectEqual(listed(), ["New response"])
        model.closeCard()
        expectEqual(listed(), ["Question", "New response"])
        await waitUntil { p.overview.list.frame("asks") != nil }
        p.overview.list.click("asks")
        #expect(model.card != nil)
        expectEqual(listed(), ["New response"])
        // After a double-click there's none.
        model.closeCard()
        p.overview.list.doubleClick("asks")
        expectEqual(listed(), ["Question", "New response"])
    }

    private func texts(_ view: NSView) -> [NSTextView] {
        view.subviews.flatMap { [$0 as? NSTextView].compactMap(\.self) + texts($0) }
    }

    // Under its row, or above it, and lower than it would like to be when neither has the room.
    @Test func itNeverCoversItsRow() async throws {
        let long = (1...80).map { "Line \($0)" }.joined(separator: "\n\n")
        let rows = (1...9).map { overviewRow($0, "row \($0)", Self.said(long)) }
        let p = try await DetailsParts(rows, size: NSSize(width: 800, height: 500))
        defer { p.close() }
        let content = NSView(frame: p.overview.frame)
        p.window.contentView = content
        let layer = p.overviews.card
        layer.frame = content.bounds
        content.addSubview(p.overview)
        content.addSubview(layer)
        await waitUntil { p.overview.list.frame("row 9") != nil }
        for row in rows {
            p.h.selection.selectedId = row.sessionId
            p.overviews.model.showCard(in: .overview(1))
            let place = try #require(p.overview.list.frame(row.name))
            let shown = layer.convert(place, from: p.overview.list)
            await waitUntil {
                layer.layoutSubtreeIfNeeded()
                return layer.card.map { $0.height > 100 && !$0.intersects(shown) } == true
            }
            let card = try #require(layer.card)
            #expect(layer.bounds.contains(card), "\(card)")
            p.overviews.model.closeCard()
            await waitUntil { layer.card == nil }
        }
    }
}
