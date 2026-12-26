// The Fixed layout's chat header: the picked session's row with its subtitle and context use, its
// Open in terminal and Hand over buttons through the runner, and the right column's fold toggle.
import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// The dot of the Usage HUD that a test sets.
@MainActor
private final class UsageDot {
    var dot: SideBarDot?
}

// The header on the harness, with the Fixed layout's model on the harness's selection and store.
@MainActor
private final class Header {
    let h: ActionsHarness
    let fixed: FixedLayoutModel
    let model: FixedChatHeaderModel
    let credits = UsageDot()

    init(_ h: ActionsHarness) {
        self.h = h
        fixed = FixedLayoutModel(selection: h.selection, store: h.store)
        let runner = h.runner
        model = FixedChatHeaderModel(
            fixed: fixed, selection: h.selection, runner: { runner }, menu: { nil },
            usageDot: { [credits] in credits.dot }, look: h.look)
    }

    // A usage line of the mod for the session, as the registry gets it. Each line comes after
    // the one before, so the registry never drops it as old.
    private var lines = 0

    func usage(_ sessionId: String, model: String? = nil, percent: Double?) {
        lines += 1
        h.deps.registry.pushLive(
            .usage(
                sessionId: sessionId, at: 1_800_000_000_000 + lines,
                LiveUsage(model: model, contextPercent: percent)))
    }
}

// Ghostty opens a session through the clipboard, so Open in terminal runs no program.
private let ghostty = InstalledApp(
    app: ProjectApp(id: .ghostty, label: "Ghostty"), path: "/Applications/Ghostty.app")

@MainActor
@Suite("the Fixed layout's chat header", .serialized, .testTimeLimit, .tags(.window))
struct FixedChatHeaderModelTests {
    @Test func anOwnedRowHasOpenInTerminalAndHandOver() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.values.apps = [ghostty]
        let p = Header(h)
        #expect(p.model.row == nil)
        #expect(p.model.buttons.isEmpty)
        p.fixed.pick(s1)
        expectEqual(p.model.row?.sessionId, s1)
        let buttons = p.model.buttons
        expectEqual(buttons.map(\.action), [.openInTerminal, .handOver])
        expectEqual(buttons.map(\.label), ["Open in terminal", "Hand over"])
        expectEqual(buttons.map(\.tip), ["Open in terminal", "Hand over"])
        expectEqual(buttons.map(\.enabled), [true, true])
        expectEqual(buttons.map(\.warn), [false, false])
    }

    // With a tab in front of the chat the header keeps only the toggle, so the right column can
    // always come back, and the chat's tab brings the row back.
    @Test func aTabInFrontLeavesOnlyTheToggle() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.values.apps = [ghostty]
        let p = Header(h)
        p.fixed.pick(s1)
        expectEqual(p.model.row?.sessionId, s1)
        _ = p.fixed.route(.open(.dailyUpdate))
        #expect(p.model.row == nil)
        #expect(p.model.buttons.isEmpty)
        p.fixed.showFront(.chat)
        expectEqual(p.model.row?.sessionId, s1)
    }

    @Test func aClickRunsTheActionThroughTheRunner() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.values.apps = [ghostty]
        let p = Header(h)
        // With no pick there's no session to run it on.
        p.model.run(.openInTerminal)
        #expect(h.runner.lastTask == nil)
        p.fixed.pick(s1)
        p.model.run(.openInTerminal)
        await h.settle()
        expectEqual(h.clipboard.texts, [TerminalLauncher.attachCommand(short1)])
        #expect(h.runner.messages.error == nil)
    }

    // A second pick moves the header to that session, so a click acts on it and not the first.
    @Test func aNewPickMovesTheHeaderToItsSession() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1), Entry.running(s2)])
        h.values.apps = [ghostty]
        let p = Header(h)
        p.fixed.pick(s1)
        expectEqual(p.model.row?.sessionId, s1)
        p.fixed.pick(s2)
        expectEqual(p.model.row?.sessionId, s2)
        expectEqual(p.model.buttons.map(\.action), [.openInTerminal, .handOver])
        p.model.run(.openInTerminal)
        await h.settle()
        expectEqual(h.clipboard.texts, [TerminalLauncher.attachCommand(short2)])
    }

    // A parked session has no process to open or hand over, and each tip says why.
    @Test func aParkedRowHasHandOverOff() async throws {
        let h = try await ActionsHarness(all: [Entry.stopped(s1)])
        h.values.apps = [ghostty]
        let p = Header(h)
        p.fixed.pick(s1)
        let buttons = p.model.buttons
        expectEqual(buttons.map(\.action), [.openInTerminal, .handOver])
        expectEqual(buttons.map(\.enabled), [false, false])
        expectEqual(buttons[1].tip, "Hand over\n\(ActionReasons.parked)")
        expectEqual(buttons[1].hint, ActionReasons.parked)
    }

    // The bar and the text follow the shown percent, and from 80% Hand over takes the warning
    // colour.
    @Test func theContextShowsItsPercentAndBand() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let p = Header(h)
        p.fixed.pick(s1)
        #expect(p.model.context.map { $0.text } == nil)
        #expect(p.model.contextTip == nil)
        p.usage(s1, percent: 62.4)
        let context = try #require(p.model.context)
        expectEqual(context.text, "62%")
        expectEqual(context.fill, 62.4)
        expectEqual(context.band, .mid)
        expectEqual(p.model.contextTip, "Context 62%")
        expectEqual(p.model.buttons.first { $0.action == .handOver }?.warn, false)
        p.usage(s1, percent: 85)
        expectEqual(p.model.context?.band, .high)
        expectEqual(p.model.buttons.first { $0.action == .handOver }?.warn, true)
    }

    // A context value that isn't a number shows no bar and no tip, rather than a nonsense percent.
    @Test func aContextThatIsntANumberShowsNothing() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let p = Header(h)
        p.fixed.pick(s1)
        for percent in [Double.nan, .infinity, -.infinity] {
            p.usage(s1, percent: percent)
            #expect(h.row(s1)?.usage?.contextPercent != nil)
            #expect(p.model.context.map { $0.text } == nil)
            #expect(p.model.contextTip == nil)
        }
    }

    @Test func theSubtitleIsTheProjectAndTheModel() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, cwd: "/Users/me/code/app")])
        let p = Header(h)
        expectEqual(p.model.subtitle, "")
        p.fixed.pick(s1)
        expectEqual(p.model.subtitle, "code/app")
        p.usage(s1, model: "claude-opus-5-5", percent: 10)
        expectEqual(p.model.subtitle, "code/app · Opus 5.5")
    }

    // Until the first layout the width is 0, so the narrow window folds the column. The toggle
    // shows it again, and hiding it is the user's own fold, which is saved.
    @Test func theFoldTipFollowsTheColumn() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let p = Header(h)
        #expect(!p.model.rightShows)
        expectEqual(p.model.foldTip, FixedTexts.showRight)
        p.fixed.setWidth(1440)
        #expect(p.model.rightShows)
        expectEqual(p.model.foldTip, FixedTexts.hideRight)
        p.model.toggleRight()
        #expect(!p.model.rightShows)
        expectEqual(p.model.foldTip, FixedTexts.showRight)
        #expect(h.store.state.fixedRightFolded)
        p.model.toggleRight()
        expectEqual(p.model.foldTip, FixedTexts.hideRight)
        #expect(!h.store.state.fixedRightFolded)
    }

    // With BIFROST_PICTURES=1, the header with the dot on its toggle, for a person to look at in
    // .build/pictures.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func picture() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let p = Header(h)
        p.fixed.pick(s1)
        p.credits.dot = SideBarDot(
            text: SideBarView.usageAttention, colour: Look.needsYou)
        let host = FixedChatHeader.host(p.model)
        host.frame = NSRect(x: 0, y: 0, width: 480, height: FixedLayoutRules.chatHeaderHeight)
        host.layoutSubtreeIfNeeded()
        let image = try #require(
            Snapshot.image(of: host, background: NSColor(white: 0.05, alpha: 1)))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "fixed-header-usage-dot.png"))
    }

    // While the column hides the Usage HUD, the toggle has its dot and tip when credits were used.
    // An open column shows the HUD itself, so the dot goes, and with no credits used there's none.
    // The name of the button stays what it does.
    @Test func theFoldToggleHasTheUsageDotWhileTheColumnIsHidden() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let p = Header(h)
        p.fixed.setWidth(1440)
        p.model.toggleRight()
        #expect(!p.model.rightShows)
        #expect(p.model.usageDot == nil)
        expectEqual(p.model.foldTip, FixedTexts.showRight)
        let used = SideBarDot(text: SideBarView.usageAttention, colour: Look.needsYou)
        p.credits.dot = used
        expectEqual(p.model.usageDot, used)
        expectEqual(p.model.foldTip, "Usage HUD - extra credits used recently")
        expectEqual(p.model.foldLabel, FixedTexts.showRight)
        p.model.toggleRight()
        #expect(p.model.rightShows)
        #expect(p.model.usageDot == nil)
        expectEqual(p.model.foldTip, FixedTexts.hideRight)
        // A window that's too narrow hides the column by itself.
        p.fixed.setWidth(900)
        expectEqual(p.model.usageDot, used)
        p.credits.dot = nil
        #expect(p.model.usageDot == nil)
        expectEqual(p.model.foldTip, FixedTexts.showRight)
    }
}
