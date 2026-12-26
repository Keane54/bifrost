// The trust panel for the clone of a repository (docs/behaviour/reviews.md, "Clones and trust").
// NewSessionTrustTests has the folder of a New session.
import AppKit
import BifrostChat
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

@MainActor
private func trustPanels() -> TrustPanels {
    UITestApp.prepare()
    return TrustPanels(links: TrustPanelLinks(), look: PanelLook(), clock: ManualClock())
}

@MainActor
@Suite("the trust panel of a repository", .serialized, .testTimeLimit, .tags(.window))
struct TrustPanelsTests {
    // The terminal comes some time after the panel. It takes the keyboard from somebody who waits
    // for it, and not from somebody who types by then, as their Enter could trust the folder.
    @Test(arguments: [false, true])
    func theTerminalLeavesTheKeyboardWithSomebodyWhoTypes(typing: Bool) async throws {
        let trust = trustPanels()
        let typist = Typist()
        trust.keyboard.window = typist.window
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let root = folder.realPath + "/repos"
        try FileManager.default.createDirectory(
            atPath: root + "/owner-a/repo-a", withIntermediateDirectories: true)
        let checked = try #require(
            await TrustRuns.check(
                folder: URL(filePath: root + "/owner-a/repo-a"),
                root: URL(filePath: root, directoryHint: .isDirectory)))
        let ptys = PTYManager(
            claude: ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: NoRunner()),
            spawner: FakeSpawner())
        trust.links.openTrustRun = { _ in
            if typing { typist.press() }
            return try? await ptys.openTrust(checked, size: TerminalSize(cols: 100, rows: 30))
        }
        _ = typist.window.makeFirstResponder(typist.text)
        trust.open(try #require(RepoName("owner-a/repo-a")))
        typist.window.contentView?.addSubview(try #require(trust.body(for: .trust)))
        await trust.opening?.value
        let terminal = try #require(trust.terminal)
        expectEqual(typist.hasKeyboard, typing)
        expectEqual(typist.window.firstResponder === terminal.view, !typing)
        trust.reviewsStopped()
    }

    // A stop of Reviews (Watch GitHub off) closes the terminal of the trust panel, so its claude
    // gets SIGHUP, and closes the panel.
    @Test func aStopOfReviewsClosesTheTrustPanelAndEndsItsClaude() async throws {
        let trust = trustPanels()
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let root = folder.realPath + "/repos"
        try FileManager.default.createDirectory(
            atPath: root + "/owner-a/repo-a", withIntermediateDirectories: true)
        let checked = try #require(
            await TrustRuns.check(
                folder: URL(filePath: root + "/owner-a/repo-a"),
                root: URL(filePath: root, directoryHint: .isDirectory)))
        let spawner = FakeSpawner()
        let ptys = PTYManager(
            claude: ClaudeRunner(path: "/bin/claude", baseEnvironment: [:], runner: NoRunner()),
            spawner: spawner)
        let closed = Recorder<PanelID>()
        trust.links.openTrustRun = { _ in
            try? await ptys.openTrust(checked, size: TerminalSize(cols: 100, rows: 30))
        }
        trust.links.closePanel = { closed.record($0) }
        let repo = try #require(RepoName("owner-a/repo-a"))
        trust.open(repo)
        #expect(trust.body(for: .trust) != nil)
        await trust.opening?.value
        let terminal = try #require(trust.terminal)
        expectEqual(terminal.state, .running)
        trust.reviewsStopped()
        expectEqual(spawner.fakes.map(\.signals), [[.hangup]])
        expectEqual(terminal.state, .closed)
        #expect(trust.terminal == nil)
        #expect(trust.repo == nil)
        expectEqual(closed.values, [.trust])
    }

    // A close of the trust panel reads the trust one last time: a trust that the user gave just
    // before the close ends the trust step.
    @Test func aCloseOfTheTrustPanelReadsTheTrustOnce() async throws {
        let trust = trustPanels()
        let repo = try #require(RepoName("owner-a/repo-a"))
        let reads = Recorder<RepoName>()
        let trusted = Recorder<RepoName>()
        trust.links.isTrusted = {
            reads.record($0)
            return true
        }
        trust.links.trusted = { trusted.record($0) }
        trust.open(repo)
        _ = trust.body(for: .trust)
        await trust.opening?.value
        trust.releaseBody(for: .trust)
        await trust.lastRead?.value
        expectEqual(reads.values, [repo])
        expectEqual(trusted.values, [repo])
    }

    // A close of the trust panel with no trust that the read sees still ends the trust step:
    // Reviews gets the end, so the repository gets one start that claude judges.
    @Test func aCloseWithNoTrustEndsTheTrustStep() async throws {
        let trust = trustPanels()
        let repo = try #require(RepoName("owner-a/repo-a"))
        let trusted = Recorder<RepoName>()
        let ended = Recorder<RepoName>()
        trust.links.isTrusted = { _ in false }
        trust.links.trusted = { trusted.record($0) }
        trust.links.trustStepEnded = { ended.record($0) }
        trust.open(repo)
        _ = trust.body(for: .trust)
        await trust.opening?.value
        trust.releaseBody(for: .trust)
        await trust.lastRead?.value
        #expect(trusted.values.isEmpty)
        expectEqual(ended.values, [repo])
    }

    // The panel opens for the repository and asks Reviews for a trust run in its clone. A run that
    // does not open says why.
    @Test func aRunThatDoesNotOpenSaysWhy() async throws {
        let trust = trustPanels()
        let repo = try #require(RepoName("owner-a/repo-a"))
        let opened = Recorder<PanelID>()
        let asked = Recorder<RepoName>()
        trust.links.openPanel = { panel, _ in opened.record(panel) }
        trust.links.openTrustRun = {
            asked.record($0)
            return nil
        }
        trust.open(repo)
        expectEqual(opened.values, [.trust])
        expectEqual(trust.repo, repo)
        await trust.opening?.value
        expectEqual(asked.values, [repo])
        expectEqual(trust.problem, TrustPanels.openFailedText(repo))
        #expect(trust.body(for: .trust) != nil)
        #expect(trust.body(for: .reviews) == nil)
        // The panel closes: the repository goes.
        trust.releaseBody(for: .trust)
        #expect(trust.repo == nil)
    }
}
