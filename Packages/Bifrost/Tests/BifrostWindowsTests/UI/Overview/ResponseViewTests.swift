// The last response in the card of a session (docs/behaviour/overview.md, "The card"). It's text
// from an agent, so it can hold anything: these draw it in the real card, on made-up rows.
import AppKit
import BifrostChatTestSupport
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostWindows

private let now = DetailsParts.now

@MainActor
private final class ResponseParts {
    let p: DetailsParts
    let host: NSView

    init() async throws {
        let first = overviewRow(1, "one", SessionActivity(state: .working, since: now))
        p = try await DetailsParts([first])
        let style = PanelStyle(metrics: p.h.look.metrics, transparency: 0, isSoft: true)
        let card = OverviewCardView(
            spot: .row(first.sessionId), model: p.overviews.model, item: p.model, sendBox: nil,
            style: style)
        host = NSHostingView(rootView: card)
        host.frame = NSRect(x: 0, y: 0, width: OverviewCardView.width, height: 500)
        // The window would make its own content view as wide as itself.
        let content = NSView()
        p.window.contentView = content
        content.addSubview(host)
    }

    func show(_ response: String, at: Int = now - 60_000, others: Int = 0, tick: Int = 0) {
        let rows = (1...others + 1).map { number in
            var row = overviewRow(
                number, "row \(number)",
                SessionActivity(
                    state: .working, since: at, lastActivityAt: now,
                    tool: ToolRun("npm test -- part-\(tick)", since: now), lastResponse: response,
                    respondedAt: at))
            row.usage = LiveUsage(model: "claude-opus-4-1", contextPercent: Double(tick % 100))
            return row
        }
        p.source.apply(rows: rows, error: nil)
    }

    // The texts of the response, once these words show.
    func texts(
        with words: String = "", sourceLocation: SourceLocation = #_sourceLocation
    ) async -> [NSTextView] {
        await waitUntil(sourceLocation: sourceLocation) {
            host.layoutSubtreeIfNeeded()
            return found.contains { words.isEmpty || $0.string.contains(words) }
        }
        return found
    }

    var found: [NSTextView] { all(NSTextView.self, in: host) }

    func close() { p.close() }
}

@MainActor
private func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
    view.subviews.flatMap { [$0 as? Kind].compactMap(\.self) + all(kind, in: $0) }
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

    // Whatever it is, it never makes the card wider, and it's all there.
    @Test(arguments: anything)
    func whateverItIsItFits(_ response: String) async throws {
        let p = try await ResponseParts()
        defer { p.close() }
        p.show(response)
        let texts = await p.texts()
        await waitUntil {
            p.host.layoutSubtreeIfNeeded()
            return p.found.allSatisfy { $0.frame.height > 0 }
        }
        let letters = texts.map(\.string).joined().filter(\.isLetter).count
        #expect(letters >= response.filter(\.isLetter).count - 2)
        // What's wider scrolls inside itself, and the card only scrolls down.
        let outer = try #require(all(NSScrollView.self, in: p.host).first)
        #expect((outer.documentView?.frame.width ?? 0) <= OverviewCardView.width)
        for text in texts {
            let around = text.enclosingScrollView ?? outer
            let frame = around.convert(around.bounds, to: p.host)
            #expect(frame.minX >= 0 && frame.maxX <= OverviewCardView.width)
        }
    }

    // The other sessions report all the time, and the card changes with what this one runs. The
    // response is drawn once for all of that, and again when there's another one.
    @Test func itsDrawnOnce() async throws {
        let p = try await ResponseParts()
        defer { p.close() }
        let table = "| File | Lines |\n|---|---|\n| a | 1 |"
        let response = "## Done\n\nThe basket rounds **once**.\n\n" + table
        p.show(response, others: 39)
        let before = await p.texts()
        try await Task.sleep(for: .milliseconds(100))
        p.host.layoutSubtreeIfNeeded()
        let edits = Edits(of: before)
        for tick in 1...30 {
            p.show(response, others: 39, tick: tick)
            try await Task.sleep(for: .milliseconds(5))
            p.host.layoutSubtreeIfNeeded()
        }
        expectEqual(edits.count, 0)
        #expect(p.found.elementsEqual(before, by: ===))
        p.show("Another one.", at: now, others: 39)
        _ = await p.texts(with: "Another one.")
        #expect(edits.count > 0)
    }

    // One with more than fits scrolls, and it's its start that shows.
    @Test func aLongOneStartsAtItsTop() async throws {
        let p = try await ResponseParts()
        defer { p.close() }
        p.show((1...80).map { "Line \($0)" }.joined(separator: "\n\n"))
        _ = await p.texts(with: "Line 80")
        let scroll = try #require(all(NSScrollView.self, in: p.host).first)
        await waitUntil { (scroll.documentView?.frame.height ?? 0) > 1000 }
        expectEqual(scroll.contentView.bounds.minY, 0)
        #expect(p.host.bounds.contains(scroll.convert(scroll.bounds, to: p.host)))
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
