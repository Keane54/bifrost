// Selected Item (docs/behaviour/actions.md, "The Selected Item panel"): the content of the selected
// row as values, the actions of the controls, and the body with its host and its send box.
// SwiftUI takes no synthetic click in a window that is never ordered front, so the tests read the
// content and call the actions of the model.
import AppKit
import BifrostChat
import BifrostChatTestSupport
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostWindows

// An owned row that takes every action: idle, with a short ID, a PID and a project folder.
private func row(
    state: SessionState = .idle, change: (inout SessionRow) -> Void = { _ in }
) -> SessionRow {
    var row = SessionRow.test(
        sessionId: s1, shortId: short1, name: "fix-a", pid: 10, cwd: "/Users/me/code/app",
        state: state)
    change(&row)
    return row
}

private func details(
    _ row: SessionRow, status: StatusTexts = StatusTexts(lines: [], kind: nil),
    sharing: [String] = [], activity: ActivityPart = ActivityPart()
) -> SelectedItemDetails {
    .of(
        row,
        ActionContext(
            chatOpen: false, folderShared: false,
            apps: [ProjectApp(id: .finder, label: "Finder")], running: false, slashFavourites: [],
            slashRecent: []),
        status: status, now: now, key: { KeyHints.shown($0, in: .defaults) }, sharing: sharing,
        activity: activity)
}

private let now = 1_800_000_000_000

private func usage(_ percent: Double?) -> LiveUsage {
    LiveUsage(model: "claude-opus-4-1", contextPercent: percent, costUsd: 1.5)
}

// The panel on the harness, in a window that is never ordered front.
@MainActor
private final class PanelParts {
    let h: ActionsHarness
    let overviews: OverviewModel
    let part: SelectedItemPanels
    let window: NSWindow

    init(active: [AgentEntry] = [Entry.running(s1), Entry.running(s2)]) async throws {
        h = try await ActionsHarness(active: active)
        overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: h.clock, now: { Date(timeIntervalSince1970: 0) })
        part = SelectedItemPanels(runner: h.runner, overviews: overviews, look: h.look)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 370, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    var model: SelectedItemModel { part.model }

    // The body in the window, after its layout.
    func panel(height: CGFloat = 400) throws -> SelectedItemPanel {
        let body = try #require(part.body(for: .selectedItem) as? SelectedItemPanel)
        if window.contentView !== body {
            window.contentView = body
            body.frame = NSRect(x: 0, y: 0, width: 370, height: height)
        }
        body.layoutSubtreeIfNeeded()
        return body
    }

    func details() throws -> SelectedItemDetails {
        guard case .details(let details) = model.content else {
            Issue.record("No row shows.")
            throw HarnessError.noDialog
        }
        return details
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

@Suite("the Selected Item panel", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct SelectedItemTests {
    // Without the plugin only the word of the session list shows, with no time and nothing made up.
    @Test func withoutThePluginOnlyTheStateShows() {
        let plain = details(row())
        expectEqual(plain.name, "fix-a")
        expectEqual(plain.state, StateLine(words: ActivityWords.of(row(), now: now)))
        #expect(plain.card == nil && plain.response == nil && plain.context == nil)
        #expect(!plain.has(.response) && !plain.has(.activity) && plain.has(.info))
        expectEqual(details(row(state: .working)).state.words.text, "Working...")
    }

    // What runs can be cut and its time can't. Any other state has the age of the state.
    @Test func theStateLine() {
        let working = details(row(state: .working) { $0.activity = .testWorking(now: now) }).state
        expectEqual(working.tool, "npm test -- basket")
        expectEqual(working.toolTime?.text, "2 min")
        #expect(working.age == nil)
        let quiet = details(row(state: .working) { $0.activity = .testQuiet(now: now) }).state
        #expect(quiet.tool == nil)
        expectEqual(quiet.toolTime?.text, "last activity 34 min ago")
        let finished = details(row { $0.activity = .testFinished(now: now) }).state
        expectEqual(finished.age, "6 min")
    }

    // MARK: - The buttons

    @Test func theMainButtonIsWhatTheStateAsksFor() {
        func main(
            _ state: SessionState = .needsYou, _ activity: SessionActivity = SessionActivity(),
            _ change: (inout SessionRow) -> Void = { _ in }
        ) -> HeaderButton {
            details(
                row(state: state) {
                    $0.activity = activity
                    change(&$0)
                }
            ).main
        }
        expectEqual(main(.idle), HeaderButton(action: .open, title: "Open", key: "↵"))
        expectEqual(main(.needsYou, .testQuestion(now: now)).title, "Answer")
        // One in ordinary words is answered in the send box, so the button opens the session.
        let words = SessionActivity(
            state: .question, request: .questions([SessionQuestion("Shall I go on?")]))
        expectEqual(main(.needsYou, words).title, "Open")
        expectEqual(main(.needsYou, .testApproval(now: now)).title, "Open")
        let parked = main(.parked)
        expectEqual(parked.action, .resume)
        expectEqual(parked.title, "Resume")
        let external = main(.working) { $0.kind = .external }
        expectEqual(external.action, .openInTerminal)
        expectEqual(external.title, "Open in terminal")
    }

    // Interrupt is there while there's something to interrupt, and Hand over from 80 % on, after a
    // round to a whole percent.
    @Test func theButtonBesideIt() {
        func next(
            _ state: SessionState, _ percent: Double, _ activity: SessionActivity,
            _ change: (inout SessionRow) -> Void = { _ in }
        ) -> ActionID? {
            details(
                row(state: state) {
                    $0.usage = usage(percent)
                    $0.activity = activity
                    change(&$0)
                }
            ).next?.action
        }
        expectEqual(next(.working, 90, .testWorking(now: now)), .interrupt)
        expectEqual(next(.working, 10, .testAgents(now: now)), .interrupt)
        expectEqual(next(.idle, 79.5, .testFinished(now: now)), .handOver)
        #expect(next(.idle, 79.4, .testFinished(now: now)) == nil)
        // It can't be handed over while a prompt is open, so there's no button that does nothing.
        #expect(
            next(.needsYou, 90, .testApproval(now: now)) { $0.alert = .red(.prompt, since: now) }
                == nil)
        #expect(next(.working, 90, .testWorking(now: now)) { $0.kind = .external } == nil)
        #expect(next(.parked, 90, SessionActivity(state: .parked)) == nil)
    }

    // A button acts on the session it was drawn for, also when the selection has just moved on.
    @Test func aButtonRunsOnItsOwnSession() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        p.h.selection.selectedId = s1
        let drawn = try p.details()
        p.h.selection.selectedId = s2
        p.model.press(drawn.main, drawn.sessionId)
        #expect(p.h.chatOpen(s1) && !p.h.chatOpen(s2))
    }

    // MARK: - Dismissing and reading

    // The header has the one that fits, by the same rule as the Overview. Mark as unread is only in
    // the menu.
    @Test func theHeaderHasWhatCanBeDone() {
        func mark(_ activity: SessionActivity, change: (inout SessionRow) -> Void = { _ in })
            -> ActionID?
        {
            details(
                row(state: .needsYou) {
                    $0.activity = activity
                    change(&$0)
                }
            ).mark
        }
        expectEqual(mark(.testApproval(now: now)), .dismiss)
        expectEqual(mark(.testTwoQuestions(now: now)), .dismiss)
        expectEqual(mark(.testError(now: now)), .dismiss)
        expectEqual(mark(.testError(now: now)) { $0.isDismissed = true }, .restore)
        expectEqual(mark(.testFinished(now: now)), .markRead)
        let read = row {
            $0.activity = .testFinished(now: now)
            $0.readSince = now
        }
        expectEqual(read.attentionAction, .markUnread)
        #expect(details(read).mark == nil)
        #expect(details(row(state: .working)).mark == nil)
    }

    // It's done to the session it was drawn for, also when the selection has just moved on, and a
    // press that comes late does nothing to what came in since.
    @Test func aMarkIsForItsOwnSession() async throws {
        let entries = [s1, s2].map { id in
            Entry.running(id, status: .waiting, waitingFor: "permission prompt")
        }
        let p = try await PanelParts(active: entries)
        defer { p.close() }
        p.h.runner.attach(p.overviews, menu: MenuDriver().menu)
        p.h.selection.selectedId = s1
        let drawn = try p.details()
        expectEqual(drawn.mark, .dismiss)
        p.h.selection.selectedId = s2
        p.model.press(.dismiss, drawn.sessionId)
        #expect(p.h.row(s1)?.isDismissed == true && p.h.row(s2)?.isDismissed == false)
        expectEqual(p.h.selection.selectedId, s2)
        p.h.selection.selectedId = s1
        #expect(try p.details().isDismissed)
        expectEqual(try p.details().mark, .restore)
        // Marking as read hides no prompt.
        p.model.press(.markRead, s2)
        #expect(p.h.row(s2)?.asks == true && p.h.row(s2)?.isDismissed == false)
        p.model.press(.restore, s1)
        #expect(p.h.row(s1)?.isDismissed == false)
        #expect(p.model.markTip(.dismiss).hasPrefix("Dismiss"))
    }

    // MARK: - What the session waits for

    // The card shows a command only when it's the only one that waits. With several, or with
    // nothing known, there's no card, and the state and the send box say what to do.
    @Test func theCardShowsOnlyWhatIsKnown() {
        func card(_ activity: SessionActivity) -> PromptCard? {
            details(row(state: .needsYou) { $0.activity = activity }).card
        }
        expectEqual(
            card(.testApproval(now: now, agent: "Check the ledger")),
            .approval(
                label: "Command, from Check the ledger",
                text: "psql \"$LEDGER_URL\" -f migrations/0042_fix_rounding.sql"))
        #expect(card(.testSeveralApprovals(now: now)) == nil)
        #expect(card(.testUnknownApproval) == nil && card(.testUnknownQuestion) == nil)
        #expect(card(.testWorking(now: now)) == nil && card(.testFinished(now: now)) == nil)
        expectEqual(card(.testError(now: now)), .error("5-hour limit reached, resets at 16:20."))
        if case .questions(let questions)? = card(.testTwoQuestions(now: now)) {
            expectEqual(questions.count, 2)
        } else {
            Issue.record("The questions don't show.")
        }
    }

    // MARK: - The tabs

    // The chosen tab stays for every session that has something in it.
    @Test func theTabThatShows() {
        let plain = details(row { $0.activity = .testFinished(now: now) })
        expectEqual(plain.tab(.response), .response)
        expectEqual(plain.tab(.activity), .response)
        expectEqual(details(row()).tab(.response), .info)
        let busy = SessionActivity.testAgents(now: now)
        let part = ActivityPart(busy, now: now)
        expectEqual(details(row { $0.activity = busy }, activity: part).tab(.activity), .activity)
        var silent = busy
        silent.lastResponse = nil
        expectEqual(details(row { $0.activity = silent }, activity: part).tab(.response), .activity)
    }

    // The response of the turn before stays while a session works, with its own age.
    @Test func theAgeOfTheResponse() {
        var activity = SessionActivity.testFinished(now: now)
        activity.respondedAt = activity.since
        #expect(details(row { $0.activity = activity }).responseAge == nil)
        activity = .testWorking(now: now)
        activity.respondedAt = now - 37 * 60_000
        expectEqual(details(row(state: .working) { $0.activity = activity }).responseAge, "37 min")
    }

    // A response that comes in while somebody's reading waits for them. Another session never does.
    @Test func aNewResponseWaitsForTheReader() {
        let reader = ResponseReader()
        let one = ResponseText(text: "One.", at: 1, isCut: false)
        let two = ResponseText(text: "Two.", at: 2, isCut: false)
        func shows(_ text: ResponseText?, _ session: String = s1) -> ResponseText? {
            reader.response(text, of: session)
        }
        #expect(reader.take(one, of: s1))
        // Nobody scrolled, so the new one shows at once.
        #expect(reader.take(two, of: s1))
        reader.offset = 200
        let three = ResponseText(text: "Three.", at: 3, isCut: false)
        #expect(!reader.take(three, of: s1))
        expectEqual(shows(three), two)
        reader.showNewest(three)
        expectEqual(shows(three), three)
        // The answered question goes back into the same response, which only gets longer.
        let longer = ResponseText(text: "Three. Shall I?", at: 3, isCut: false)
        expectEqual(shows(longer), longer)
        expectEqual(shows(one, s2), one)
        #expect(reader.take(one, of: s2))
        // Text that's selected is being read as well.
        reader.offset = 0
        reader.hasSelection = { true }
        #expect(!reader.take(two, of: s2))
        expectEqual(shows(two, s2), one)
    }

    // The key opens the tab and goes into its list, and goes back to the last response again. A
    // session with no activity has nothing to open.
    @Test func theKeyOfTheActivity() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        let source = FakeRowSource()
        p.h.list.read(from: source)
        source.apply(rows: [row { $0.activity = .testAgents(now: now) }], error: nil)
        p.h.selection.selectedId = s1
        p.part.toggleActivity(s1)
        expectEqual(p.model.tab, .activity)
        let first = try p.details().activity
        p.model.stepAgent(by: 1)
        p.model.enterAgent()
        let second = try p.details().activity
        expectEqual(second.picked, first.agents[1].id)
        expectEqual(second.agents.filter(\.isOpen).map(\.id), [first.agents[1].id])
        p.model.enterAgent()
        #expect(try p.details().activity.agents.allSatisfy { !$0.isOpen })
        p.part.toggleActivity(s1)
        expectEqual(p.model.tab, .response)
        source.apply(rows: [row()], error: nil)
        p.part.toggleActivity(s1)
        expectEqual(p.model.tab, .response)
    }

    // MARK: - The context and the facts

    @Test func theContextHasTheColourOfItsBand() {
        expectEqual(SelectedItemDetails.bandColour(.low), ThemeTokens.ctxLow)
        expectEqual(SelectedItemDetails.bandColour(nil), ThemeTokens.textStrong)
        // 39.6 shows 40 %, so the bar has the mid band.
        let mid = details(row { $0.usage = usage(39.6) }).context
        expectEqual(mid, ContextBar(fill: 39.6, colour: ThemeTokens.ctxMid, text: "40%"))
        let high = details(row { $0.usage = usage(120) }).context
        expectEqual(high, ContextBar(fill: 100, colour: ThemeTokens.ctxHigh, text: "120%"))
        #expect(details(row { $0.usage = usage(nil) }).context == nil)
    }

    // An external session has a row for where it runs, and "-" stands for no value.
    @Test func theFactsOfASession() {
        let shown = details(
            row {
                $0.branch = "fix/a"
                $0.usage = usage(50)
                $0.priority = .p3
                $0.startedAt = 0
            }, sharing: ["fix-b", "docs"])
        expectEqual(
            shown.facts,
            [
                FactRow(label: "Project", value: "code/app", tip: "/Users/me/code/app"),
                FactRow(label: "Branch", value: "fix/a", warning: "Same folder as fix-b, docs"),
                FactRow(label: "Priority", value: "3", colour: ThemeTokens.priority(3)),
                FactRow(label: "Model", value: "Opus 4.1"),
                FactRow(label: "Cost", value: OverviewFormat.cost(1.5)),
                FactRow(label: "Started", value: "-"),
            ])
        let external = details(
            row {
                $0.kind = .external
                $0.terminalApp = "Ghostty"
            }
        ).facts
        #expect(external.contains { $0.label == "Kind" && $0.value == "External (Ghostty)" })
        expectEqual(details(row { $0.cwd = "" }).facts[0], FactRow(label: "Project", value: "-"))
    }

    @Test func theNameTooltipIsTheAliasTip() {
        let renamed = row {
            $0.name = "my name"
            $0.claudeName = "claude-name"
        }
        expectEqual(details(renamed).nameTip, aliasTip(renamed))
    }

    // MARK: - Errors and notices

    // An error shows in words, and a notice only in the tooltip of its icon, so nothing moves.
    @Test func anErrorShowsBeforeANotice() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        p.h.selection.selectedId = s1
        p.h.runner.messages.notify("Done.")
        try expectEqual(p.details().status, StatusMark(kind: .info, text: "Done."))
        let messages = p.h.runner.messages
        messages.sendFailed(messages.sendStarts(s2), .noMessages)
        try expectEqual(p.details().status?.kind, .error)
        p.model.closeErrors()
        try expectEqual(p.details().status?.kind, .info)
    }

    // With a selected row, the notice is in the info icon. With no selected row, it shows as a line
    // at the bottom.
    @Test func theSelectedRowShowsNoNoticeLine() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        p.h.runner.messages.notify("Done.")
        #expect(p.model.content == .none(notice: "Done.", error: nil))
        p.h.selection.selectedId = s1
        let shown = try p.details()
        expectEqual(shown.sessionId, s1)
        expectEqual(shown.status, StatusMark(kind: .info, text: "Done."))
        // A selected ID that is not in the rows is no selection.
        p.h.selection.selectedId = "9d9d9d9d-0000-4000-8000-000000000009"
        #expect(p.model.content == .none(notice: "Done.", error: nil))
    }

    // The close button of the error closes the error of the actions and the failed send.
    @Test func theCloseButtonClosesTheErrors() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        p.h.selection.selectedId = s1
        // The open of Open project fails.
        p.h.values.apps = [InstalledApp(app: ProjectApp(id: .zed, label: "Zed"), path: "/Z.app")]
        p.h.opener.failure = .unknownApp
        p.h.runner.run(.openProject, s1, arg: .app(.zed))
        await p.h.settle()
        p.model.sendBox.setDraft(s1, "/a\nb")
        await p.model.sendBox.submit(s1)
        let failed = try p.details()
        let texts = "\(ActionRefusal.unknownApp.message)\nA slash command has one line."
        expectEqual(failed.status, StatusMark(kind: .error, text: texts))
        p.model.closeErrors()
        #expect(p.h.runner.messages.error == nil)
        #expect(try p.details().status == nil)
    }

    // Two sends fail in two sessions while a third is selected. Both reasons show, each with the
    // name of its session, also with nothing selected. The session's own reason has no name while
    // it's the selected one, and the close button closes them all.
    @Test func aSendThatFailedElsewhereShowsWithItsSession() async throws {
        let p = try await PanelParts(
            active: [Entry.running(s1), Entry.running(s2), Entry.running(s3)])
        defer { p.close() }
        try p.h.runner.setAlias(s1, "fix-a")
        try p.h.runner.setAlias(s2, "fix-b")
        p.h.selection.selectedId = s3
        p.model.sendBox.setDraft(s1, "/a\nb")
        await p.model.sendBox.submit(s1)
        p.model.sendBox.setDraft(s2, String(repeating: "x", count: 20_001))
        await p.model.sendBox.submit(s2)
        let first = "Message to fix-a: \(InputRefusal.slashLines.message)"
        let second = "Message to fix-b: \(InputRefusal.tooLong.message)"
        try expectEqual(p.details().status, StatusMark(kind: .error, text: "\(first)\n\(second)"))
        p.h.selection.selectedId = nil
        #expect(p.model.content == .none(notice: nil, error: "\(first)\n\(second)"))
        p.h.selection.selectedId = s1
        try expectEqual(p.details().status?.text, "\(second)\n\(InputRefusal.slashLines.message)")
        // A change of one draft closes only its own reason.
        p.model.sendBox.setDraft(s2, "x")
        try expectEqual(p.details().status?.text, InputRefusal.slashLines.message)
        p.h.selection.selectedId = s3
        try expectEqual(p.details().status?.text, first)
        p.model.closeErrors()
        #expect(try p.details().status == nil)
        p.h.selection.selectedId = s1
        #expect(try p.details().status == nil)
    }

    // MARK: - The body

    // The host and each SwiftUI view in it refuse the first responder, so no button is in the Tab
    // loop of the window (the section "The UI" of the architecture design). Only the send box
    // takes the focus.
    @Test func theButtonsAreNotFocusable() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        p.h.selection.selectedId = s1
        p.h.runner.messages.notify("Done.")
        let panel = try p.panel(height: 700)
        await waitUntil {
            panel.layoutSubtreeIfNeeded()
            return panel.sendBox.window != nil
        }
        let host = panel.host
        #expect(!host.acceptsFirstResponder)
        #expect(!host.canBecomeKeyView)
        _ = p.window.makeFirstResponder(host)
        #expect(p.window.firstResponder !== host)
        var views: [NSView] = [host]
        var all: [NSView] = []
        while let view = views.popLast() {
            guard view !== panel.sendBox else { continue }
            all.append(view)
            views += view.subviews
        }
        #expect(all.count > 1)
        #expect(all.allSatisfy { !$0.acceptsFirstResponder && !$0.canBecomeKeyView })
        #expect(panel.sendBox.isDescendant(of: host))
    }

    // The send box is at the bottom, one line high, and goes with no selected row.
    @Test func theSendBoxShowsOnlyForASelectedRow() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        let panel = try p.panel()
        #expect(panel.sendBox.window == nil)
        p.h.selection.selectedId = s1
        let place = { panel.sendBox.convert(panel.sendBox.bounds, to: panel) }
        await waitUntil {
            panel.layoutSubtreeIfNeeded()
            return panel.sendBox.window != nil && Int(place().height.rounded()) == 32
        }
        expectEqual(Int(place().minX.rounded()), 14)
        expectEqual(Int(place().maxY.rounded()), 390)
        p.h.selection.selectedId = nil
        await waitUntil {
            panel.layoutSubtreeIfNeeded()
            return panel.sendBox.window == nil
        }
    }

    // In a low frame the content scrolls, and a focus of the send box scrolls it into view. In
    // a high frame the box shows with no scroll.
    @Test func aLowFrameScrollsToTheSendBox() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        let panel = try p.panel(height: 120)
        p.h.selection.selectedId = s1
        await waitUntil {
            panel.layoutSubtreeIfNeeded()
            return panel.sendBox.window != nil
        }
        let box = panel.sendBox
        // The place of the box in the panel: the panel shows the part inside its bounds.
        let shows = { panel.bounds.contains(box.convert(box.bounds, to: panel)) }
        #expect(!shows())
        p.h.runner.run(.runSlash, s1)
        #expect(box.hasFocus)
        await waitUntil {
            panel.layoutSubtreeIfNeeded()
            return shows()
        }
        _ = p.window.makeFirstResponder(nil)
        panel.frame = NSRect(x: 0, y: 0, width: 370, height: 600)
        await waitUntil {
            panel.layoutSubtreeIfNeeded()
            return shows()
        }
    }

    // Run slash command with no selected row selects the row and focuses its send box at once,
    // although the view showed no box before.
    @Test func runSlashWithNoSelectionFocusesTheSendBox() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        let panel = try p.panel()
        #expect(panel.sendBox.window == nil)
        p.h.runner.run(.runSlash, s1)
        #expect(panel.sendBox.window != nil)
        #expect(panel.sendBox.hasFocus)
        expectEqual(panel.sendBox.field.string, "/")
    }

    // The drafts live in the part: a new body after a release shows the draft of the old one.
    @Test func aDraftStaysAfterTheBodyIsReleased() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        p.h.selection.selectedId = s1
        let first = try p.panel()
        await waitUntil { first.sendBox.sessionId == s1 }
        first.sendBox.field.insertText("kept", replacementRange: NSRange(location: 0, length: 0))
        expectEqual(p.model.sendBox.draft(s1), "kept")
        p.window.contentView = nil
        p.part.releaseBody(for: .selectedItem)
        let second = try p.panel()
        #expect(second !== first)
        await waitUntil { second.sendBox.sessionId == s1 }
        expectEqual(second.sendBox.field.string, "kept")
    }

    // The part makes the body of the one panel selected-item, and the same body until the
    // release.
    @Test func thePartMakesTheBodyOfTheSelectedItem() async throws {
        let p = try await PanelParts()
        defer { p.close() }
        let body = try #require(p.part.body(for: .selectedItem))
        #expect(p.part.body(for: .selectedItem) === body)
        #expect(p.part.body(for: .overview(1)) == nil)
        p.part.releaseBody(for: .selectedItem)
        #expect(p.part.body(for: .selectedItem) !== body)
    }

    // With the chats, the runner gives the steps of the loader to them.
    @Test func theRunnerGivesTheLoaderStepsToTheChats() async throws {
        let chats = ChatTerminals(
            ptys: nil, sizes: SessionSizeReader(inspector: FakeProcessInspector()), rows: { [] },
            clock: ManualClock(), links: LinkOpener(apps: NoDefaultApps()) { _ in },
            pasteboard: .withUniqueName(), renderer: .metal)
        let h = try await ActionsHarness(chats: chats)
        h.runner.loader(s1, .start)
        #expect(chats.showsLoader(s1))
        h.runner.loader(s1, .stop)
        #expect(!chats.showsLoader(s1))
        h.runner.loader(s1, .start)
        // No chat window: a finish ends the loader.
        h.runner.loader(s1, .finish)
        #expect(!chats.showsLoader(s1))
    }
}
