// What you do yourself in Bifrost's copy of a PR: you ask the agent for a change of your own, edit
// a file, commit by hand or throw it all away. No round may lose any of it, send it when you
// didn't ask for that, or put it into a fix of its own. The rules of a request are in
// OwnRequestTests, and what a quit does to one in RequestCutTests.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("your own work in the copy", .timeLimit(.minutes(3)), .tags(.realProcess))
struct OwnWorkJourneyTests {
    private static let test = CIWorld.test, app = CIWorld.app
    private static let mine = CIWorld.lines("mine")
    private static let token = "ghp_" + String(repeating: "a", count: 36)
    private static let threeThreads = CIWorld.two + [WritesData.thread("PRRT_3")]

    // It's committed or in the copy, with nothing sent, and only you can go on with it.
    private func waits(_ w: CIWorld, _ text: String, _ comment: Comment? = nil) {
        expectEqual(w.pushes, 0, comment)
        expectEqual(w.branch, w.head, comment)
        expectEqual(w.read(Self.test), text, comment)
        #expect(w.prState.waiting != nil, comment)
        #expect(w.prState.round == nil, comment)
    }

    // MARK: - A change that you ask for

    // Only the files that it lists go, in a commit of their own, once. Nothing happens while the
    // agent still works on it.
    @Test func aChangeThatYouAskForGoesOutOnce() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        await w.show(.busy)
        try w.asksForChange(
            [Self.test: Self.mine, "notes.txt": "mine\n"], paths: [Self.test])
        await w.pollEnds()
        expectEqual(w.pushes, 0)
        #expect(FileManager.default.fileExists(atPath: w.ownFile))
        try await w.yourTurn {}
        expectEqual(w.pushes, 1)
        await expectEqual(
            w.ask(["log", "--format=%P %s", "--name-only", "\(w.head.hex)..feat"]),
            "\(w.head.hex) refactor: rename it\n\n\(Self.test)")
        await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", Self.mine)
        #expect(!FileManager.default.fileExists(atPath: w.ownFile))
        #expect(w.prState.outbox == nil)
        #expect(w.prState.waiting == nil)
        #expect(w.writes.isEmpty)
        expectEqual(
            w.events.values,
            ["Reviews: Bifrost committed and pushed the change you asked for on \(w.pr.text)."])
        // It's one of Bifrost's own from now on, so a rebase doesn't make it look like yours.
        let placed = "refs/bifrost/placed/7/" + w.branch.hex
        await expectEqual(w.ask(["rev-parse", placed], in: .clone), w.branch.hex)
        await w.pollEnds()
        expectEqual(w.pushes, 1)
        // Your other file stops the next round, which would work on top of it.
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.pollEnds()
        expectEqual(w.prState.waiting?.files, ["notes.txt"])
        expectEqual(w.prState.waiting?.kind, .unpushedRequest)
        expectEqual(w.turns, 0)
        await expectEqual(w.changesInCopy(), "?? notes.txt")
        await w.end()
    }

    // One that comes out of the turn of a round may be the agent's own idea, and one with a token
    // in it may be a mistake. Neither goes before you've said so, and neither rides in the round's
    // fix.
    @Test(arguments: ["the turn", "the turn of a fix", "a token"])
    func aChangeThatMayNotBeYoursWaitsForYou(_ how: String) async throws {
        var text = Self.mine
        let w: CIWorld
        if how == "a token" {
            text = CIWorld.lines(Self.token)
            w = try await CIWorld.asked(try await .idle())
            await w.pollEnds()
            try await w.yourTurn { try w.asksForChange([Self.test: text], paths: [Self.test]) }
        } else {
            w = try await CIWorld.asked(try await .answering())
            await w.show(.busy)
            let round = try #require(w.rounds.queue.task(of: w.pr))
            try w.asksForChange([Self.test: text], paths: [Self.test])
            w.rounds.afterPoll(w.poll)
            #expect(!w.rounds.sideWork.runs(.ownRequest, on: w.pr))
            let nothing = ["PRRT_1", "PRRT_2"].map(AgentTurn.nothing)
            try w.does(
                how == "the turn"
                    ? AgentTurn(items: nothing)
                    : AgentTurn(
                        items: [AgentTurn.fixed("PRRT_1"), AgentTurn.reply("PRRT_2")],
                        fix: [Self.test]))
            await w.show(.idle)
            await ended(round)
            await w.pollEnds()
        }
        waits(w, text)
        #expect(w.replies("PRRT_1").isEmpty)
        let log = await w.ask(["log", "--format=%P %s", "\(w.head.hex)..HEAD"], in: .copy)
        expectEqual(log, "\(w.head.hex) refactor: rename it")
        // Neither a poll nor Address comments is a yes.
        await w.pollEnds()
        await w.rounds.handle(w.pr, copilot: false)
        await w.rest()
        waits(w, text)
        if how == "a token" {
            await w.rounds.dropOutbox(w.pr, click: UserClick())
            expectEqual(w.read(Self.test), text)
            await expectEqual(w.changesInCopy(), "M \(Self.test)")
            await expectEqual(w.ask(["rev-parse", "HEAD"], in: .copy), w.head.hex)
            expectEqual(w.pushes, 0)
        } else {
            // What's still held gets its round after that. The row says no reason to wait while
            // the change goes, as you've just clicked it away.
            let waitsInPush = Recorder<Bool>()
            w.whenGit("push") { [weak w] in
                w?.followBranch()
                await waitsInPush.record(w?.prState.waiting != nil)
            }
            let nothing = ["PRRT_1", "PRRT_2"].map(AgentTurn.nothing)
            try await w.triesAgain(AgentTurn(items: nothing))
            expectEqual(waitsInPush.values, [false])
            expectEqual(w.pushes, 1)
            await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", text)
        }
        #expect(w.prState.outbox == nil)
        #expect(w.prState.waiting == nil)
        await w.end()
    }

    // It breaks a rule, somebody else changed the same line on GitHub, or GitHub says no: it stays
    // in the copy as you left it.
    @Test(arguments: ["a bad list", "a conflict", "a refused push"])
    func aChangeThatCantGoStaysInTheCopy(_ how: String) async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        if how == "a conflict" { w.land(w.commits.person) }
        if how == "a refused push" { try w.refusePushes(true) }
        let before = w.branch
        try await w.yourTurn {
            try w.asksForChange(
                [Self.test: Self.mine],
                paths: how == "a bad list" ? [Self.test, "../outside.txt"] : [Self.test])
        }
        expectEqual(w.branch, before)
        expectEqual(w.read(Self.test), Self.mine)
        await expectEqual(w.changesInCopy(), "M \(Self.test)")
        await expectEqual(w.ask(["rev-parse", "HEAD"], in: .copy), w.head.hex)
        #expect(w.prState.waiting != nil)
        #expect(w.prState.outbox == nil)
        #expect(w.writes.isEmpty)
        await w.end()
    }

    // The session was busy with it when you clicked Address comments. It goes first, and the round
    // then works on the new head in the same session.
    @Test func aChangeOfYoursGoesBeforeTheRound() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        await w.show(.busy)
        try w.asksForChange([Self.test: Self.mine], paths: [Self.test])
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.rounds.handle(w.pr, copilot: false)
        let end = w.deps.clock.now.offset + PRSessions.busyWait
        await waitUntil { w.deps.clock.nextDeadline?.offset == end }
        w.whenGit("push") { [weak w] in w?.followBranch() }
        await w.show(.idle)
        let round = try await w.roundRuns(typed: 1)
        expectEqual(w.pushes, 1)
        await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", Self.mine)
        expectEqual(w.prState.round?.headSHA, w.branch)
        try w.does(AgentTurn(items: [AgentTurn.nothing("PRRT_3")]))
        await w.show(.idle)
        await ended(round)
        #expect(w.handled.contains("PRRT_3"))
        #expect(w.prState.waiting == nil)
        await w.end()
    }

    // You'd clicked Try again while the agent was still on your change, which then had a token in
    // it. That click came before you could look, so it doesn't send the change, and neither does
    // one that waited while a conflict round found it. Your next one does.
    @Test(arguments: [false, true])
    func aClickFromBeforeTheStopDoesntSendIt(conflictFirst: Bool) async throws {
        let text = CIWorld.lines(Self.token)
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        await w.show(.busy)
        try w.asksForChange([Self.test: text], paths: [Self.test])
        w.threads.append(WritesData.thread("PRRT_3"))
        let isReady = w.rounds.queue.isReady
        w.rounds.queue.isReady = { _ in false }
        if conflictFirst {
            w.hub = .conflicting
            await w.rounds.resolveNow(w.pr)
        }
        await w.rounds.tryAgain(w.pr)
        expectEqual(w.rounds.queue.waiting.count, conflictFirst ? 2 : 1)
        w.rounds.queue.isReady = isReady
        w.rounds.queue.wake()
        let job = w.rounds.queue.runningJob(of: w.pr)
        expectEqual(job?.kind, conflictFirst ? .conflict : .request)
        let end = w.deps.clock.now.offset + PRSessions.busyWait
        await waitUntil { w.deps.clock.nextDeadline?.offset == end }
        await w.show(.idle)
        await w.rest()
        waits(w, text)
        #expect(w.prState.outbox?.stopped == true)
        w.whenGit("push") { [weak w] in w?.followBranch() }
        try await w.triesAgain(AgentTurn(items: [AgentTurn.nothing("PRRT_3")]))
        expectEqual(w.pushes, 1)
        await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", text)
        await w.end()
    }

    // MARK: - An edit

    // You save the file of the fix after the turn, just before git takes it. The fix doesn't go,
    // the other answer does, and the row names your file.
    @Test func anEditStopsTheFixAndStays() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        try w.does(.fixes)
        let (file, text) = (w.worktree + "/" + Self.test, Self.mine)
        w.whenGit("add") { try? text.write(toFile: file, atomically: false, encoding: .utf8) }
        await w.show(.idle)
        await ended(round)
        await w.rest()
        expectEqual(w.branch, w.head)
        expectEqual(w.pushes, 0)
        expectEqual(w.read(Self.test), Self.mine)
        await expectEqual(w.ask(["rev-parse", "HEAD"], in: .copy), w.head.hex)
        #expect(w.replies("PRRT_1").isEmpty)
        expectEqual(w.replies("PRRT_2"), ["It's fine as it is."])
        expectEqual(w.prState.waiting?.files, [Self.test])
        expectEqual(w.heldItems, ["PRRT_1"])
        await w.end()
    }

    // Your edit got into the fix's commit, and git can't take that commit back. So it stays where
    // it is and nothing goes, and no reset or later round takes your edit away.
    @Test func aCommitThatGitCantTakeBackKeepsYourEdit() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        try w.does(.fixes)
        let (file, text) = (w.worktree + "/" + Self.test, Self.mine)
        // git asks for the attributes of the files just before it adds them, first for the check
        // of what goes out and then for the commit.
        w.whenGit("check-attr", 2) { [weak w] in
            try? text.write(toFile: file, atomically: false, encoding: .utf8)
            await w?.breakGit("--mixed", after: "commit")
        }
        await w.show(.idle)
        await ended(round)
        await w.rest()
        func isKept() async {
            expectEqual(w.read(Self.test), Self.mine)
            await expectEqual(w.ask(["show", "HEAD:\(Self.test)"], in: .copy) + "\n", Self.mine)
            expectEqual(w.branch, w.head)
            expectEqual(w.pushes, 0)
            #expect(w.replies("PRRT_1").isEmpty)
        }
        await isKept()
        #expect(w.prState.lastError != nil)
        await w.pollEnds()
        await isKept()
        // A click starts a round, which moves the copy back to the PR. The commit with your edit is
        // a saved one by then.
        let commit = await w.ask(["rev-parse", "HEAD"], in: .copy)
        w.breakGit(nil)
        await w.rounds.handle(w.pr, copilot: false)
        _ = try await w.roundRuns(typed: 1)
        #expect(w.read(Self.test) != Self.mine)
        #expect(await !w.saved().isEmpty)
        let kept = await w.ask(["for-each-ref", "--format=%(objectname)"], in: .clone)
        #expect(kept.split(separator: "\n").contains { $0 == commit })
        await w.end()
    }

    // The same with a change that you asked for. The next look takes it as it is by then.
    @Test func anEditOfYourOwnChangeGoesAlongNextTime() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        let (file, text) = (w.worktree + "/" + Self.test, Self.mine)
        w.whenGit("add") { try? text.write(toFile: file, atomically: false, encoding: .utf8) }
        try await w.yourTurn {
            try w.asksForChange([Self.test: CIWorld.lines("early")], paths: [Self.test])
        }
        expectEqual(w.branch, w.head)
        expectEqual(w.read(Self.test), Self.mine)
        await w.pollEnds()
        expectEqual(w.pushes, 1)
        await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", Self.mine)
        await w.end()
    }

    // MARK: - Files that no round made

    // They stop the next round, whatever it would do with them, and only you can take them away.
    // Discard takes what it named and nothing that came after.
    @Test func filesOfYoursStopTheRoundUntilYouDiscardThem() async throws {
        var turn = AgentTurn.fixes
        turn.files["notes.txt"] = "mine\n"
        let w = try await CIWorld.asked(try await .commented())
        try await w.round(turn)
        // The fix went without it, and there's nothing to say about it yet.
        expectEqual(w.pushes, 1)
        await expectEqual(w.changesInCopy(), "?? notes.txt")
        #expect(w.prState.waiting == nil)
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.pollEnds()
        expectEqual(w.prState.waiting?.files, ["notes.txt"])
        expectEqual(w.heldItems, ["PRRT_3"])
        #expect(w.prompts.sends.isEmpty)

        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .notNow)
        await expectEqual(w.rounds.changesToDiscard(w.pr), .files(["notes.txt"]))
        let lock = GitPlace.adminFolder(w.pr, w.repos.layout) + "/index.lock"
        try "".write(toFile: lock, atomically: false, encoding: .utf8)
        // What you asked the agent for goes with the files, so it stays while they do.
        try w.asksForChange([:], paths: ["notes.txt"])
        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .failed)
        expectEqual(w.read("notes.txt"), "mine\n")
        #expect(w.prState.waiting != nil)
        #expect(FileManager.default.fileExists(atPath: w.ownFile))
        try FileManager.default.removeItem(atPath: lock)

        await expectEqual(w.rounds.changesToDiscard(w.pr), .files(["notes.txt"]))
        try w.save("later\n", at: "later.txt")
        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
        await expectEqual(w.changesInCopy(), "?? later.txt")
        #expect(!FileManager.default.fileExists(atPath: w.ownFile))
        #expect(w.prState.waiting != nil)
        await expectEqual(w.rounds.changesToDiscard(w.pr), .files(["later.txt"]))
        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
        await expectEqual(w.changesInCopy(), "")
        #expect(w.prState.waiting == nil)
        expectEqual(
            w.events.values.last,
            "Reviews: Bifrost discarded the changes in its copy of \(w.pr.text).")
        await expectEqual(w.rounds.changesToDiscard(w.pr), .notNow)
        await w.rounds.handle(w.pr, copilot: false)
        _ = try await w.roundRuns(typed: 1)
        await w.end()
    }

    // You undid them yourself, so there's nothing to discard and nothing to say any more.
    @Test func aDiscardOfNothingEndsTheReason() async throws {
        let w = try await CIWorld.asked(try await .idle(), threads: Self.threeThreads) {
            try $0.save(Self.mine, at: Self.test)
        }
        await w.pollEnds()
        expectEqual(w.prState.waiting?.files, [Self.test])
        try w.save(CIWorld.lines("feat"), at: Self.test)
        await expectEqual(w.rounds.changesToDiscard(w.pr), .nothing)
        #expect(w.prState.waiting == nil)
        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .notNow)
        await w.end()
    }

    // Git couldn't list the files when the row got its reason. The next poll names them, so the row
    // offers Discard changes, and the reason goes once the copy is clean.
    @Test func aReasonGetsTheFilesThatGitCouldntList() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        await w.store.update { $0.prs[w.pr]?.waiting = WaitsForYou(reason: "A reason.") }
        try w.save(Self.mine, at: Self.test)
        await w.pollEnds()
        expectEqual(w.prState.waiting?.files, [Self.test])
        try w.save(CIWorld.lines("feat"), at: Self.test)
        await w.pollEnds()
        #expect(w.prState.waiting == nil)
        await w.end()
    }

    // Git can list a file as changed right after it wrote it, here through a filter and in some
    // repositories by its old line endings. It was discarded all the same.
    @Test func aFileThatGitListsAgainIsDiscarded() async throws {
        let w = try await CIWorld.asked(try await .idle(), threads: Self.threeThreads) { w in
            _ = await w.ask(["config", "filter.other.clean", "echo other"], in: .clone)
            let info = w.repos.layout.clone(w.pr.repo).plainPath + "/.git/info"
            try FileManager.default.createDirectory(
                atPath: info, withIntermediateDirectories: true)
            try "\(Self.test) filter=other\n".write(
                toFile: info + "/attributes", atomically: false, encoding: .utf8)
            try w.save(Self.mine, at: Self.test)
        }
        await w.pollEnds()
        expectEqual(w.prState.waiting?.files, [Self.test])
        _ = await w.rounds.changesToDiscard(w.pr)
        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
        expectEqual(w.read(Self.test), CIWorld.lines("feat"))
        await expectEqual(w.changesInCopy(), "M \(Self.test)")
        #expect(w.prState.waiting == nil)
        await w.end()
    }

    // A box of Claude Code holds up the prompt of a round, and you edit a file while you answer
    // it. The round looks at the copy again before it types, so it stops for your file.
    @Test func anEditWhileABoxHoldsUpThePromptStopsTheRound() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        w.prompts.refusals = [.prompt]
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.polled()
        await waitUntil { w.prompts.sends.count == 1 }
        await w.show(.busy)
        try w.save(Self.mine, at: Self.test)
        await w.show(.idle)
        await waitUntil { w.prState.round == nil || w.prompts.sends.count == 2 }
        try #require(w.prompts.sends.count == 1)
        await w.rest()
        expectEqual(w.prState.waiting?.files, [Self.test])
        expectEqual(w.prState.waiting?.kind, .unpushedRequest)
        expectEqual(w.heldItems, ["PRRT_3"])
        #expect(w.prState.lastError == nil)
        expectEqual(w.read(Self.test), Self.mine)
        await w.end()
    }

    // Bifrost couldn't take a request of yours, and the row says so. A round that ends well after
    // that takes it off again.
    @Test func aGoodRoundTakesTheOldReasonOffTheRow() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        try await w.yourTurn { try w.asksForChange([:], paths: ["../outside.txt"]) }
        #expect(w.prState.waiting != nil)
        w.threads.append(WritesData.thread("PRRT_3"))
        try await w.round(AgentTurn(items: [AgentTurn.nothing("PRRT_3")]), typed: 1)
        #expect(w.handled.contains("PRRT_3"))
        #expect(w.prState.waiting == nil)
        await w.end()
    }

    // You're working in the session when a new comment comes, so no round starts for it yet. When
    // you begin just as a round wants to, that one gives up after a while. Your file and the
    // session stay, and a later poll takes the comment without a click.
    @Test func aRoundWaitsForASessionThatIsYours() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        await w.show(.busy)
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.pollEnds()
        #expect(w.prState.lastError == nil && w.prState.held.isEmpty)

        await w.show(.idle)
        w.prompts.refusals = [.prompt]
        await w.polled()
        await waitUntil { w.prompts.sends.count == 1 }
        await w.show(.busy)
        try w.save("mine\n", at: "notes.txt")
        let end = w.deps.clock.now.offset + PRSessions.busyWait
        await waitUntil { w.deps.clock.nextDeadline?.offset == end }
        w.deps.clock.advance(by: PRSessions.busyWait)
        await w.rest()
        #expect(w.prState.lastError != nil && w.prState.held.isEmpty)
        expectEqual(w.read("notes.txt"), "mine\n")
        expectEqual(w.prompts.sends.count, 1)
        #expect(!w.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })

        try w.save(nil, at: "notes.txt")
        await w.show(.idle)
        await w.pollEnds()
        expectEqual(w.prompts.sends.count, 1)
        try await w.pass(WorkRule.readRetry)
        try await w.round(AgentTurn(items: [AgentTurn.nothing("PRRT_3")]), typed: 2)
        #expect(w.handled.contains("PRRT_3"))
        #expect(w.prState.lastError == nil)
        await w.end()
    }

    // You quit while Bifrost still asks git about the change that you asked for. The request stays,
    // so the next start picks it up, and it goes once you've looked.
    @Test(arguments: ["cat-file", "status"])
    func aQuitWhileARequestIsReadKeepsIt(_ verb: String) async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        w.whenGit(verb) { [weak w] in await w?.rounds.stop() }
        try await w.yourTurn {
            try w.asksForChange([Self.test: Self.mine], paths: [Self.test])
        }
        await w.rounds.waitForEnd()
        #expect(FileManager.default.fileExists(atPath: w.ownFile))
        #expect(w.prState.outbox == nil && w.prState.waiting == nil)
        try await w.restart()
        await w.pollEnds()
        #expect(!FileManager.default.fileExists(atPath: w.ownFile))
        waits(w, Self.mine)
        await w.rounds.tryAgain(w.pr)
        await w.rest()
        expectEqual(w.pushes, 1)
        await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", Self.mine)
        await w.end()
    }

    // Stop ends the turn and not the change that you asked for in it.
    @Test func aStopKeepsWhatYouAskedFor() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        try w.asksForChange([Self.test: Self.mine], paths: [Self.test])
        try await w.fails("stopped")
        await ended(round)
        #expect(w.prState.lastError != nil)
        await w.show(.idle)
        await w.pollEnds()
        waits(w, Self.mine)
        await w.end()
    }

    // You commit and push the files that waited, so there's nothing to say about them any more.
    @Test func pushingByHandEndsTheReason() async throws {
        let w = try await CIWorld.asked(try await .idle(), threads: Self.threeThreads) {
            try $0.save(Self.mine, at: Self.test)
        }
        await w.pollEnds()
        expectEqual(w.prState.waiting?.files, [Self.test])
        _ = await w.ask(
            ["-c", "user.name=a", "-c", "user.email=a@example.com", "commit", "-qam", "by hand"],
            in: .copy)
        await w.pollEnds()
        #expect(w.prState.waiting != nil)
        _ = await w.ask(
            ["push", "-q", "\(w.root)/sources/\(w.pr.repo.key).git", "HEAD:refs/heads/feat"],
            in: .copy)
        #expect(w.branch != w.head)
        await w.pollEnds()
        #expect(w.prState.waiting == nil)
        expectEqual(w.read(Self.test), Self.mine)
        await w.end()
    }
}
