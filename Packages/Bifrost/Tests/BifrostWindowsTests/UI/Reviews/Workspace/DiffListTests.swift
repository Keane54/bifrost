import AppKit
import BifrostKeyboard
import BifrostReviews
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostWindows

// The code as the review window fills it: what it tells, and what never moves.
@Suite("review code", .testTimeLimit, .tags(.window))
@MainActor
struct DiffListTests {
    private final class Heard {
        var events: [DiffEvent] = []

        var needs: [String] {
            events.compactMap { event -> String? in
                if case .needs(let path) = event { path } else { nil }
            }
        }
        var drawn: Int {
            events.count { event -> Bool in
                if case .drawn = event { true } else { false }
            }
        }
        var sight: InSight? {
            for case .inSight(let sight) in events.reversed() { return sight }
            return nil
        }
    }

    private let keeper = DiffListKeeper()
    private let heard = Heard()
    private let window: NSWindow

    init() {
        UITestApp.prepare()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = keeper.view
        window.layoutIfNeeded()
    }

    private func shown(
        _ comparison: UUID, lines: [Int?], cards: [CardPlace] = []
    ) throws -> DiffShown {
        DiffShown(
            comparison: comparison,
            files: try lines.enumerated().map { index, count in
                FileShown(path: "\(index)", diff: try count.map { try Workspace.diff($0) })
            }, cards: cards, header: { AnyView(Text($0)) },
            card: { _ in AnyView(TextField("Reply", text: .constant(""))) })
    }

    private func show(_ shown: DiffShown, jump: DiffJump? = nil) {
        keeper.show(shown, jump: jump, size: 12) { [heard] in heard.events.append($0) }
        window.layoutIfNeeded()
    }

    private var top: CGFloat { keeper.view.contentView.bounds.minY }

    // Where the row is in the view.
    private func place(_ id: String) throws -> CGFloat {
        let index = try #require(keeper.view.rows.firstIndex { $0.id == id })
        return keeper.view.table.rect(ofRow: index).minY - top
    }

    private func scroll(to y: CGFloat) {
        keeper.view.contentView.scroll(to: NSPoint(x: 0, y: y))
        keeper.view.reflectScrolledClipView(keeper.view.contentView)
    }

    @Test func itAsksForAFileOnceAndSaysWhenItsDrawn() async throws {
        let id = UUID()
        show(try shown(id, lines: [nil, nil]))
        await waitUntil { heard.needs.count == 2 }
        show(try shown(id, lines: [nil, nil]))
        #expect(heard.drawn == 0)
        show(try shown(id, lines: [200, nil]))
        await waitUntil { heard.drawn == 1 }
        show(try shown(id, lines: [200, 200]))
        await waitUntil { heard.sight?.heights["0"] ?? 0 > 300 }
        #expect(heard.needs == ["0", "1"] && heard.drawn == 1)
    }

    // The line you're reading stays put when the file above it loads.
    @Test func aFileThatLoadsAboveMovesNothing() throws {
        let id = UUID()
        show(try shown(id, lines: [nil, 200]))
        scroll(to: 900)
        let line = try #require(keeper.view.inSight().dropFirst(2).first?.row.id)
        let before = try place(line)
        show(try shown(id, lines: [150, 200]))
        #expect(abs(try place(line) - before) < 1)
    }

    @Test func aJumpMovesTheViewOnce() throws {
        let id = UUID()
        let files = try shown(id, lines: [200, 200])
        let jump = DiffJump(to: .file("1"), takesFocus: true)
        show(files, jump: jump)
        #expect(abs(try place("file:1")) < 1)
        #expect(window.firstResponder === keeper.view.table)
        scroll(to: 100)
        show(try shown(id, lines: [200, 201]), jump: jump)
        #expect(top == 100)
    }

    @Test func scrollingByHandSaysHowFar() async throws {
        show(try shown(UUID(), lines: [200]))
        scroll(to: 150)
        await waitUntil { heard.sight?.byHand == 150 }
    }

    // A box somebody types in keeps its view, and with it the focus and the text, whatever comes.
    @Test func aCardKeepsItsView() throws {
        let id = UUID()
        let card = CardPlace(
            id: "draft", path: "1", under: LinePlace(path: "1", side: .right, line: 3))
        show(try shown(id, lines: [nil, 200], cards: [card]))
        func view() throws -> NSView {
            let index = try #require(keeper.view.rows.firstIndex { $0.id == "card:draft" })
            return try #require(
                keeper.view.table.view(atColumn: 0, row: index, makeIfNecessary: true))
        }
        let before = try view()
        show(try shown(id, lines: [100, 200], cards: [card]))
        #expect(try view() === before)
        scroll(to: 5000)
        window.layoutIfNeeded()
        #expect(try view() === before)
    }

    @Test func theArrowsMoveTheCaret() async throws {
        show(
            try shown(UUID(), lines: [200]),
            jump: DiffJump(
                to: .lines(FindingPlace(path: "0", line: 5, side: .right)), takesFocus: true))
        let event = try #require(
            USKeyboard.keyEvent(
                down: true, id: "ArrowDown", mods: [], isRepeat: false, window: window))
        UITestApp.send(event, to: window)
        let six = LinePlace(path: "0", side: .right, line: 6)
        await waitUntil { heard.events.contains(.moved(caret: six, selection: [])) }
    }

    @Test func aSelectionIsOnePlaceForEachFile() {
        let lines = [
            LinePlace(path: "b", side: .right, line: 4), LinePlace(path: "a", side: .left, line: 2),
            LinePlace(path: "b", side: .left, line: 9), LinePlace(path: "b", side: .right, line: 6),
        ]
        #expect(
            DiffListKeeper.selection(lines) == [
                FindingPlace(path: "a", line: 2, side: .left),
                FindingPlace(path: "b", line: 6, side: .right, startLine: 4),
            ])
    }
}
