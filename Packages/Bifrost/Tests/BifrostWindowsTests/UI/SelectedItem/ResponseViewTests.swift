// The last response in Selected Item (docs/behaviour/actions.md, "The last response"). It's text
// from an agent, so it can hold anything: these draw it in the real panel, on made-up rows.
import AppKit
import BifrostChatTestSupport
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

private let now = 1_800_000_000_000

@MainActor
private final class ResponseParts {
    let h: ActionsHarness
    let source = FakeRowSource()
    let part: SelectedItemPanels
    let window: NSWindow
    let body: SelectedItemPanel

    init(size: NSSize = NSSize(width: 370, height: 600)) async throws {
        h = try await ActionsHarness()
        h.list.read(from: source)
        let overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: h.clock, now: { Date(timeIntervalSince1970: Double(now) / 1000) })
        part = SelectedItemPanels(runner: h.runner, overviews: overviews, look: h.look)
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        body = try #require(part.body(for: .selectedItem) as? SelectedItemPanel)
        body.frame = NSRect(origin: .zero, size: size)
        window.contentView = body
        h.selection.selectedId = s1
    }

    func show(
        _ response: String, at: Int = now - 60_000, asks: [SessionQuestion] = [], others: Int = 0,
        tick: Int = 0
    ) {
        let rows = ([s1] + (0..<others).map { "other-\($0)" }).map { id in
            var row = SessionRow.test(sessionId: id, name: id, cwd: "/work/shop", state: .working)
            row.usage = LiveUsage(model: "claude-opus-4-1", contextPercent: Double(tick % 100))
            row.activity = SessionActivity(
                state: .working, since: at, lastActivityAt: now,
                tool: ToolRun("npm test -- part-\(tick)", since: now), lastResponse: response,
                respondedAt: at)
            if id == s1, !asks.isEmpty {
                row.state = .needsYou
                row.activity.state = .question
                row.activity.request = .questions(asks)
            }
            return row
        }
        source.apply(rows: rows, error: nil)
    }

    // The scroll view of the tab, and not the one of a question.
    var scroll: NSScrollView? { body.reader.scrolled?.enclosingScrollView }

    // Shows 80 lines and scrolls them, as somebody who's reading does.
    func read(to y: Double) async throws -> NSScrollView {
        show(lines("Line"))
        _ = await texts()
        await waitUntil {
            body.layoutSubtreeIfNeeded()
            return (scroll?.documentView?.frame.height ?? 0) > 1000
        }
        let scroll = try #require(scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        await waitUntil { abs(body.reader.offset - y) < 1 }
        return scroll
    }

    // Where the text with these words is in the panel, from the top.
    func place(of words: String) -> Double? {
        found.first { $0.string.contains(words) }.map {
            $0.convert($0.bounds, to: body).minY.rounded()
        }
    }

    // Every place that the response has from now until the question shows or is gone.
    func places(untilAsked isAsked: Bool) async -> Set<Double?> {
        var places: Set<Double?> = []
        await waitUntil {
            body.layoutSubtreeIfNeeded()
            places.insert(place(of: "Line 80"))
            return (place(of: "Which one?") != nil) == isAsked
        }
        // And a moment later, as a scroll that SwiftUI kept would come after it.
        try? await Task.sleep(for: .milliseconds(100))
        body.layoutSubtreeIfNeeded()
        return places.union([place(of: "Line 80")])
    }

    // The texts of the response, once it shows.
    func texts(sourceLocation: SourceLocation = #_sourceLocation) async -> [NSTextView] {
        await waitUntil(sourceLocation: sourceLocation) {
            body.layoutSubtreeIfNeeded()
            return !found.isEmpty
        }
        return found
    }

    var found: [NSTextView] {
        all(NSTextView.self, in: body).filter { !$0.isEditable && $0 !== body.sendBox.field }
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
    view.subviews.flatMap { [$0 as? Kind].compactMap(\.self) + all(kind, in: $0) }
}

private func lines(_ word: String) -> String {
    (1...80).map { "\(word) \($0)" }.joined(separator: "\n\n")
}

private func tableRow(_ word: String) -> String {
    let cells = (1...20).map { "\(word) \($0)" }
    return "| " + cells.joined(separator: " | ") + " |"
}

private let anything = [
    String(repeating: "x", count: 4000),
    [tableRow("Column"), "|" + String(repeating: "---|", count: 20), tableRow("value")]
        .joined(separator: "\n"),
    "It goes like this:\n\n```ts\nexport const total = (lines: Line[]) => {\n  return",
    "שלום עולם. זה הטקסט הראשון.\n\nمرحبا بالعالم",
]

@Suite("the last response", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct ResponseViewTests {
    // Only a link to the web can be clicked, a tag is only text, and nothing of it is a picture,
    // so there's nothing that could load.
    @Test func onlyWebLinksCanBeClicked() async throws {
        let p = try await ResponseParts()
        defer { p.close() }
        p.show(
            """
            See [the notes](https://example.com/notes) and [plain](http://example.com/old).

            Not [a file](file:///etc/hosts), [a script](javascript:alert(1)), [an app](bifrost://x),
            [a letter](mailto:a@example.com) or [data](data:text/html,x).

            <script>alert(1)</script>

            <img src="https://example.com/one.png"> ![two](https://example.com/two.png)

            <a href="file:///etc/hosts">three</a>
            """)
        let texts = await p.texts()
        var links: Set<String> = []
        for text in texts {
            let storage = try #require(text.textStorage)
            let whole = NSRange(location: 0, length: storage.length)
            #expect(!storage.containsAttachments(in: whole))
            storage.enumerateAttribute(.link, in: whole) { link, _, _ in
                if let link = link as? URL { links.insert(link.absoluteString) }
            }
        }
        #expect(links.contains("https://example.com/notes"))
        #expect(links.allSatisfy { $0.hasPrefix("https://") || $0.hasPrefix("http://") })
    }

    // Whatever it is, it never makes the panel wider, and it's all there.
    @Test(arguments: anything)
    func whateverItIsItFits(_ response: String) async throws {
        let p = try await ResponseParts()
        defer { p.close() }
        p.show(response)
        let texts = await p.texts()
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.found.allSatisfy { $0.frame.height > 0 }
        }
        let letters = texts.map(\.string).joined().filter(\.isLetter).count
        #expect(letters >= response.filter(\.isLetter).count - 2)
        // What's wider scrolls inside itself, and the scroll view of the tab only goes down.
        let outer = try #require(all(NSScrollView.self, in: p.body).first)
        #expect((outer.documentView?.frame.width ?? 0) <= 370)
        for text in texts {
            let around = text.enclosingScrollView ?? outer
            let frame = around.convert(around.bounds, to: p.body)
            #expect(frame.minX >= 0 && frame.maxX <= 370)
        }
    }

    // The other sessions report all the time, and the header changes with this one's tool and its
    // context. The response is drawn once for all of that, and again when there's another one.
    @Test func itsDrawnOnce() async throws {
        let p = try await ResponseParts()
        defer { p.close() }
        let table = "| File | Lines |\n|---|---|\n| a | 1 |"
        let response = "## Done\n\nThe basket rounds **once**.\n\n" + table
        p.show(response, others: 39)
        let before = await p.texts()
        try await Task.sleep(for: .milliseconds(100))
        p.body.layoutSubtreeIfNeeded()
        let edits = Edits(of: before)
        for tick in 1...30 {
            p.show(response, others: 39, tick: tick)
            try await Task.sleep(for: .milliseconds(5))
            p.body.layoutSubtreeIfNeeded()
        }
        expectEqual(edits.count, 0)
        #expect(p.found.elementsEqual(before, by: ===))
        p.show("Another one.", at: now, others: 39)
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.found.map(\.string).contains { $0.contains("Another one.") }
        }
        #expect(edits.count > 0)
    }

    // It's the start of a long response that shows, and not where somebody left the one before.
    @Test func aNewResponseStartsAtItsTop() async throws {
        let p = try await ResponseParts()
        defer { p.close() }
        let scroll = try await p.read(to: 400)
        // Somebody's reading, so the next one waits.
        let next = lines("Next")
        p.show(next, at: now)
        try await Task.sleep(for: .milliseconds(100))
        p.body.layoutSubtreeIfNeeded()
        #expect(p.found.contains { $0.string.contains("Line 80") })
        expectEqual(scroll.contentView.bounds.minY.rounded(), 400)
        // Another session starts at the top of its own, and its question doesn't change that.
        var other = SessionRow.test(sessionId: s2, name: "two", state: .idle)
        other.activity = SessionActivity(
            state: .question, since: now, request: .questions([SessionQuestion("Which one?")]),
            lastResponse: next, respondedAt: now)
        p.source.apply(rows: p.source.rows + [other], error: nil)
        p.h.selection.selectedId = s2
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.place(of: "Next 80") != nil && p.place(of: "Which one?") != nil
        }
        try await Task.sleep(for: .milliseconds(100))
        p.body.layoutSubtreeIfNeeded()
        expectEqual(p.scroll?.contentView.bounds.minY, 0)
    }

    // The question comes in above the response, and the line somebody's reading stays where it is
    // on the screen. In a low panel all of it scrolls together, and the same goes.
    @Test(arguments: [600.0, 220])
    func aQuestionMovesNothingForAReader(height: Double) async throws {
        let p = try await ResponseParts(size: NSSize(width: 370, height: height))
        defer { p.close() }
        _ = try await p.read(to: 400)
        let before = p.place(of: "Line 80")
        #expect(before != nil)
        let asks = [SessionQuestion("Which one?", choices: ["This one", "That one"])]
        p.show(lines("Line"), asks: asks)
        expectEqual(await p.places(untilAsked: true), [before])
        #expect((p.scroll?.contentView.bounds.minY ?? 0) > 450)
        p.show(lines("Line"))
        expectEqual(await p.places(untilAsked: false), [before])
        expectEqual(p.scroll?.contentView.bounds.minY.rounded(), 400)
    }

    // Nobody scrolled, so the response still starts at its first line, under the question. A long
    // question takes 40 % of the panel, or less in a low one, and the response and the send box
    // stay in view.
    @Test(arguments: [(600.0, 240.0), (270, 80)])
    func aLongQuestionLeavesRoomForTheRest(height: Double, most: Double) async throws {
        let p = try await ResponseParts(size: NSSize(width: 370, height: height))
        defer { p.close() }
        p.show(lines("Line"))
        _ = await p.texts()
        let choices = (1...40).map { "Choice \($0)" }
        p.show(lines("Line"), asks: [SessionQuestion("Which one?", choices: choices)])
        _ = await p.places(untilAsked: true)
        let scroll = try #require(p.scroll)
        expectEqual(scroll.contentView.bounds.minY, 0)
        let box = try #require(all(NSScrollView.self, in: p.body).first { $0 !== scroll })
        expectEqual(box.frame.height.rounded(), most)
        #expect((box.documentView?.frame.height ?? 0) > 600)
        let top = { (view: NSView) in view.convert(view.bounds, to: p.body).minY }
        #expect(top(box) < top(scroll))
        #expect(scroll.frame.height > 30)
        #expect(p.body.bounds.contains(p.body.sendBox.convert(p.body.sendBox.bounds, to: p.body)))
    }
}

// How often these texts were changed.
@MainActor
private final class Edits {
    private(set) var count = 0

    init(of texts: [NSTextView]) {
        for text in texts {
            NotificationCenter.default.addObserver(
                self, selector: #selector(edited),
                name: NSTextStorage.didProcessEditingNotification, object: text.textStorage)
        }
    }

    @objc private func edited() { count += 1 }
}
