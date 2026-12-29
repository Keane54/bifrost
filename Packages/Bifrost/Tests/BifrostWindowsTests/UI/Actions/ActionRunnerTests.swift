// The action runner (docs/behaviour/actions.md, "The action runner"): it runs the plan of an
// action for the row of now, asks with the confirm dialog, runs the command and shows the result
// in the notice line or the error line. The session commands run on fake deps (ActionsHarness):
// no test runs a program, opens an app or signals a process.
import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

@Suite("the action runner", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct ActionRunnerTests {
    // A Stop of a parked row and a Delete of an external row that runs are off: the run plans
    // none, so nothing shows and no command runs.
    @Test func aDisabledActionDoesNothing() async throws {
        let h = try await ActionsHarness(active: [Entry.interactive(s3)], all: [Entry.stopped(s1)])
        h.runner.run(.stop, s1)
        h.runner.run(.delete, s3)
        h.runner.run(.takeControl, s1)
        #expect(h.runner.lastTask == nil)
        #expect(!h.dialogs.isOpen)
        #expect(h.runner.messages.notice == nil)
        #expect(h.runner.messages.error == nil)
        #expect(h.calls.all.isEmpty)
    }

    // A Delete runs the check for unmerged work first, with its notice. The confirmation then
    // has the text of the check: the work, a second click and Open worktree.
    @Test func deleteChecksFirstThenConfirmsWithTheCheck() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, cwd: wt)])
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.answerGit(worktreeGit)
        h.calls.holdGit(gate)
        h.runner.run(.delete, s1)
        await gate.waitUntilHolding()
        expectEqual(h.runner.messages.notice, ActionRunner.checkingNotice)
        #expect(!h.dialogs.isOpen)
        // The session runs an action from the start of the check.
        #expect(h.runner.context(s1).running)
        gate.openAll()
        let model = try await h.confirmation()
        #expect(h.runner.messages.notice == nil)
        let check = WorktreeCheck(
            branch: "worktree-w1", changedFiles: 1, unmergedCommits: 2, worktree: wt,
            head: headCommit)
        let row = try #require(h.row(s1))
        expectEqual(model.text, Confirm.text(.delete(.checked(check)), row))
        #expect(model.text.body.hasPrefix("2 commits that are not merged"))
        expectEqual(model.text.confirmAgain, "Delete anyway")
        #expect(model.showsOpenFolder)
        // Open worktree opens the worktree in Finder, and the dialog stays.
        model.openFolder()
        await waitUntil { !h.opener.calls.isEmpty }
        #expect(h.dialogs.isOpen)
        model.cancel()
        await h.settle()
        #expect(!h.runner.context(s1).running)
        #expect(h.calls.claudeRuns.isEmpty)
    }

    // The row can be a poll behind. So a Stop that wouldn't ask reads the list first, and a turn
    // that has just begun doesn't end without a question.
    @Test func aStopReadsTheListBeforeItStopsWithNoQuestion() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.deps.lists.active = [Entry.running(s1, status: .busy)]
        h.runner.run(.stop, s1)
        let model = try await h.confirmation()
        try expectEqual(model.text, Confirm.text(.stop, #require(h.row(s1))))
        #expect(h.calls.claudeRuns.isEmpty)
        model.cancel()
        await h.settle()
        #expect(h.calls.claudeRuns.isEmpty)
        #expect(h.runner.messages.error == nil)
    }

    // A session that goes while its check runs has nothing left to delete, so nothing asks.
    @Test func deleteAsksNothingOnceTheSessionIsGone() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, cwd: wt), Entry.running(s2)])
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.answerGit(worktreeGit)
        h.calls.holdGit(gate)
        h.runner.run(.delete, s1)
        await gate.waitUntilHolding()
        await h.deps.show([Entry.running(s2)]) { rows in !rows.contains { $0.sessionId == s1 } }
        gate.openAll()
        await h.settle()
        #expect(!h.dialogs.isOpen)
        #expect(h.runner.messages.error == nil)
        #expect(h.calls.claudeRuns.isEmpty)
    }

    // A confirmation cannot open while another dialog shows: the action does not run, and the
    // notice line says why.
    @Test func aSecondDialogGivesTheBusyNotice() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, status: .busy)])
        h.runner.run(.rename, s1)
        #expect(h.dialogs.isOpen)
        h.runner.run(.stop, s1)
        await h.settle()
        expectEqual(h.runner.messages.notice, ActionMessages.busyNotice)
        #expect(h.calls.claudeRuns.isEmpty)
        guard case .rename = h.dialogs.dialog else {
            Issue.record("The Rename dialog went.")
            return
        }
        // New session gives the same notice.
        h.runner.runGlobal(.newSession)
        guard case .rename = h.dialogs.dialog else {
            Issue.record("The New session dialog replaced the Rename dialog.")
            return
        }
    }

    @Test func theNoticeGoesAfter5s() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.runner.run(.rename, s1)
        h.runner.run(.rename, s1)
        expectEqual(h.runner.messages.notice, ActionMessages.busyNotice)
        let timer = try #require(h.runner.messages.noticeTimer)
        h.clock.advance(by: .milliseconds(4999))
        await Task.yield()
        expectEqual(h.runner.messages.notice, ActionMessages.busyNotice)
        h.clock.advance(by: .milliseconds(1))
        await h.finish(timer)
        #expect(h.runner.messages.notice == nil)
    }

    // While a Delete runs, its notice stays. A new notice waits, then shows after the end of the
    // Delete.
    @Test func aNoticeDuringADeleteWaitsForItsEnd() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s2)], all: [Entry.stopped(s1)])
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.hold(gate)
        h.runner.run(.delete, s1)
        let delete = try #require(h.runner.lastTask)
        try await h.confirmation().pressConfirm()
        await gate.waitUntilHolding()
        expectEqual(h.runner.messages.notice, ActionMessages.deletingNotice)
        h.runner.run(.rename, s2)
        h.runner.run(.rename, s2)
        expectEqual(h.runner.messages.notice, ActionMessages.deletingNotice)
        gate.openAll()
        await h.finish(delete)
        #expect(h.row(s1) == nil)
        expectEqual(h.runner.messages.notice, ActionMessages.busyNotice)
    }

    // Take control selects the row and opens its chat with the loader before the command. A
    // failure ends the loader, closes the chat and shows the reason.
    @Test func takeControlOpensTheChatWithTheLoaderAndClosesItAfterAFailure() async throws {
        let h = try await ActionsHarness(active: [Entry.interactive(s3)])
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.holdFolderReads(gate)
        h.runner.run(.takeControl, s3)
        try await h.confirmation().pressConfirm()
        await gate.waitUntilHolding()
        expectEqual(h.loaderSteps, ["start \(s3)"])
        #expect(h.chatOpen(s3))
        expectEqual(h.selection.selectedId, s3)
        gate.openAll()
        await h.settle()
        // The transcript folder of the test has no messages, so Take control stops there.
        expectEqual(h.loaderSteps, ["start \(s3)", "stop \(s3)"])
        #expect(!h.chatOpen(s3))
        expectEqual(h.runner.messages.error, ActionRefusal.noMessages.message)
        #expect(h.calls.signals.isEmpty)
    }

    // A /rename sent from the send box or the menu clears the local name: the Claude Code name
    // changes. It does not go into the recent slash commands.
    @Test func aRenameSendClearsTheLocalName() async throws {
        let h = try await ActionsHarness(
            store: RegistryStore(aliases: [s1: "mine"]), active: [Entry.running(s1)])
        expectEqual(h.row(s1)?.name, "mine")
        try await h.quietChat(s1, shortId: short1)
        let send = Task {
            do throws(ActionRefusal) {
                try await h.runner.send(s1, "/rename fresh")
            } catch {
                Issue.record("The send failed: \(error.message)")
            }
        }
        await h.drive(send)
        #expect(h.typed.contains("/rename fresh"))
        expectEqual(h.row(s1)?.name, "bifrost-test-s")
        #expect(h.runner.history.recentSlash.isEmpty)
    }

    // A slash command that the runner sends goes first in the recent slash commands of the
    // history in ui-state.json.
    @Test func aSlashSendGoesIntoTheHistory() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        try await h.quietChat(s1, shortId: short1)
        let send = Task {
            do throws(ActionRefusal) {
                try await h.runner.send(s1, "  /clear ")
            } catch {
                Issue.record("The send failed: \(error.message)")
            }
        }
        await h.drive(send)
        expectEqual(h.runner.history.recentSlash, ["/clear"])
        expectEqual(h.store.state.dialogHistory.recentSlash, ["/clear"])
        // A message is not a slash command.
        let message = Task {
            do throws(ActionRefusal) {
                try await h.runner.send(s1, "Reply with OK")
            } catch {
                Issue.record("The send failed: \(error.message)")
            }
        }
        await h.drive(message)
        expectEqual(h.runner.history.recentSlash, ["/clear"])
    }

    // A deferred claude rm can fail after the registry forgot the row of the Delete. The chat
    // then closes, as after a good Delete, and the error stays.
    @Test func aFailedDeleteClosesTheChatWhenTheRowWent() async throws {
        let store = RegistryStore(
            deferred: [DeferredDelete(sessionId: s2, shortId: short2, worktree: wt)],
            worktrees: [s1: wt])
        let h = try await ActionsHarness(store: store, all: [Entry.stopped(s1, cwd: repo)])
        h.calls.answerClaude { args in
            args == ["rm", short2.text]
                ? ExecResult(.exited(1), stderr: "boom") : ExecResult(.exited(0))
        }
        h.calls.answerGit(worktreeGit)
        h.layout.openChat(s1)
        h.selection.selectedId = s1
        h.runner.run(.delete, s1)
        // The worktree has unmerged work, so the dialog asks twice.
        let model = try await h.confirmation()
        #expect(model.text.confirmAgain != nil)
        model.pressConfirm()
        h.clock.advance(by: Confirm.againWait)
        model.pressConfirm()
        await h.settle()
        #expect(h.row(s1) == nil)
        #expect(h.runner.messages.error != nil)
        #expect(!h.chatOpen(s1))
        #expect(h.selection.selectedId == nil)
    }

    // While another view owns the window (Fixed), the row menu counts the chat that view shows
    // as the open one, not a frame of the hidden layout: there a chat with a hidden frame offers
    // Open, and the shown chat offers Close window.
    @Test func theOpenChatFollowsTheViewThatOwnsTheWindow() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1), Entry.running(s2)])
        h.layout.openChat(s1)
        #expect(h.runner.context(s1).chatOpen)
        #expect(!h.runner.context(s2).chatOpen)
        let router = FakeLayoutRouter(takes: false, shownChat: SessionID(s2))
        h.layout.router = router
        #expect(!h.runner.context(s1).chatOpen)
        #expect(h.runner.context(s2).chatOpen)
        h.layout.router = nil
        #expect(h.runner.context(s1).chatOpen)
    }

    // A failed Delete of a row that stays keeps the chat open.
    @Test func aFailedDeleteKeepsTheChatWhenTheRowStays() async throws {
        let h = try await ActionsHarness(all: [Entry.stopped(s1)])
        h.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "boom") }
        h.layout.openChat(s1)
        h.runner.run(.delete, s1)
        try await h.confirmation().pressConfirm()
        await h.settle()
        #expect(h.row(s1) != nil)
        expectEqual(h.runner.messages.error, ActionRefusal.claudeReported("boom").message)
        #expect(h.chatOpen(s1))
    }

    // A good Stop closes the chat window of its session and keeps the selection. The chat of
    // another session stays.
    @Test func aGoodStopClosesTheChatOfItsSessionOnly() async throws {
        let h = try await ActionsHarness(
            active: [Entry.running(s1), Entry.running(s2)], all: [Entry.stopped(s1)])
        h.layout.openChat(s1)
        h.layout.openChat(s2)
        h.selection.selectedId = s1
        h.runner.run(.stop, s1)
        let stop = try #require(h.runner.lastTask)
        await waitUntil { !h.calls.claudeRuns.isEmpty }
        #expect(h.chatOpen(s1))
        await h.deps.show([]) { $0.first?.state == .parked }
        await h.finish(stop)
        #expect(h.runner.messages.error == nil)
        #expect(!h.chatOpen(s1))
        #expect(h.chatOpen(s2))
        expectEqual(h.selection.selectedId, s1)
    }

    // A Stop that fails keeps the chat window open, with the error.
    @Test func aFailedStopKeepsTheChat() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "boom") }
        h.layout.openChat(s1)
        h.runner.run(.stop, s1)
        await h.settle()
        expectEqual(h.runner.messages.error, ActionRefusal.claudeReported("boom").message)
        #expect(h.chatOpen(s1))
    }

    // A session that ends by itself keeps its chat window, so the closing line stays readable.
    @Test func aSessionThatEndsByItselfKeepsItsChat() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)], all: [Entry.stopped(s1)])
        h.layout.openChat(s1)
        await h.deps.show([]) { $0.first?.state == .parked }
        #expect(h.chatOpen(s1))
    }

    // A refusal of Interrupt shows in the error line: a session with no process ID yet gets no
    // hidden attach.
    @Test func theInterruptRefusalShowsInTheErrorLine() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, pid: nil)])
        h.runner.run(.interrupt, s1)
        await h.drive(try #require(h.runner.lastTask))
        expectEqual(h.runner.messages.error, InputRefusal.noPid.message)
        #expect(h.typed.isEmpty)
        // An error stays until closeError.
        h.clock.advance(by: .seconds(60))
        await Task.yield()
        expectEqual(h.runner.messages.error, InputRefusal.noPid.message)
        h.runner.messages.closeError()
        #expect(h.runner.messages.error == nil)
    }

    // The runner links the Overviews: a right-click on a row shows the row menu of the model on
    // the Bifrost menu, and a double-click runs Open.
    @Test func theRowMenuOfTheOverviewComesFromTheModel() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: ManualClock(), now: { Date(timeIntervalSince1970: 0) })
        let driver = MenuDriver()
        let window = MenuDriver.window()
        defer {
            driver.menu.close()
            window.close()
        }
        let view = try #require(window.contentView)
        h.runner.attach(overviews, menu: driver.menu)
        let row = try #require(h.row(s1))
        overviews.showRowMenu(row, NSPoint(x: 40, y: 40), view)
        #expect(driver.menu.isOpen)
        try expectEqual(driver.root.list.state.rows, RowMenu.rows(row, runner: h.runner))
        let entries = RowMenuModel.entries(row, h.runner.context(s1))
        try expectEqual(driver.root.list.state.rows.count, entries.count)
        overviews.open(s1)
        #expect(h.chatOpen(s1))
    }

    // The answer is there to read in the terminal, so the box goes.
    @Test func openInTerminalIsALook() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, status: .busy)])
        // Ghostty opens a session through the clipboard, so this runs no program.
        h.values.apps = [
            InstalledApp(app: ProjectApp(id: .ghostty, label: "Ghostty"), path: "/G.app")
        ]
        let overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: ManualClock(), now: { Date(timeIntervalSince1970: 0) })
        h.runner.attach(overviews, menu: MenuDriver().menu)
        h.deps.lists.active = [Entry.running(s1)]
        await h.deps.poll()
        expectEqual(h.row(s1)?.alert.colour, .yellow)
        h.runner.run(.openInTerminal, s1)
        await h.settle()
        #expect(h.runner.messages.error == nil)
        expectEqual(h.row(s1)?.alert, SessionAlert.none)
        withExtendedLifetime(overviews) {}
    }

    // Run slash command with a command of the submenu plans a send, and the runner sends it with
    // its own send: the command reaches the session and the history.
    @Test func aSendPlanUsesTheSendOfTheRunner() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        try await h.quietChat(s1, shortId: short1)
        h.runner.run(.runSlash, s1, arg: .slash("/context"))
        let send = try #require(h.runner.lastTask)
        await h.drive(send)
        #expect(h.typed.contains("/context"))
        expectEqual(h.runner.history.recentSlash, ["/context"])
        #expect(h.runner.messages.error == nil)
    }

    // Nothing showed that Compact was on its way, and a second click ran it once more.
    @Test func aSecondClickOnCompactSendsNothing() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        try await h.quietChat(s1, shortId: short1)
        h.runner.run(.compact, s1)
        let send = try #require(h.runner.lastTask)
        expectEqual(h.runner.messages.notice, SendBoxModel.sendingLine)
        h.runner.run(.compact, s1)
        #expect(h.runner.lastTask == send)
        await h.drive(send)
        expectEqual(h.typed.components(separatedBy: "/compact").count, 2)
        #expect(h.runner.messages.notice == nil)
        // It's off its way, so a click runs it again.
        h.runner.run(.compact, s1)
        #expect(h.runner.lastTask != send)
        await h.drive(try #require(h.runner.lastTask))
        expectEqual(h.typed.components(separatedBy: "/compact").count, 3)
    }

    // A failure with nothing in view that has the error line opens Selected Item. An Overview has
    // the line, and in Fixed the sessions column does.
    @Test(arguments: [nil, "overview:1", "fixed"])
    func aFailureNeverStaysOutOfSight(shown: String?) async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, pid: nil)])
        h.layout.openChat(s1)
        let router = FakeLayoutRouter(takes: false, shownChat: SessionID(s1))
        if shown == "fixed" {
            h.layout.router = router
        } else if let shown {
            h.layout.apply(.open(panel(shown)))
        }
        h.runner.run(.compact, s1)
        await h.drive(try #require(h.runner.lastTask))
        #expect(h.runner.messages.error != nil)
        let opened = h.layout.layout.frame(of: .selectedItem) != nil
        expectEqual(opened, shown == nil)
    }

    // With an Overview on the screen a session opens in it, beside another there or in a panel of
    // its own.
    @Test func aSessionOpensInTheOverview() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1), Entry.running(s2)])
        #expect(!h.runner.context(s1).hasOverview)
        h.layout.apply(.open(.overview(1)))
        #expect(h.runner.context(s1).hasOverview)
        let chats = [s1, s2].compactMap { SessionID($0).map(PanelID.chat) }
        h.runner.run(.open, s1)
        h.runner.run(.openBeside, s2)
        let inside = try #require(h.layout.layout.inside[.overview(1)])
        expectEqual(inside.tabs, [chats[0]])
        expectEqual(inside.beside, [chats[1]])
        #expect(h.runner.context(s2).chatOpen)
        h.runner.run(.openPanel, s1)
        expectEqual(h.layout.layout.frame(of: chats[0])?.panels, [chats[0]])
        h.runner.run(.closeWindow, s2)
        #expect(!h.layout.layout.isOpen(chats[1]))
    }

    // The session went while its send failed, so only the name from before can say which it was.
    @Test func aFailedSendNamesASessionThatWent() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1), Entry.running(s2)])
        try h.runner.setAlias(s1, "fix-a")
        let gate = TestGate()
        defer { gate.openAll() }
        h.spawner.holdNext(gate)
        h.runner.run(.compact, s1)
        let send = try #require(h.runner.lastTask)
        await gate.waitUntilHolding()
        await h.deps.show([Entry.running(s2)]) { rows in !rows.contains { $0.sessionId == s1 } }
        gate.openAll()
        await h.drive(send)
        expectEqual(h.runner.messages.error?.hasPrefix("Message to fix-a: "), true)
    }

    // The text about unsent messages that couldn't be read stays under whatever fails after it.
    @Test func theLineAboutMissingTextsStaysUntilItIsClosed() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "unsent-text.json")
        try Data("no JSON".utf8).write(to: file)
        let h = try await ActionsHarness(
            active: [Entry.running(s1, pid: nil)], unsentFile: file)
        let missing = try #require(h.unsent.problem)
        expectEqual(h.runner.messages.error, missing)
        h.runner.messages.showError("Another one.", asked: nil)
        expectEqual(h.runner.messages.error, "\(missing)\nAnother one.")
        h.runner.messages.showError("A third.", asked: nil)
        expectEqual(h.runner.messages.error, "\(missing)\nA third.")
        h.runner.messages.closeError()
        #expect(h.runner.messages.error == nil)
    }

    // A slash command from the row menu fails with no Selected Item panel in front: the Overview
    // says so in its own error line, with a close button. With the panel in front, only the panel
    // says it.
    @Test func theOverviewSaysAFailureThatNoPanelShows() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, pid: nil)])
        try h.runner.setAlias(s1, "fix-a")
        let overviews = OverviewModel(
            store: h.store, sessions: h.list, selection: h.selection, layout: h.layout,
            clock: ManualClock(), now: { Date(timeIntervalSince1970: 0) })
        let driver = MenuDriver()
        let window = MenuDriver.window()
        defer {
            driver.menu.close()
            window.close()
        }
        h.runner.attach(overviews, menu: driver.menu)
        let panels = OverviewPanels(model: overviews, look: h.look, filter: { nil })
        h.layout.apply(.open(.overview(1)))
        let body = try #require(panels.body(for: .overview(1)) as? OverviewPanel)
        window.contentView?.addSubview(body)
        h.runner.run(.runSlash, s1, arg: .slash("/context"))
        await h.drive(try #require(h.runner.lastTask))
        await waitUntil { !body.errorLine.isHidden }
        let text = "Message to fix-a: \(InputRefusal.noPid.message)"
        expectEqual(body.errorLine.label.stringValue, text)
        #expect(!body.errorLine.closeButton.isHidden)
        h.layout.apply(.open(.selectedItem))
        await waitUntil { body.errorLine.isHidden }
        h.layout.apply(.close(.selectedItem))
        await waitUntil { !body.errorLine.isHidden }
        body.errorLine.closeButton.performClick(nil)
        await waitUntil { body.errorLine.isHidden }
        #expect(h.runner.messages.error == nil)
    }

    // Send message selects the row, opens the Selected Item panel and then focuses its send box
    // at once, each time. Run slash command asks for the "/" too.
    @Test func sendMessageFocusesTheSendBoxAfterTheOpen() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.runner.focusSendBox = { session, slash in
            expectEqual(h.selection.selectedId, session)
            #expect(h.layout.layout.frame(of: .selectedItem) != nil)
            h.record(SendBoxFocus(session: session, slash: slash))
        }
        h.runner.run(.sendMessage, s1)
        h.runner.run(.runSlash, s1)
        h.runner.run(.sendMessage, s1)
        expectEqual(
            h.sendBoxFocuses,
            [
                SendBoxFocus(session: s1, slash: false), SendBoxFocus(session: s1, slash: true),
                SendBoxFocus(session: s1, slash: false),
            ])
    }

    // The quit stops the runner: a run that did not end gets a cancel.
    @Test func stopCancelsTheRunsThatDidNotEnd() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let gate = TestGate()
        defer { gate.openAll() }
        h.spawner.holdNext(gate)
        h.runner.run(.runSlash, s1, arg: .slash("/context"))
        let send = try #require(h.runner.lastTask)
        await gate.waitUntilHolding()
        #expect(!send.isCancelled)
        h.runner.stop()
        #expect(send.isCancelled)
        gate.openAll()
        await h.drive(send)
    }

    // Set priority runs with the choice of the menu, on the registry.
    @Test func setPriorityRunsWithTheChoice() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.runner.run(.setPriority, s1, arg: .priority(.p2))
        await h.settle()
        expectEqual(h.row(s1)?.priority, .p2)
        h.runner.run(.setPriority, s1, arg: .priority(nil))
        await h.settle()
        #expect(h.row(s1)?.priority == nil)
    }

    // The running mark is on at the click, before the call starts, so a second click on Stop
    // plans nothing.
    @Test func aCallMarksTheSessionAtOnce() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1, status: .busy)])
        h.runner.run(.stop, s1)
        #expect(h.runner.context(s1).running)
        let first = try #require(h.runner.lastTask)
        h.runner.run(.stop, s1)
        expectEqual(h.runner.lastTask, first)
        try await h.confirmation().cancel()
        await h.finish(first)
        #expect(!h.runner.context(s1).running)
        #expect(h.runner.messages.notice == nil)
    }

    // A Delete in a folder that another session shares asks with the shared text and runs no
    // check. When the other session goes before the confirmation, the Delete would run claude rm,
    // so the runner runs the check and asks again with the work it finds.
    @Test func aSharedFolderThatIsNoLongerSharedAsksAgainWithTheCheck() async throws {
        let h = try await ActionsHarness(
            active: [Entry.running(s1, cwd: wt), Entry.interactive(s2, cwd: wt)])
        h.calls.answerGit(worktreeGit)
        #expect(h.runner.context(s1).folderShared)
        h.runner.run(.delete, s1)
        let shared = try await h.confirmation()
        #expect(shared.text.body.hasPrefix("The folder is kept, another session uses it."))
        #expect(h.calls.all.isEmpty)
        await h.deps.show([Entry.running(s1, cwd: wt)]) { $0.count == 1 }
        shared.pressConfirm()
        await waitUntil {
            if case .confirm(let next) = h.dialogs.dialog { next !== shared } else { false }
        }
        let checked = try await h.confirmation()
        let row = try #require(h.row(s1))
        let check = WorktreeCheck(
            branch: "worktree-w1", changedFiles: 1, unmergedCommits: 2, worktree: wt,
            head: headCommit)
        expectEqual(checked.text, Confirm.text(.delete(.checked(check)), row))
        checked.cancel()
        await h.settle()
        #expect(h.calls.claudeRuns.isEmpty)
        #expect(h.row(s1) != nil)
    }

    // A Delete says that the unsent message goes, and takes it only once the session is gone. A
    // session that goes from the list some other way keeps its message.
    @Test func aDeleteTakesTheUnsentMessage() async throws {
        let h = try await ActionsHarness(
            active: [Entry.running(s2), Entry.running(s3)], all: [Entry.stopped(s1)])
        for id in [s1, s2, s3] { h.unsent.setMessage(id, "for \(id)") }
        h.runner.run(.delete, s1)
        let asked = try await h.confirmation()
        #expect(asked.text.body.hasSuffix(ActionRunner.unsentGoes))
        asked.cancel()
        await h.settle()
        expectEqual(h.unsent.message(s1), "for \(s1)")
        h.runner.run(.delete, s1)
        try await h.confirmation().pressConfirm()
        await h.settle()
        #expect(h.row(s1) == nil)
        expectEqual(h.unsent.message(s1), "")
        await h.deps.show([Entry.running(s2)]) { rows in !rows.contains { $0.sessionId == s3 } }
        expectEqual(h.unsent.message(s2), "for \(s2)")
        expectEqual(h.unsent.message(s3), "for \(s3)")
    }

    // Unsent text that couldn't be read says so in the error line.
    @Test func unsentTextThatCouldntBeReadShowsInTheErrorLine() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = folder.url.appending(path: "unsent-text.json")
        try Data("{ no".utf8).write(to: file)
        let h = try await ActionsHarness(unsentFile: file)
        let problem = try #require(h.unsent.problem)
        expectEqual(h.runner.messages.error, problem)
        await h.unsent.saveNow()
    }

    // The confirmed Delete passes the counts and the HEAD commit that the dialog showed. When
    // the HEAD moves after the dialog, claude rm keeps the worktree and nothing is discarded.
    @Test func aConfirmedDeletePassesTheHeadOfTheDialog() async throws {
        let h = try await ActionsHarness(
            store: RegistryStore(worktrees: [s1: wt]), all: [Entry.stopped(s1, cwd: repo)])
        h.calls.answerGit(gitOfWorktree(changed: false))
        h.calls.answerClaude { _ in keptOutput(short1) }
        h.runner.run(.delete, s1)
        let model = try await h.confirmation()
        #expect(model.text.confirmAgain != nil)
        model.pressConfirm()
        h.clock.advance(by: Confirm.againWait)
        // A new commit after the dialog.
        h.calls.answerGit(gitOfWorktree(head: String(repeating: "c", count: 40), changed: false))
        model.pressConfirm()
        await h.settle()
        expectEqual(h.runner.messages.error, ActionRefusal.worktreeChanged.message)
        expectEqual(h.calls.claudeRuns, [["rm", short1.text]])
        #expect(h.row(s1) != nil)
    }

    // Take control that works restarts the chat, and the loader then waits for the first output.
    @Test func takeControlThatWorksFinishesTheLoader() async throws {
        let temp = try transcripts(s3)
        defer { temp.remove() }
        let h = try await ActionsHarness(active: [Entry.interactive(s3)], projects: temp.url)
        h.deps.inspector.identities = [
            5151: ProcessIdentity(
                command: "/Users/x/.local/bin/claude",
                started: ProcessStart(seconds: 100, microseconds: 5))
        ]
        h.calls.answerAlive { $0 == 6161 }
        h.runner.run(.takeControl, s3)
        try await h.confirmation().pressConfirm()
        // The terminal process ended, and the resume waits for its row.
        await h.clock.waitForSleepers(5)
        await h.deps.show([Entry.running(s3, pid: 6161)]) { rows in
            rows.contains { $0.sessionId == s3 && $0.kind == .owned }
        }
        await h.clock.waitForSleepers(5)
        h.clock.advance(by: SessionActions.resumeSettle)
        await h.settle()
        #expect(h.runner.messages.error == nil)
        expectEqual(h.loaderSteps, ["start \(s3)", "finish \(s3)"])
        #expect(h.chatOpen(s3))
        expectEqual(h.selection.selectedId, s3)
        expectEqual(h.calls.signals, [.signal(5151, SIGTERM)])
    }

    // Resume on a parked row opens its chat once the resumed row runs, as Open does, and Resume
    // all opens nothing (user decision, 2026-12-01).
    @Test func resumeOpensTheChatOnceTheRowRunsAndResumeAllDoesNot() async throws {
        let h = try await ActionsHarness(
            store: RegistryStore(lastActive: [s2]), all: [Entry.stopped(s1), Entry.stopped(s2)])
        h.runner.run(.resume, s1)
        await waitUntil { h.calls.claudeRuns.count == 1 }
        #expect(!h.chatOpen(s1))
        await h.deps.show([Entry.running(s1, pid: 6161)]) { rows in
            rows.contains { $0.sessionId == s1 && $0.kind == .owned && $0.pid == 6161 }
        }
        await h.settle()
        #expect(h.runner.messages.error == nil)
        #expect(h.chatOpen(s1))
        h.runner.runGlobal(.resumeAll)
        await waitUntil { h.calls.claudeRuns.count == 2 }
        await h.deps.show([Entry.running(s1, pid: 6161), Entry.running(s2, pid: 7171)]) { rows in
            rows.contains { $0.sessionId == s2 && $0.kind == .owned && $0.pid == 7171 }
        }
        await h.settle()
        expectEqual(h.runner.messages.notice, "Resumed 1 session.")
        expectEqual(h.calls.claudeRuns.last?.contains(s2), true)
        #expect(!h.chatOpen(s2))
    }

    // A Take control that the quit of the app cancels ends the loader and closes the chat.
    @Test func aCancelledTakeControlEndsTheLoaderAndClosesTheChat() async throws {
        let h = try await ActionsHarness(active: [Entry.interactive(s3)])
        let gate = TestGate()
        defer { gate.openAll() }
        h.calls.holdFolderReads(gate)
        h.runner.run(.takeControl, s3)
        try await h.confirmation().pressConfirm()
        await gate.waitUntilHolding()
        #expect(h.chatOpen(s3))
        h.actions.stop()
        gate.openAll()
        await h.settle()
        expectEqual(h.loaderSteps, ["start \(s3)", "stop \(s3)"])
        #expect(!h.chatOpen(s3))
        #expect(h.layout.layout.frame(of: .selectedItem) == nil)
        expectEqual(h.runner.messages.error, ActionRefusal.cancelled.message)
        #expect(h.calls.signals.isEmpty)
    }

    // MARK: - Rows that only an --all read lists

    // Resume of a new row of the --all list checks the active list first. While the check runs,
    // the notice line says "Checking sessions...". Then Resume decides on the real state: the
    // active list has the entry with no pid, so the session starts, and Resume refuses it.
    @Test func theNoticeLineShowsTheCheckOfAnUnconfirmedRow() async throws {
        let h = try await ActionsHarness(all: [Entry.stopped(s1)], confirmAll: false)
        expectEqual(h.row(s1)?.listing, .unconfirmed)
        h.deps.lists.holdActive()
        h.runner.run(.resume, s1)
        await waitUntil { h.deps.lists.heldReads == 1 }
        expectEqual(h.runner.messages.notice, "Checking sessions...")
        h.deps.lists.active = [Entry.running(s1, pid: nil, status: .unknown)]
        h.deps.lists.releaseActive()
        await h.settle()
        #expect(h.runner.messages.notice == nil)
        expectEqual(h.runner.messages.error, ActionRefusal.notParked.message)
        #expect(h.calls.claudeRuns.isEmpty)
    }

    // A Resume all whose check gives no list skips nothing in silence: the error line gives the
    // reason for the session, and the notice line shows no "Resumed 0 sessions.".
    @Test func aResumeAllWhoseCheckFailsGivesTheReasonAndNoCount() async throws {
        let h = try await ActionsHarness(
            store: RegistryStore(lastActive: [s1]), all: [Entry.stopped(s1)], confirmAll: false)
        h.deps.lists.activeFailure = .commandFailed(detail: "boom")
        h.runner.runGlobal(.resumeAll)
        await h.settle()
        #expect(h.runner.messages.notice == nil)
        expectEqual(
            h.runner.messages.error,
            "bifrost-test-s: Bifrost couldn't check that this session has stopped, "
                + "because Claude Code ran into a problem. Try again in a moment.")
        #expect(h.calls.claudeRuns.isEmpty)
    }

    // MARK: - Hand over

    // While a hand-over runs, the session counts as running, so Stop and a second Hand over are
    // off, and the notice line says that the note is on its way. A stop of the session ends the
    // hand-over with its reason, and the mark goes.
    @Test func aHandOverMarksTheSessionAsRunning() async throws {
        let projects = try transcripts(s1)
        defer { projects.remove() }
        let h = try await ActionsHarness(
            active: [Entry.running(s1)], projects: projects.url, handOver: true)
        try await h.quietChat(s1, shortId: short1)
        h.runner.run(.handOver, s1)
        #expect(h.runner.isRunning(s1))
        let ctx = h.runner.context(s1)
        expectEqual(ActionModel.state(.stop, h.row(s1), ctx), .off(ActionReasons.running))
        expectEqual(ActionModel.state(.handOver, h.row(s1), ctx), .off(ActionReasons.running))
        _ = try #require(await h.typedRequest())
        expectEqual(h.runner.messages.notice, "Writing the hand-over note...")
        await h.deps.show([]) { $0.isEmpty }
        await h.settle()
        #expect(!h.runner.isRunning(s1))
        expectEqual(h.runner.messages.error, HandOverFailure.stopped.message)
        #expect(h.runner.messages.notice == nil)
        #expect(h.calls.claudeRuns.isEmpty)
    }

    // After a good hand-over, the chat of the old session shows the new session, the new row is
    // selected, the old session parks, and the notice names the new session. Somebody who selected
    // another session meanwhile keeps that one.
    @Test(arguments: [false, true])
    func aGoodHandOverSelectsTheNewRow(wentElsewhere: Bool) async throws {
        let projects = try transcripts(s1)
        defer { projects.remove() }
        let h = try await ActionsHarness(
            active: [Entry.running(s1)], projects: projects.url, handOver: true)
        h.calls.answerClaude { args in
            args.first == "--bg" ? startedOutput : ExecResult(.exited(0))
        }
        try await h.quietChat(s1, shortId: short1)
        h.layout.openChat(s1)
        h.selection.selectedId = s1
        h.runner.run(.handOver, s1)
        let id = try #require(await h.typedRequest())
        if wentElsewhere { h.selection.selectedId = s2 }
        h.unsent.setMessage(s1, "not sent yet")
        let handle = try FileHandle(forWritingTo: projects.url.appending(path: "-p/\(s1).jsonl"))
        try handle.seekToEnd()
        let reply = HandOverLines.request(id) + HandOverLines.reply("n") + HandOverLines.turnEnd
        try handle.write(contentsOf: Data(reply.utf8))
        try handle.close()
        // The start waits for the row of the new session, and the Stop of the old session waits
        // for its park.
        await waitUntil { h.calls.claudeRuns.contains { $0.first == "--bg" } }
        let started = AgentEntry(
            sessionId: newId, cwd: "/p", isBackground: true, startedAt: 1,
            name: "bifrost-test-s (2)", status: .idle, pid: 5151, id: "4cb23c30")
        await h.deps.show([Entry.running(s1), started])
        await waitUntil {
            h.calls.claudeRuns.contains { $0 == ["stop", short1.text] }
        }
        await h.deps.show([started])
        await h.settle()
        expectEqual(h.selection.selectedId, wentElsewhere ? s2 : newId)
        #expect(h.chatOpen(newId))
        #expect(!h.chatOpen(s1))
        // The unsent message goes along, or the box of the new session would look empty.
        expectEqual(h.unsent.message(newId), "not sent yet")
        expectEqual(h.unsent.message(s1), "")
        expectEqual(h.runner.messages.notice, "Handed over to bifrost-test-s (2).")
        #expect(h.runner.messages.error == nil)
        #expect(!h.runner.isRunning(s1))
    }

    // The old session is busy again when the new session has started: the park check refuses,
    // so the old session keeps running and the error line says why. The new row is selected.
    @Test func aHandOverLeavesABusyOldSessionRunning() async throws {
        let projects = try transcripts(s1)
        defer { projects.remove() }
        let h = try await ActionsHarness(
            active: [Entry.running(s1)], projects: projects.url, handOver: true)
        h.calls.answerClaude { _ in startedOutput }
        try await h.quietChat(s1, shortId: short1)
        h.runner.run(.handOver, s1)
        let id = try #require(await h.typedRequest())
        let handle = try FileHandle(forWritingTo: projects.url.appending(path: "-p/\(s1).jsonl"))
        try handle.seekToEnd()
        let reply = HandOverLines.request(id) + HandOverLines.reply("n") + HandOverLines.turnEnd
        try handle.write(contentsOf: Data(reply.utf8))
        try handle.close()
        await waitUntil { h.calls.claudeRuns.contains { $0.first == "--bg" } }
        let started = AgentEntry(
            sessionId: newId, cwd: "/p", isBackground: true, startedAt: 1,
            name: "bifrost-test-s (2)", status: .idle, pid: 5151, id: "4cb23c30")
        await h.deps.show([Entry.running(s1, status: .busy), started])
        await h.settle()
        expectEqual(h.selection.selectedId, newId)
        expectEqual(h.runner.messages.error, ParkRefusal.busy.message)
        #expect(!h.calls.claudeRuns.contains { $0.first == "stop" })
        expectEqual(h.row(s1)?.state, .working)
        #expect(!h.runner.isRunning(s1))
    }

    // startAndOpen hands on the short id as soon as claude --bg gives it, waits for the new row
    // with its PID, then selects the row and opens its chat as a New session does, and gives the
    // row id. The New session history keeps nothing of it.
    @Test func startAndOpenSelectsAndOpensTheChat() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.calls.answerClaude { _ in startedOutput }
        let spec = try NewSessionSpec.check(
            cwd: "/p", name: "bifrost-test-n", model: .standard, permissionMode: nil,
            prompt: "Look into it", worktree: false
        ).get()
        let launched = Recorder<String>()
        let start = Task { try await h.runner.starter.startAndOpen(spec) { launched.record($0) } }
        await waitUntil { launched.values == ["4cb23c30"] }
        expectEqual(launched.values, ["4cb23c30"])
        #expect(h.selection.selectedId == nil)
        #expect(!h.chatOpen(newId))
        h.deps.lists.active = [Entry.running(s1), Entry.running(newId, pid: 5151)]
        await h.deps.poll()
        try await expectEqual(ended(start), newId)
        expectEqual(h.selection.selectedId, newId)
        #expect(h.chatOpen(newId))
        #expect(h.runner.history.recentDirs.isEmpty)
        #expect(h.runner.starter.starting.isEmpty)
    }

    // Text that can't be saved shows in the error line, until the user closes it or a save works.
    @Test func aFailedSaveOfTheUnsentTextShows() async throws {
        let h = try await ActionsHarness(active: [Entry.running(s1)])
        let file = h.folder.url.appending(path: "unsent-text.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        h.unsent.setMessage(s1, "one")
        await h.unsent.saveNow()
        #expect(h.runner.messages.error != nil)
        expectEqual(h.runner.messages.error, h.unsent.saveProblem)
        h.runner.messages.closeError()
        #expect(h.runner.messages.error == nil)
    }

    // A startAndOpen that fails once claude --bg has ended well, after the launch or with a short
    // id it couldn't read, may still bring a session up, so the error line says why the start
    // failed. One refused before the launch leaves the error line to whoever asked.
    @Test func aStartAndOpenThatFailsAfterItsLaunchShowsWhy() async throws {
        let spec = try NewSessionSpec.check(
            cwd: "/p", name: "bifrost-test-n", model: .standard, permissionMode: nil,
            prompt: "Look into it", worktree: false
        ).get()
        func attempt(_ h: ActionsHarness) async -> ActionRefusal? {
            let start = Task { () -> ActionRefusal? in
                do throws(ActionRefusal) {
                    _ = try await h.runner.starter.startAndOpen(spec)
                    return nil
                } catch {
                    return error
                }
            }
            let end = TaskEnd(start)
            // The wait for the row runs out on the manual clock.
            await waitUntil {
                if !end.ended { h.clock.advance(by: SessionActions.startTimeout) }
                return end.ended
            }
            return await ended(start)
        }

        let h = try await ActionsHarness(active: [Entry.running(s1)])
        h.calls.answerClaude { _ in startedOutput }
        let late = ActionRefusal.notStarted(shortId: "4cb23c30")
        await expectEqual(attempt(h), late)
        let lateText = SessionStarter.startFailedText(name: "bifrost-test-n", late)
        expectEqual(h.runner.messages.error, lateText)
        #expect(h.selection.selectedId == nil)
        #expect(!h.chatOpen(newId))

        let noId = try await ActionsHarness(active: [Entry.running(s1)])
        noId.calls.answerClaude { _ in ExecResult(.exited(0), stdout: "started\n") }
        await expectEqual(attempt(noId), .startGaveNoId)
        let noIdText = SessionStarter.startFailedText(name: "bifrost-test-n", .startGaveNoId)
        expectEqual(noId.runner.messages.error, noIdText)

        let refused = try await ActionsHarness(active: [Entry.running(s1)])
        refused.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "boom") }
        await expectEqual(attempt(refused), .claudeReported("boom"))
        #expect(refused.runner.messages.error == nil)
    }
}
