import AppKit
import BifrostChatTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostKeyboard
@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// The card is a menu to whoever clicks (docs/behaviour/overview.md, "The card"): all of it is there
// in the first frame, and nothing slides, fades or grows. So the picture right after a click is the
// same as the one that's left when any movement would be over.
@Suite("Overview card at once", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct CardAtOnceTests {
    private nonisolated static let now = DetailsParts.now
    private nonisolated static let styles = [OverviewStyle.tiles, .tabs]

    private let p: DetailsParts
    private var list: OverviewListView { p.overview.list }

    init() async throws {
        var talks = SessionActivity(state: .finished, since: Self.now - 60_000)
        talks.lastResponse = """
            Rates now come from the courier, and the old table is gone.

            - The basket asks for a rate once an address is there.
            - An order that's older than a week keeps the rate it had.

            | Region | Before | Now |
            |---|---|---|
            | North | 4.95 | 4.60 |
            """
        talks.respondedAt = talks.since
        p = try await DetailsParts(
            [
                overviewRow(1, "asks", .testQuestion(now: Self.now)),
                overviewRow(2, "fails", .testError(now: Self.now)),
                overviewRow(3, "talks", talks),
                overviewRow(4, "talks too", .testFinished(now: Self.now)),
            ], size: NSSize(width: 900, height: 600))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        p.window.contentView = content
        p.window.actsAsKey = true
        for view in [p.overview, p.overviews.card] {
            view.frame = content.bounds
            content.addSubview(view)
        }
    }

    private func show(_ style: OverviewStyle) async {
        p.overviews.model.overviewLook = OverviewLook(style: style)
        await waitUntil {
            content.layoutSubtreeIfNeeded()
            return list.input?.look.style == style && place("asks") != nil
        }
    }

    private var content: NSView { p.window.contentView ?? NSView() }

    private func place(_ name: String) -> NSPoint? {
        let isTabs = list.input?.look.style == .tabs
        let face = list.tabsScene.faces.first { $0.name == name }
        let tab = face.map { list.tabsScene.metrics.points($0.rect) }
        return (isTabs ? tab : list.frame(name)).map { NSPoint(x: $0.midX, y: $0.midY) }
    }

    private func press(_ name: String) throws {
        list.mouse(.leftMouseDown, at: try #require(place(name)))
    }

    private func release(_ name: String) throws {
        list.mouse(.leftMouseUp, at: try #require(place(name)))
    }

    private func key(_ id: String) throws {
        list.keyDown(
            with: try #require(
                USKeyboard.keyEvent(
                    down: true, id: id, mods: [], isRepeat: false, window: p.window)))
    }

    // What the card and its layer have drawn now, without another turn of the run loop.
    private func picture() throws -> Data {
        content.layoutSubtreeIfNeeded()
        let ground = ThemeTokens.panelFocus(transparency: 0).nsColor
        let image = try #require(Snapshot.image(of: p.overviews.card, background: ground))
        return try #require(image.dataProvider?.data) as Data
    }

    private func isAtOnce(
        _ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ act: () throws -> Void
    ) async throws {
        let before = try picture()
        try act()
        let first = try picture()
        // Longer than any movement in an Overview, and than what a click could wait for.
        try await Task.sleep(for: .seconds(0.3))
        p.h.clock.advance(by: .seconds(1))
        try await Task.sleep(for: .seconds(0.5))
        let last = try picture()
        #expect(before != last, "\(what): nothing changed", sourceLocation: sourceLocation)
        #expect(first == last, "\(what): it wasn't all there", sourceLocation: sourceLocation)
    }

    @Test(arguments: styles)
    func aClickShowsAllOfItAtOnce(_ style: OverviewStyle) async throws {
        await show(style)
        for name in ["asks", "fails"] {
            try press(name)
            try await isAtOnce(name) { try release(name) }
        }
        try press("fails")
        try await isAtOnce("the same one closes it") { try release("fails") }
        // The sessions behind a heading, and the card of one of them in its place.
        guard style == .tabs else { return }
        try press("New responses")
        try await isAtOnce("a list") { try release("New responses") }
        let talks = try #require(p.source.rows.first { $0.name == "talks" })
        try await isAtOnce("one of the list") { list.pick(.spot(.row(talks.sessionId))) }
    }

    @Test(arguments: styles)
    func theKeysShowAllOfItAtOnce(_ style: OverviewStyle) async throws {
        await show(style)
        list.focus()
        try await isAtOnce("Space") { try key("Space") }
        try await isAtOnce("Next") { p.commands.run(.nextAlert) }
        try await isAtOnce("Esc") { try key("Escape") }
        guard style == .tabs else { return }
        // What the keyboard goes to has its card, as a tab says little more than a name.
        try await isAtOnce("an arrow") { try key("ArrowRight") }
    }
}
