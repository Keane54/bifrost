import AppKit
import BifrostChatTestSupport
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostLook
@testable import BifrostWindows

// The keys at the bottom of an Overview.
@Suite("key hint line", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct KeyHintLineTests {
    private static func rows(_ count: Int, now: Int) -> [SessionRow] {
        (1...count).map { overviewRow($0, "row \($0)", .testWorking(now: now)) }
    }

    private nonisolated static func id(_ number: Int) -> String { overviewRow(number).sessionId }

    private func parts(_ count: Int) async throws -> (OverviewParts, Int) {
        let now = TestWallClock().milliseconds
        return (try await OverviewParts(rows: Self.rows(count, now: now)), now)
    }

    // The key goes to the Overview in front, and the button to the one it's in.
    @Test func backToOverviewGoesToItsOwnRows() async throws {
        let (p, _) = try await parts(2)
        let other = panel("overview:2")
        p.layout.apply(.open(other))
        let body = try #require(p.panels.body(for: other) as? OverviewPanel)
        p.content.addSubview(body, positioned: .below, relativeTo: p.body)
        _ = p.window.makeFirstResponder(nil)
        await waitUntil {
            p.body.layoutSubtreeIfNeeded()
            return p.body.keyLine.shows(p.model)
        }
        let back = try #require(p.body.keyLine.buttons.first)
        expectEqual(back.face.hint.text, "Back to Overview")
        back.performClick(nil)
        #expect(p.window.firstResponder === p.rows)
        expectEqual(p.layout.layout.topFrame?.active, OverviewParts.panelID)
    }

    @Test func aNarrowLineKeepsTheHintsWithNoOtherButton() async throws {
        let (p, _) = try await parts(1)
        p.rows.focus()
        p.model.select(.row(Self.id(1)))
        await waitUntil { p.body.keyLine.shows(p.model) }
        expectEqual(p.body.keyLine.fitting(1000).map(\.text), ["Open", "Interrupt", "Message"])
        expectEqual(p.body.keyLine.fitting(130).map(\.text), ["Open"])
    }

    // Everything a key or a click at the bottom could change.
    private struct Outcome: Equatable {
        var spot: OverviewSpot?
        var selected: String?
        var calls: [String]
        var groups: [SessionGroup]
        var config: OverviewConfig
        var notice: String?
        var hasRowsFocus: Bool
    }

    // The outcome of pressing each hint's own key, or of clicking the hint.
    private func outcomes(_ subject: OverviewSpot?, click: Bool) async throws -> [Outcome] {
        let now = TestWallClock().milliseconds
        let rows = [
            overviewRow(1, "asks", .testQuestion(now: now)),
            overviewRow(2, "agents", .testAgents(now: now)),
            overviewRow(3, "broke", .testError(now: now)),
            overviewRow(4, "done", .testFinished(now: now)),
            overviewRow(5, "works", .testWorking(now: now)),
        ]
        var outcomes: [Outcome] = []
        var place = 0
        while true {
            let p = try await OverviewParts(rows: rows, size: NSSize(width: 1000, height: 600))
            let calls = OverviewSinks()
            p.model.showAgents = { calls.opened.append("agents " + $0) }
            p.model.openPulls = { calls.opened.append("pulls") }
            p.model.open = { calls.opened.append("open " + $0) }
            p.model.pulls = PullsWaiting(toReview: ["a"])
            p.rows.focus()
            if let subject { p.model.select(subject) }
            await p.settle()
            await waitUntil {
                p.body.layoutSubtreeIfNeeded()
                return p.body.keyLine.shows(p.model)
            }
            let buttons = p.body.keyLine.buttons
            guard place < buttons.count else { return outcomes }
            let button = buttons[place]
            guard case .slot(let slot) = button.face.hint.does else {
                Issue.record("\(button.face.hint.text) is no key.")
                return outcomes
            }
            if click {
                expectEqual(button.accessibilityRole(), .button)
                let middle = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
                let parent = try #require(button.superview)
                let above = try #require(parent.superview)
                #expect(parent.hitTest(above.convert(middle, from: button)) === button)
                #expect(!button.acceptsFirstResponder)
                button.performClick(nil)
            } else {
                p.commands.run(slot)
            }
            outcomes.append(
                Outcome(
                    spot: p.model.selectedSpot, selected: p.selection.selectedId,
                    calls: calls.opened,
                    groups: p.source.rows.map(\.group), config: p.config,
                    notice: p.model.noticeText,
                    hasRowsFocus: p.window.firstResponder === p.rows))
            place += 1
        }
    }

    @Test(
        arguments: [
            nil, .pulls, .row(id(1)), .row(id(2)), .row(id(3)), .row(id(4)), .row(id(5)),
            .group(.idle),
        ] as [OverviewSpot?])
    func aClickOnAHintDoesWhatItsKeyDoes(_ subject: OverviewSpot?) async throws {
        let clicked = try await outcomes(subject, click: true)
        let pressed = try await outcomes(subject, click: false)
        expectEqual(clicked, pressed)
        expectEqual(clicked.map(\.hasRowsFocus), clicked.map { _ in true })
    }
}

extension KeyHintLine {
    // It has the hints of now, after the change of the model got to it.
    fileprivate func shows(_ model: OverviewModel) -> Bool {
        let hints = KeyHints.hints(
            model.hintSubject(OverviewParts.panelID), hasNextAlert: model.hasOtherAlert,
            keys: model.keys, hasKeyboard: hasKeyboard)
        layoutSubtreeIfNeeded()
        return fitting(10_000) == hints
    }
}
