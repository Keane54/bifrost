// New session in a folder that Claude Code doesn't trust (docs/behaviour/actions.md, "New
// session"): the refusal of claude --bg opens the trust panel, and the same start runs once more
// when the panel is done. The fake claude refuses with the words of 2.1.356 until the .claude.json
// of the test home has the folder, as the real one does. The trust runs go to the fake spawner.
import AppKit
import BifrostChat
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// The harness with the trust panel of the shell, whose body lives while the layout holds it.
@MainActor
private final class TrustSetup {
    let h: ActionsHarness
    let trust: TrustPanels
    let fixed: FixedLayoutModel
    // Each open of the trust panel.
    let opened = Recorder<PanelID>()
    let home: URL
    let project: String

    init(inFixed: Bool = false) async throws {
        h = try await ActionsHarness()
        fixed = FixedLayoutModel(selection: h.selection, store: h.store)
        if inFixed { h.layout.router = fixed }
        home = URL(filePath: h.folder.realPath + "/home", directoryHint: .isDirectory)
        project = h.folder.realPath + "/project"
        for path in [h.folder.realPath + "/home", project] {
            try FileManager.default.createDirectory(
                atPath: path, withIntermediateDirectories: true)
        }
        let links = TrustPanelLinks()
        trust = TrustPanels(links: links, look: h.look, clock: ManualClock())
        trust.newSession = StartTrust(ptys: h.ptys, home: home)
        let (layout, opened) = (h.layout, opened)
        links.openPanel = { [weak trust] panel, asked in
            opened.record(panel)
            trust?.keyboard.open(panel, in: layout, since: asked)
            _ = trust?.body(for: panel)
        }
        links.closePanel = { [weak trust] panel in
            layout.apply(.close(panel))
            trust?.releaseBody(for: panel)
        }
        h.runner.starter.askTrust = { [weak trust] in
            await trust?.ask($0, since: $1) ?? false
        }
        let (file, folder) = (ClaudeJSON.file(home: home), project)
        h.calls.answerClaude { _ in
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if text.contains("\"\(folder)\"") { return startedOutput }
            return ExecResult(
                .exited(1),
                stderr: "Workspace not trusted. Run `claude` in \(folder) once and accept the "
                    + "trust prompt, then retry.")
        }
    }

    // Start a session in the project with New session, up to the close of the dialog.
    func start() async throws {
        h.runner.runGlobal(.newSession)
        let model = try h.newSessionDialog()
        model.apply(.cwd(project))
        model.apply(.name("bifrost-test-n"))
        model.apply(.prompt("a long prompt"))
        await model.submit()
        #expect(!h.dialogs.isOpen)
    }

    // Wait until the panel shows claude in the project.
    func waitForTerminal() async {
        await waitUntil { trust.terminal != nil }
        expectEqual(h.spawner.spawns.map(\.directory), [project])
        expectEqual(h.spawner.spawns.map(\.arguments), [PTYManager.trustArguments])
    }

    // What the person's yes in the terminal writes, by claude.
    func accept() throws {
        try "{\"projects\": {\"\(project)\": {\"hasTrustDialogAccepted\": true}}}".write(
            to: ClaudeJSON.file(home: home), atomically: true, encoding: .utf8)
    }

    // The trust panel is in the layout that shows.
    var panelOpen: Bool {
        fixed.opened.contains(.trust) || h.layout.layout.frame(of: .trust) != nil
    }

    var failed: String {
        SessionStarter.startFailedText(name: "bifrost-test-n", .trust(dir: project))
    }
}

@Suite("New session and the folder trust", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct NewSessionTrustTests {
    // The user's bug. The row stays and says what it waits for, the trust panel shows claude in
    // the folder, and after the yes the panel closes and the same start runs once more. The
    // prompt is on disk all the time, and gone once the session has it.
    @Test(arguments: [false, true])
    func anUntrustedFolderAsksAndThenStarts(inFixed: Bool) async throws {
        let s = try await TrustSetup(inFixed: inFixed)
        let h = s.h
        try await s.start()
        await s.waitForTerminal()
        #expect(s.panelOpen)
        expectEqual(s.fixed.opened, (inFixed ? [.trust] : []))
        let row = try #require(h.runner.starter.starting.first)
        expectEqual(row.refused?.path, s.project)
        expectEqual(CellContent.of(row, .state).text, CellContent.trustText)
        expectEqual(FixedSessionGroups.groups([], starting: [row]).map(\.group), [.needsYou])
        expectEqual(OverviewTop(rows: [], starting: [row]).spots, [.trust])
        #expect(h.runner.messages.error == nil)
        expectEqual(h.calls.claudeRuns.count, 1)
        // A quit now would bring the prompt back.
        await h.unsent.saveNow()
        let file = h.folder.url.appending(path: "unsent-text.json")
        let after = await UnsentTextStore.open(
            file: file, clock: ManualClock(), log: Recorder<StoreEvent>())
        expectEqual(after.promptToShow(), "a long prompt")

        h.deps.lists.active = [Entry.running(newId, pid: 5151)]
        try s.accept()
        await h.settle()
        expectEqual(h.calls.claudeRuns.count, 2)
        expectEqual(Set(h.calls.claudeRuns).count, 1)
        expectEqual(h.selection.selectedId, newId)
        #expect(h.runner.starter.starting.isEmpty)
        #expect(h.runner.messages.error == nil)
        #expect(!s.panelOpen)
        expectEqual(h.spawner.fakes.map(\.signals), [[.hangup]])
        expectEqual(h.unsent.promptToShow(), "")
    }

    // A close of the panel, or the end of its claude, with no trust: the row goes, the reason
    // shows, and the prompt is in the next dialog. The second refusal doesn't ask again.
    @Test(arguments: [false, true])
    func noTrustGivesTheReasonAndThePromptBack(claudeEnds: Bool) async throws {
        let s = try await TrustSetup()
        let h = s.h
        try await s.start()
        await s.waitForTerminal()
        if claudeEnds {
            try #require(h.spawner.fakes.first).emitExit(1)
        } else {
            s.trust.links.closePanel(.trust)
        }
        await h.settle()
        expectEqual(h.runner.messages.error, s.failed)
        #expect(h.runner.starter.starting.isEmpty)
        #expect(!s.panelOpen)
        expectEqual(s.opened.values, [.trust])
        expectEqual(h.calls.claudeRuns.count, 2)
        h.runner.runGlobal(.newSession)
        try expectEqual(h.newSessionDialog().form.prompt, "a long prompt")
    }

    // The home folder can't be trusted for good, so nothing opens and the text says what to do.
    @Test func theHomeFolderOpensNoTrustPanel() async throws {
        let s = try await TrustSetup()
        s.h.calls.answerClaude { _ in
            ExecResult(
                .exited(1),
                stderr: "Workspace not trusted. The home directory is trusted one session at a "
                    + "time \u{2014} start this from an interactive terminal there, or from a "
                    + "project directory.")
        }
        try await s.start()
        await s.h.settle()
        #expect(s.opened.values.isEmpty)
        expectEqual(s.h.calls.claudeRuns.count, 1)
        expectEqual(
            s.h.runner.messages.error,
            SessionStarter.startFailedText(name: "bifrost-test-n", .homeFolder))
    }

    // One trust panel. While a repository of Reviews has it, a New session says so, and while a
    // New session has it, a Trust button and a second New session leave it alone.
    @Test func theTrustPanelAsksAboutOneFolderAtATime() async throws {
        let s = try await TrustSetup()
        let h = s.h
        let repo = try #require(RepoName("owner-a/repo-a"))
        s.trust.open(repo)
        try await s.start()
        await h.settle()
        expectEqual(s.trust.repo, repo)
        expectEqual(
            h.runner.messages.error,
            SessionStarter.startFailedText(name: "bifrost-test-n", .trustOpen))
        s.trust.links.closePanel(.trust)

        try await s.start()
        await s.waitForTerminal()
        let first = try #require(h.runner.lastTask)
        s.trust.open(repo)
        s.trust.reviewsStopped()
        #expect(s.trust.repo == nil)
        expectEqual(s.trust.terminal?.state, .running)
        h.runner.runGlobal(.newSession)
        let second = try h.newSessionDialog()
        second.apply(.cwd(s.project))
        second.apply(.name("bifrost-test-m"))
        second.apply(.prompt("another prompt"))
        await second.submit()
        expectEqual(second.reason, ActionRefusal.trustOpen.message)
        expectEqual(h.runner.starter.starting.map(\.name), ["bifrost-test-n"])
        h.dialogs.escape()
        s.trust.links.closePanel(.trust)
        await h.finish(first)
        // Both prompts are still there.
        expectEqual(h.unsent.promptToShow(), "a long prompt\n\nanother prompt")
    }

    // Only New session asks. A start for a module gets the refusal, and nothing opens.
    @Test func aStartForAModuleOpensNoTrustPanel() async throws {
        let s = try await TrustSetup()
        let spec = try NewSessionSpec.check(
            cwd: s.project, name: "bifrost-test-n", model: .standard, permissionMode: nil,
            prompt: "Look into it", worktree: false
        ).get()
        await #expect(throws: ActionRefusal.trust(dir: s.project)) {
            try await s.h.runner.starter.startAndOpen(spec)
        }
        await #expect(throws: ActionRefusal.trust(dir: s.project)) {
            try await s.h.runner.starter.startSession(spec)
        }
        #expect(s.opened.values.isEmpty)
    }

    // With no panel in view that shows the error line, a failed start opens the Selected Item
    // panel. An Overview in view shows it already, and a minimised one doesn't. Fixed has the line
    // in its sessions column.
    @Test func aFailedStartIsNeverOutOfSight() async throws {
        let overview = PanelID.overview(1)
        for (shown, minimised, inFixed, opens) in [
            (false, false, false, true), (true, false, false, false), (true, true, false, true),
            (false, false, true, false),
        ] {
            let s = try await TrustSetup(inFixed: inFixed)
            let layout = s.h.layout
            if shown { layout.apply(.open(overview)) }
            if minimised {
                layout.apply(.minimise(try #require(layout.layout.frame(of: overview)).id))
            }
            s.h.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "boom") }
            try await s.start()
            await s.h.settle()
            #expect(s.h.runner.messages.error != nil)
            expectEqual((layout.layout.frame(of: .selectedItem) != nil), opens)
        }
    }
}
