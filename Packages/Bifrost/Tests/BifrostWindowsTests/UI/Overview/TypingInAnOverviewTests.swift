import AppKit
import BifrostChatTestSupport
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// What somebody types in an Overview stays text while its session goes on by itself
// (docs/behaviour/actions.md, "The send box"): in a card, with tiles and with folder tabs, and in
// the details. The keys go through the window and the key filter of the app, so a letter that isn't
// text any more would run its shortcut: N opens the next alert, R renames and X interrupts.
@MainActor
private final class TypingParts {
    static let now = DetailsParts.now
    static let asks = overviewRow(1, "asks", .testUnknownQuestion)
    static let other = overviewRow(2, "other", .testApproval(now: now))
    static let goesOn = overviewRow(1, "asks", .testWorking(now: now))

    let p: DetailsParts
    let filter: WindowKeyFilter

    init(_ first: SessionRow = asks, style: OverviewStyle = .tiles) async throws {
        p = try await DetailsParts([first, Self.other])
        p.window.actsAsKey = true
        p.overviews.model.overviewLook = OverviewLook(style: style)
        p.overviews.card.frame = p.overview.bounds
        p.overview.addSubview(p.overviews.card)
        p.commands.runner = p.h.runner
        filter = WindowKeyFilter(
            window: p.window, commands: p.commands, selection: p.h.selection,
            keys: KeyMap([.dictation: .off]))
        p.overview.list.focus()
    }

    var id: String { Self.asks.sessionId }
    var model: OverviewModel { p.overviews.model }
    var draft: String { p.model.sendBox.draft(id) }
    var isInRows: Bool { p.window.firstResponder === p.overview.list }

    // The field of the card, or of the details.
    func box(in view: NSView) -> SendBoxView? {
        if let box = view as? SendBoxView { return box }
        return view.subviews.lazy.compactMap { self.box(in: $0) }.first
    }

    var inCard: SendBoxView? { box(in: p.overviews.card) }

    // The card with the keyboard in its field.
    func openCard() async throws -> SendBoxView {
        model.showCard(in: .overview(1))
        return try await focus { self.inCard }
    }

    func openDetails() async throws -> SendBoxView {
        await p.toggle()
        return try await focus { self.p.pane?.sendBox }
    }

    private func focus(_ find: () -> SendBoxView?) async throws -> SendBoxView {
        await waitUntil {
            self.p.overview.layoutSubtreeIfNeeded()
            return find()?.sessionId == self.id && find()?.window != nil
        }
        let box = try #require(find())
        #expect(p.window.makeFirstResponder(box.field))
        return box
    }

    func apply(_ rows: [SessionRow]) async throws {
        p.source.apply(rows: rows, error: nil)
        try await settle()
    }

    // The card, its content and the tiles each follow in a turn of their own.
    func settle() async throws {
        for _ in 0..<5 {
            p.overview.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func type(_ keys: String...) {
        for key in keys {
            for down in [true, false] {
                guard
                    let event = USKeyboard.keyEvent(
                        down: down, id: key, mods: [], isRepeat: false, window: p.window)
                else { continue }
                UITestApp.send(event, to: p.window)
            }
        }
    }

    // What the letters would have done as shortcuts on "asks", with "other" as the next alert.
    func expectNoShortcut(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!p.h.dialogs.isOpen, sourceLocation: sourceLocation)
        expectEqual(p.h.selection.selectedId, id, sourceLocation: sourceLocation)
        #expect(!p.h.chatOpen(id), sourceLocation: sourceLocation)
    }

    func close() {
        if case .rename(let model) = p.h.dialogs.dialog { model.cancel() }
        p.close()
    }
}

@Suite("typing in an Overview", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct TypingInAnOverviewTests {
    // With a letter in it, and with the field still empty.
    @Test(arguments: OverviewStyle.allCases, ["", "a"])
    func theCardStaysWhenTheSessionGoesOn(_ style: OverviewStyle, _ begun: String) async throws {
        let t = try await TypingParts(style: style)
        defer { t.close() }
        let box = try await t.openCard()
        if !begun.isEmpty { t.type(begun) }
        try await t.apply([TypingParts.goesOn, TypingParts.other])
        #expect(t.inCard === box && box.hasFocus)
        #expect(t.model.card != nil)
        t.type("r", "n", "x")
        expectEqual(t.draft, begun + "rnx")
        t.expectNoShortcut()
        // Esc gives the keyboard to the rows. The draft is still to be sent, so the card stays
        // until the next one.
        t.type("Escape")
        try await t.settle()
        #expect(t.isInRows && t.model.card != nil && t.inCard === box)
        t.type("Escape")
        try await t.settle()
        #expect(t.isInRows && t.model.card == nil)
        expectEqual(t.draft, begun + "rnx")
    }

    // Tiles become folder tabs, or the other way round, and the card goes along with its field.
    @Test(arguments: OverviewStyle.allCases)
    func theCardStaysWhenTheListChangesItsLook(_ style: OverviewStyle) async throws {
        let t = try await TypingParts(style: style)
        defer { t.close() }
        let box = try await t.openCard()
        t.type("a")
        t.model.overviewLook = OverviewLook(style: style == .tiles ? .tabs : .tiles)
        try await t.settle()
        #expect(t.inCard === box && box.hasFocus)
        t.type("r", "n", "x")
        expectEqual(t.draft, "arnx")
        t.expectNoShortcut()
    }

    // Somebody who hasn't typed anything lets it go with one Esc.
    @Test func anEmptyFieldKeepsTheCardOnlyWhileItHasTheKeyboard() async throws {
        let t = try await TypingParts()
        defer { t.close() }
        _ = try await t.openCard()
        try await t.apply([TypingParts.goesOn, TypingParts.other])
        #expect(t.model.card != nil)
        t.type("Escape")
        try await t.settle()
        #expect(t.isInRows && t.model.card == nil)
    }

    // The answer has gone, so the card is done as before and the rows have the keyboard.
    @Test func aSentAnswerClosesTheCard() async throws {
        let t = try await TypingParts()
        defer { t.close() }
        _ = try await t.openCard()
        try await t.p.h.quietChat(t.id, shortId: try #require(ShortID(t.id.prefix(8))))
        t.type("o", "k", "Enter")
        await t.p.h.drive(try #require(t.p.model.sendBox.lastSubmit))
        expectEqual(t.draft, "")
        #expect(t.model.card != nil)
        try await t.apply([TypingParts.goesOn, TypingParts.other])
        #expect(t.model.card == nil && t.isInRows)
    }

    // Selected Item keeps the keyboard in a box that's off, and so does the card.
    @Test func aCardThatCanNoLongerSendKeepsTheKeyboard() async throws {
        let t = try await TypingParts()
        defer { t.close() }
        let box = try await t.openCard()
        t.type("a")
        let entry = Entry.running(t.id)
        t.p.h.deps.lists.active = [Entry.running(TypingParts.other.sessionId)]
        t.p.h.deps.lists.all = [Entry.stopped(entry.sessionId)]
        await t.p.h.deps.poll()
        await waitUntil { !t.p.model.sendBox.state(t.id).enabled }
        try await t.apply([overviewRow(1, "asks", .testListOnly), TypingParts.other])
        #expect(t.inCard === box && t.model.card != nil)
        t.type("r", "n", "x")
        t.expectNoShortcut()
        expectEqual(t.draft, "a")
    }

    // The session has ended, so there's nothing to answer. The letters that still come do nothing,
    // and after Esc they're shortcuts again.
    @Test(arguments: OverviewStyle.allCases)
    func aCardThatGoesLeavesNoShortcuts(_ style: OverviewStyle) async throws {
        let t = try await TypingParts(style: style)
        defer { t.close() }
        _ = try await t.openCard()
        t.type("a")
        try await t.apply([TypingParts.other])
        #expect(t.model.card == nil)
        t.type("r", "n", " ", "x")
        try await t.settle()
        t.expectNoShortcut()
        #expect(t.model.card == nil)
        t.type("Escape", "n")
        expectEqual(t.p.h.selection.selectedId, TypingParts.other.sessionId)
    }

    // A draft from somewhere else is no reason for a field in a card that never had one.
    @Test func anApprovalWithAnOldDraftClosesWhenItsDone() async throws {
        let t = try await TypingParts(overviewRow(1, "asks", .testApproval(now: TypingParts.now)))
        defer { t.close() }
        t.p.model.sendBox.setDraft(t.id, "later")
        t.model.showCard(in: .overview(1))
        try await t.settle()
        #expect(t.model.card != nil && t.inCard == nil)
        try await t.apply([TypingParts.goesOn, TypingParts.other])
        #expect(t.model.card == nil)
    }

    // Somebody goes on in the details then, so the card isn't in the way there.
    @Test func aCardGoesWhenTheKeyboardGoesToTheDetails() async throws {
        let t = try await TypingParts(overviewRow(1, "asks", .testAgents(now: TypingParts.now)))
        defer { t.close() }
        _ = try await t.openDetails()
        for go in [
            { t.p.h.runner.run(.sendMessage, t.id) }, { t.p.commands.run(.showAgents) },
        ] {
            t.p.overview.list.focus()
            t.model.showCard(in: .overview(1))
            try await t.settle()
            #expect(t.model.card != nil)
            go()
            #expect(t.model.card == nil && !t.isInRows)
        }
    }

    // In the details the box is there for every session, so only the end of this one takes it
    // away, or a switch to folder tabs, which have no details.
    @Test(arguments: [false, true])
    func theDetailsLeaveNoShortcutsEither(isSwitch: Bool) async throws {
        let t = try await TypingParts()
        defer { t.close() }
        let box = try await t.openDetails()
        t.type("a")
        try await t.apply([TypingParts.goesOn, TypingParts.other])
        #expect(box.hasFocus)
        if isSwitch {
            t.model.overviewLook = OverviewLook(style: .tabs)
            try await t.settle()
        } else {
            try await t.apply([TypingParts.other])
        }
        #expect(!box.hasFocus)
        t.type("r", "n", " ", "x")
        try await t.settle()
        t.expectNoShortcut()
        #expect(t.model.card == nil)
        expectEqual(t.draft, "a")
        t.type("Escape", "n")
        expectEqual(t.p.h.selection.selectedId, TypingParts.other.sessionId)
    }
}
