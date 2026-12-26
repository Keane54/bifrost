// The Show Info panel (docs/behaviour/panels.md, "Show Info"): the sections of the row, the PR
// line from the PR lookup, the texts with no row, the live hint, Copy session ID, the click on
// the PR, the error line and the time. The tests give a fake gh runner, a fake opener and a fake
// clipboard, so no test runs gh, opens a browser or writes the real clipboard.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostWindows

private let rowId = "0f8fad5b-d9cb-469f-a165-70867728950e"
private let conversationId = "1db82d17-d5fd-4e53-a042-7dd67ea654d8"
private let okJSON =
    #"{"number":12,"title":"Fix","url":"https://github.com/o/r/pull/12","state":"OPEN"}"#
private let panelID = PanelID.showInfo("0f8fad5b-d9cb-469f-a165-70867728950e")

private func row(branch: String? = "fix-a", live: Bool = true) -> SessionRow {
    var row = SessionRow.test(sessionId: rowId, name: "fix-a", kind: .external, cwd: "/p")
    row.branch = branch
    row.live = live
    if live { row.usage = LiveUsage(model: "claude-opus-5-5") }
    return row
}

// The wall time of the panel, which a test moves.
@MainActor
private final class WallClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
private struct Parts {
    let source = FakeRowSource()
    let runner: FakeRunner
    let opener = FakeOpener()
    let clipboard = FakeClipboard()
    let clock = ManualClock()
    let lookupClock = ManualClock()
    let wall = WallClock()
    let panels: ShowInfoPanels

    init(_ results: @escaping @Sendable (Command) -> ExecResult = { _ in
        ExecResult(.exited(0), stdout: okJSON)
    }) {
        UITestApp.prepare()
        let runner = FakeRunner(results)
        self.runner = runner
        let lookup = PRLookup(
            runner: runner, environment: [:], skipRoots: [], clock: lookupClock,
            fileKind: { _ in .dir })
        let list = SessionListModel.reading(source)
        let actions = AppActions(
            rows: { list.rows }, apps: { [] }, opener: opener, clipboard: clipboard)
        let wall = wall
        panels = ShowInfoPanels(
            list: list, lookup: { lookup }, actions: actions, look: PanelLook(), clock: clock,
            now: { wall.date }, zone: .gmt)
    }

    // The model of the body of the panel.
    func model(_ panel: PanelID = panelID) throws -> ShowInfoPanelModel {
        let host = try #require(panels.body(for: panel) as? ShowInfoHost)
        return host.rootView.model
    }
}

@MainActor
private func sections(_ model: ShowInfoPanelModel) -> [InfoSection] {
    if case .info(let sections, _) = model.content { return sections }
    return []
}

@MainActor
private func prLine(_ model: ShowInfoPanelModel) -> String? {
    sections(model).first { $0.title == "Git" }?.items.first { $0.label == "PR" }?.value
}

@MainActor
@Suite("Show Info panel", .serialized, .testTimeLimit, .tags(.window))
struct ShowInfoPanelTests {
    @Test func thePanelShowsTheSevenSections() async throws {
        let p = Parts()
        p.source.apply(rows: [row()], error: nil)
        let model = try p.model()
        expectEqual(
            sections(model).map(\.title),
            [
                "Session", "Files", "Git", "Model", "Time", "Cost and context",
                "Limits and version",
            ])
        expectEqual(prLine(model), "Loading...")
        await waitUntil { model.pr != nil }
        expectEqual(prLine(model), "#12 Fix (open)")
        expectEqual(p.runner.commands.map(\.directory), ["/p"])
    }

    @Test func aRowWithNoLiveDataShowsTheHint() throws {
        let p = Parts()
        p.source.apply(rows: [row(live: false)], error: nil)
        let model = try p.model()
        guard case .info(_, let hint) = model.content else {
            Issue.record("no sections")
            return
        }
        #expect(hint)
        p.source.apply(rows: [row()], error: nil)
        guard case .info(_, let liveHint) = model.content else {
            Issue.record("no sections")
            return
        }
        #expect(!liveHint)
    }

    @Test func thePanelWaitsForTheListThenSaysWhenTheRowIsGone() throws {
        let p = Parts()
        let model = try p.model()
        expectEqual(model.content, .waiting)
        expectEqual(model.content.text, "Waiting for the session list...")
        p.source.apply(rows: [], error: nil)
        expectEqual(model.content, .gone)
        expectEqual(model.content.text, "This session isn't in the list any more.")
    }

    // A new folder or branch needs a new answer. A row that changes only its state does not:
    // its PR line never goes back to "Loading...". The follow of the panel runs on the main
    // actor, so the yields let it see the state change before the branch changes.
    @Test func aNewBranchAsksForThePRAgain() async throws {
        let p = Parts { command in
            ExecResult(
                .exited(1), stderr: command.directory == "/p" ? "no pull requests found" : "x")
        }
        p.source.apply(rows: [row()], error: nil)
        let model = try p.model()
        await waitUntil { model.pr == PRInfo.none }
        let values = Recorder<PRInfo?>(following: Observations { model.pr })
        defer { values.stop() }
        await waitUntil { values.values == [PRInfo.none] }
        var working = row()
        working.state = .working
        p.source.apply(rows: [working], error: nil)
        for _ in 0..<5 { await Task.yield() }
        expectEqual(model.pr, PRInfo.none)
        #expect(!values.values.contains(nil))
        expectEqual(p.runner.commands.count, 1)
        p.source.apply(rows: [row(branch: "fix-b")], error: nil)
        await waitUntil { p.runner.commands.count == 2 }
        await waitUntil { model.pr == PRInfo.none && values.values.last == PRInfo.none }
        // Only the new branch made the line "Loading..." again.
        #expect(values.values.filter { $0 == nil }.count <= 1)
        expectEqual(p.runner.commands.count, 2)
    }

    @Test func copySessionIdCopiesTheIdThatResumesTheSession() throws {
        let p = Parts()
        var external = row()
        external.currentId = conversationId
        p.source.apply(rows: [external], error: nil)
        let model = try p.model()
        model.copySessionId()
        expectEqual(p.clipboard.texts, [conversationId])
        #expect(model.error == nil)
    }

    // A background job whose resume ID is not known yet copies nothing. The reason stays in the
    // error line until the user closes it.
    @Test func aCopyThatFailsShowsItsReasonUntilTheClose() throws {
        let p = Parts()
        var job = row()
        job.kind = .owned
        job.currentId = conversationId
        p.source.apply(rows: [job], error: nil)
        let model = try p.model()
        model.copySessionId()
        #expect(p.clipboard.texts.isEmpty)
        expectEqual(model.error, ActionRefusal.noResumeId.message)
        expectEqual(model.error?.hasPrefix("Bifrost doesn't know which ID resumes"), true)
        model.closeError()
        #expect(model.error == nil)
    }

    @Test func aClickOnThePROpensItInTheBrowser() async throws {
        let p = Parts()
        p.source.apply(rows: [row()], error: nil)
        let model = try p.model()
        await waitUntil { model.pr != nil }
        await model.openPR()
        expectEqual(p.opener.calls, [.browse("https://github.com/o/r/pull/12")])
        #expect(model.error == nil)
    }

    @Test func aFailedOpenOfThePRShowsItsReason() async throws {
        let p = Parts()
        p.opener.failure = .openFailed("No browser is set.")
        p.source.apply(rows: [row()], error: nil)
        let model = try p.model()
        await model.openPR()
        expectEqual(model.error, "No browser is set.")
    }

    // The duration moves while the panel shows: the time of the panel moves each second.
    @Test func theTimeMovesEachSecond() async throws {
        let p = Parts()
        p.source.apply(rows: [row()], error: nil)
        let model = try p.model()
        let start = model.now
        await p.clock.waitForSleepers(1)
        p.wall.date += 61
        p.clock.advance(by: .seconds(1))
        await waitUntil { model.now == start + 61_000 }
    }

    @Test func eachPanelHasOneHostThatTakesNoFocus() throws {
        let p = Parts()
        let host = try #require(p.panels.body(for: panelID))
        #expect(p.panels.body(for: panelID) === host)
        #expect(p.panels.body(for: .settings) == nil)
        #expect(!host.acceptsFirstResponder)
        #expect(!host.canBecomeKeyView)
        let other = PanelID.showInfo("1db82d17-d5fd-4e53-a042-7dd67ea654d8")
        try expectEqual(p.model(other).session.text, conversationId)
        // A release ends the work of the body, and a later open makes a new body.
        p.panels.releaseBody(for: panelID)
        #expect(p.panels.body(for: panelID) !== host)
    }

    // The body in a window that is never ordered front. The Copy session ID button and the close
    // button of the error line each have their Bifrost tooltip.
    @Test func theBodyShowsTheButtonsWithTheirTooltips() async throws {
        let p = Parts()
        var job = row()
        job.kind = .owned
        p.source.apply(rows: [job], error: nil)
        let host = try #require(p.panels.body(for: panelID) as? ShowInfoHost)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 560), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        expectEqual(tips(in: host), ["Copy session ID"])
        host.rootView.model.copySessionId()
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return tips(in: host) == ["Copy session ID", "Close"]
        }
    }

    // A pull request can open or merge while the panel is open, so the line doesn't keep its first
    // answer, and it shows that one until the new one is there.
    @Test func thePanelAsksForThePRAgain() async throws {
        let merges = Recorder<Bool>()
        let p = Parts { _ in
            let state = merges.values.isEmpty ? "OPEN" : "MERGED"
            return ExecResult(
                .exited(0), stdout: okJSON.replacingOccurrences(of: "OPEN", with: state))
        }
        p.source.apply(rows: [row()], error: nil)
        let model = try p.model()
        await waitUntil { model.pr != nil }
        merges.record(true)
        func tick() async {
            await p.clock.waitForSleepers(1)
            p.wall.date += 30
            let next = p.wall.date.millisecondsSince1970
            p.clock.advance(by: PRLookup.failCache)
            await waitUntil { model.now == next }
            await model.asking?.value
        }
        // Within the time of the lookup's cache gh doesn't run again.
        await tick()
        expectEqual(prLine(model), "#12 Fix (open)")
        p.lookupClock.advance(by: PRLookup.goodCache)
        await tick()
        expectEqual(prLine(model), "#12 Fix (merged)")
    }

    // Nobody sees the panel of a minimised frame or of a covered window, so it doesn't tick, and
    // its time is right at once when it comes back.
    @Test func thePanelRestsWhileNobodySeesIt() async throws {
        let p = Parts()
        p.source.apply(rows: [row()], error: nil)
        let model = try p.model()
        let host = try #require(p.panels.body(for: panelID))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let frame = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        window.contentView = frame
        frame.addSubview(host)
        await p.clock.waitForSleepers(exactly: 1)
        let start = model.now
        frame.isHidden = true
        await p.clock.waitUntilNoSleepers()
        p.wall.date += 61
        frame.isHidden = false
        expectEqual(model.now, start + 61_000)
        await p.clock.waitForSleepers(exactly: 1)
        // This window is never on the screen, so AppKit's notice says that it's covered.
        NotificationCenter.default.post(
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        await p.clock.waitUntilNoSleepers()
    }

    @Test func aReleasedPanelStopsItsTimer() async throws {
        let p = Parts()
        p.source.apply(rows: [row()], error: nil)
        _ = try p.model()
        await p.clock.waitForSleepers(1)
        p.panels.releaseBody(for: panelID)
        await p.clock.waitUntilNoSleepers()
    }
}

// The texts of the tooltip anchors below the view, from the top to the bottom.
@MainActor
private func tips(in view: NSView) -> [String] {
    var all: [TipAnchorView] = []
    var next: [NSView] = [view]
    while let view = next.popLast() {
        if let tip = view as? TipAnchorView { all.append(tip) }
        next += view.subviews
    }
    return all.sorted {
        $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY
    }.map(\.text)
}
