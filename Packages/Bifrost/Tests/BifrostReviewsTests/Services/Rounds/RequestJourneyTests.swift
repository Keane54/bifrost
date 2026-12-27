// A round on the review comments, from the poll or the click that starts it to what GitHub, the
// copy and the row show at its end: one story for each way that a round can end, on a real git
// (RequestWorld). What a round decides between its steps is in the rule tests of the Model folder,
// what a quit or a lost answer does to it in RequestCutTests, and what you do in the copy yourself
// in OwnWorkJourneyTests.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("a round on the review comments", .timeLimit(.minutes(3)), .tags(.realProcess))
struct RequestJourneyTests {
    private static let test = CIWorld.test, fixed = CIWorld.lines("fixed")
    private static let token = "ghp_" + String(repeating: "a", count: 36)
    private static let three = CIWorld.two + [WritesData.thread("PRRT_3")]

    // Nothing of the round is left, and the next poll starts nothing.
    private func isOver(_ w: CIWorld, error: Bool = false) async {
        #expect(w.prState.round == nil)
        #expect(w.prState.outbox == nil)
        expectEqual(w.prState.lastError != nil, error, "\(w.prState.lastError ?? "no error")")
        #expect(await w.starts() == nil)
    }

    // MARK: - The writes go out

    @Test func aFixAndAReplyGoOutOnce() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        // The agent starts in the copy, sandboxed, and hears of this round's files only.
        let start = try #require(w.deps.calls.claudeRuns.first { $0.first == "--bg" })
        let files = try #require(w.files)
        let id = files.id
        let folder = CIWorld.layout(w.root).inputFolder(w.pr.repo, number: 7)
        let settings = try #require(
            RequestSandbox.settings(
                SessionPaths(
                    clone: w.repos.layout.clone(w.pr.repo).plainPath, worktree: w.worktree,
                    inputFolder: folder.plainPath, reviews: w.repos.layout.folder.plainPath,
                    home: w.root)))
        expectEqual(
            start,
            PRSessionArgs.request(
                name: "bifrost-test-Repo-A-7-request", model: .standard, inputFolder: folder,
                skills: URL(filePath: w.root + "/skills", directoryHint: .isDirectory),
                settings: settings, prompt: PRSessionArgs.requestPrompt(files.input)))
        #expect(start.contains("--restricted"))
        expectEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.plainPath)),
            [
                "input-\(id).json", "full-\(id).diff", "mode-\(id).md", "rules-\(id).md",
                "access-\(id).json",
            ])
        let input = try w.input()
        expectEqual(input["round"], .text(w.prState.round?.token))
        expectEqual(input["canCommit"], true)
        let items = try w.items()
        expectEqual(items.map { $0["id"] }, ["PRRT_1", "PRRT_2"])
        expectEqual(items.first?["comments"]?.array?.first?.object?["trusted"], true)

        // Its result counts as it was when the turn ended, whatever the session writes after that.
        try w.does(.fixes)
        let other = try w.result(AgentTurn(items: [AgentTurn.reply("PRRT_1", "No.")]))
        let late = ReviewData.json(other)
        w.whenGit("status") { try? late.write(to: files.result) }
        await w.show(.idle)
        await ended(round)
        await w.rest()
        expectEqual(w.pushes, 1)
        await expectEqual(
            w.ask(["log", "--format=%s %P", "--name-only", "\(w.head.hex)..feat"]),
            "\(CIWorld.message) \(w.head.hex)\n\n\(Self.test)")
        await expectEqual(w.ask(["show", "feat:\(Self.test)"]) + "\n", Self.fixed)
        expectEqual(w.replies("PRRT_1"), [w.fixedBy])
        expectEqual(w.replies("PRRT_2"), ["It's fine as it is."])
        #expect(w.isResolved("PRRT_1"))
        #expect(w.isResolved("PRRT_2"))
        expectEqual(w.writes.count, 4)
        expectEqual(w.handled, ["PRRT_1", "PRRT_2"])
        #expect(w.prState.held.isEmpty)
        #expect(w.prState.questions.isEmpty)
        await expectEqual(w.changesInCopy(), "")
        await expectEqual(w.ask(["rev-parse", "HEAD"], in: .copy), w.branch.hex)
        #expect(w.notices.values.isEmpty)
        await isOver(w)
        #expect(!w.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
        await w.end()
    }

    // A commit that's in the PR already can be the answer, and any other one can't.
    @Test func aFixCanBeAnEarlierCommitOfThePR() async throws {
        let seed = try await Seed.answering()
        func turn(_ by: CommitID) -> AgentTurn {
            AgentTurn(
                items: [AgentTurn.fixed("PRRT_1", by: by), AgentTurn.reply("PRRT_2")],
                checks: "none")
        }
        let w = try await CIWorld.asked(seed, turn(seed.commits.head))
        await w.rest()
        expectEqual(w.replies("PRRT_1"), ["Fixed by \(w.head.short)"])
        #expect(w.isResolved("PRRT_1"))
        expectEqual(w.pushes, 0)
        await isOver(w)
        await w.end()
        // One is on the base, and the other is on no branch that Bifrost has read.
        for by in [seed.commits.base, seed.commits.person] {
            let v = try await CIWorld.asked(seed, turn(by))
            await v.rest()
            #expect(v.writes.isEmpty)
            expectEqual(v.heldItems, ["PRRT_1", "PRRT_2"])
            await isOver(v, error: true)
            await v.end()
        }
    }

    // The agent's own credit stays off everything, and yours goes on the commit when you've
    // switched it on.
    @Test(arguments: [false, true])
    func onlyYourCreditGoesOut(_ on: Bool) async throws {
        let credit = "\n\n" + CoAuthor(.standard).trailer
        var turn = AgentTurn.fixes
        turn.message += credit
        turn.items[1] = AgentTurn.reply("PRRT_2", "We keep it." + credit)
        let config = ReviewsConfig(aiCoAuthor: on, requestModel: .opus)
        let w = try await CIWorld.asked(try await .answering(), turn, config: config)
        await w.rest()
        await expectEqual(
            w.ask(["log", "-1", "--format=%B", "feat"]),
            CIWorld.message + (on ? "\n\n" + CoAuthor(.opus).trailer : ""))
        expectEqual(w.replies("PRRT_1"), [w.fixedBy])
        expectEqual(w.replies("PRRT_2"), ["We keep it."])
        await w.end()
    }

    // MARK: - Something waits for you

    @Test func aRoundAsksOnceAndTakesYourAnswer() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        try w.does(AgentTurn(items: [AgentTurn.asks("PRRT_1"), AgentTurn.nothing("PRRT_2")]))
        let old = try #require(w.files).result
        let oldResult = try Data(contentsOf: old)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.notices.values, [.needsYou(w.pr, questions: 1)])
        #expect(w.question("PRRT_1") != nil)
        expectEqual(w.handled, ["PRRT_2"])
        #expect(w.writes.isEmpty)
        await isOver(w)
        await w.rest()

        let (one, unknown) = (try Rows.node("PRRT_1"), try Rows.node("PRRT_9"))
        await expectEqual(w.rounds.answerQuestions(w.pr, [unknown: .text("Yes.")]), false)
        #expect(w.store.state.queue.isEmpty)
        #expect(await w.rounds.answerQuestions(w.pr, [one: .text(" Leave it. ")]))
        let second = try await w.roundRuns(typed: 1)
        let items = try w.items()
        expectEqual(items.map { $0["id"] }, ["PRRT_1"])
        expectEqual(items.first?["question"], "Shall I read the other folder?")
        expectEqual(items.first?["answer"], "Leave it.")
        // The files are this round's own, so the result of the last one never ends this one.
        #expect(w.files?.result != old)
        try oldResult.write(to: old)
        try w.does(AgentTurn(items: [AgentTurn.reply("PRRT_1")]))
        await w.show(.idle)
        await ended(second)
        expectEqual(w.replies("PRRT_1"), ["It's fine as it is."])
        #expect(w.prState.questions.isEmpty)
        expectEqual(w.notices.values.count, 1)
        // One session for the PR, however many rounds.
        expectEqual(w.prState.requestSession?.rounds, 2)
        #expect(!w.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
        await w.end()
    }

    // What you say on GitHub gives a card its answer. What Bifrost posted there itself doesn't,
    // though it's under your name too.
    @Test func onlyYourOwnWordsAnswerACard() async throws {
        let w = try await CIWorld.asked(
            try await .holding(), config: ReviewsConfig(autoFix: false))
        await w.rest()
        func says(_ id: String, _ minutes: Double) -> PostedComment {
            let at = Rows.at(minutes)
            w.threads[0].comments.append(
                WritesData.Comment(id: id, login: Rows.viewer, body: "Noted.", at: at))
            return PostedComment(id: NodeID(id)!, pr: w.pr, body: "Noted.", at: at)
        }
        let posted = says("PRRC_B", -5)
        await w.store.update { $0.posted.append(posted) }
        expectEqual(w.rounds.answeredThreads(w.pr), [])
        _ = says("PRRC_Y", -4)
        expectEqual(w.rounds.answeredThreads(w.pr), [try Rows.node("PRRT_1")])
        await w.end()
    }

    // A change that waits is a commit in the clone, of its own files, on top of what went out. Its
    // files leave the copy, and nothing else does.
    @Test(arguments: [false, true])
    func aChangeThatWaitsNeverGoesOut(withAFix: Bool) async throws {
        var turn = AgentTurn.holds
        turn.items = [
            AgentTurn.holds("PRRT_1", [AgentTurn.workflow]),
            withAFix ? AgentTurn.fixed("PRRT_2") : AgentTurn.nothing("PRRT_2"),
            AgentTurn.proposes("PRRT_3", "change", ["sameAs": "PRRT_1"]),
        ]
        if withAFix { (turn.fix, turn.files[Self.test]) = ([Self.test], Self.fixed) }
        let w = try await CIWorld.asked(try await .answeringThree(), turn, threads: Self.three) {
            try $0.save("mine\n", at: "notes.txt")
        }
        await w.rest()
        let held = try #require(w.change("PRRT_1"))
        expectEqual(w.change("PRRT_3"), held)
        expectEqual(held.base, w.branch)
        expectEqual(w.branch != w.head, withAFix)
        expectEqual(w.pushes, withAFix ? 1 : 0)
        await expectEqual(
            w.ask(["diff", "--name-only", held.base.hex, held.commit.hex], in: .clone),
            AgentTurn.workflow)
        await expectEqual(w.heldRefs(), [HeldRef(number: 7, commit: held.commit).name])
        await expectEqual(w.ask(["for-each-ref", "refs/bifrost"]), "")
        await expectEqual(w.changesInCopy(), "?? notes.txt")
        #expect(w.replies("PRRT_1").isEmpty)
        #expect(w.replies("PRRT_3").isEmpty)
        expectEqual(w.replies("PRRT_2"), withAFix ? [w.fixedBy] : [])
        expectEqual(w.notices.values, [.needsYou(w.pr, questions: 2)])
        await w.end()
    }

    // You send a proposal back: a round of that one card, and what comes back is a proposal again,
    // in the place of the old one.
    @Test func aProposalThatYouSendBackComesBackAsOne() async throws {
        let w = try await CIWorld.asked(
            try await .holding(), config: ReviewsConfig(autoFix: false))
        await w.rest()
        w.threads.append(WritesData.thread("PRRT_3"))
        let (one, old) = (try Rows.node("PRRT_1"), try #require(w.change("PRRT_1")))
        #expect(await w.rounds.rework(w.pr, item: one, notes: "Only the first job."))
        #expect(w.prState.reworkOnly)
        let round = try await w.roundRuns(typed: 1)
        #expect(!w.prState.reworkOnly)
        let items = try w.items()
        expectEqual(items.map { $0["id"] }, ["PRRT_1"])
        expectEqual(items.first?["answer"], "Only the first job.")
        let earlier = items.first?["proposal"]?.object?["change"]?.object
        expectEqual(earlier?["diff"]?.string?.contains("+permissions: read-all"), true)
        // "No action" would leave you with nothing to look at, so it gets one more try.
        try await w.tries(AgentTurn(items: [AgentTurn.nothing("PRRT_1")]))
        try w.does(
            AgentTurn(
                files: [AgentTurn.workflow: "permissions: {}\n"],
                items: [AgentTurn.holds("PRRT_1", [AgentTurn.workflow])]))
        await w.show(.idle)
        await ended(round)
        let new = try #require(w.change("PRRT_1"))
        #expect(new.commit != old.commit)
        #expect(w.question("PRRT_1")?.answer == nil)
        await expectEqual(w.heldRefs(), [HeldRef(number: 7, commit: new.commit).name])
        expectEqual(w.pushes, 0)
        #expect(w.replies("PRRT_1").isEmpty)
        await w.end()
    }

    // You send it back while a round for something else still waits its turn, and that one becomes
    // the round of your card. The new conversation waits for the next.
    @Test func aCardYouSendBackTakesTheRoundThatWaits() async throws {
        let w = try await CIWorld.asked(try await .holding())
        await w.rest()
        let isReady = w.rounds.queue.isReady
        w.rounds.queue.isReady = { _ in false }
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.polled()
        expectEqual(w.rounds.queue.waitingTrigger(of: w.pr, kind: .request), .newWork)
        let one = try Rows.node("PRRT_1")
        #expect(await w.rounds.rework(w.pr, item: one, notes: "Only the first job."))
        try #require(w.rounds.queue.waitingTrigger(of: w.pr, kind: .request) == .rework)
        expectEqual(w.store.state.queue.map(\.pr), [w.pr])
        w.rounds.queue.isReady = isReady
        w.rounds.queue.wake()
        let round = try await w.roundRuns(typed: 1)
        expectEqual(try w.items().map { $0["id"] }, ["PRRT_1"])
        try w.does(AgentTurn(items: [Self.saysNo]))
        await w.show(.idle)
        await ended(round)
        expectEqual(w.question("PRRT_1")?.ask, .reply("They only read."))
        #expect(!w.handled.contains("PRRT_3"))
        await w.end()
    }

    // You send a card back while a round works on something else, and then stop that round. The
    // stop is for that round, so your card still gets its own.
    @Test func aStopLeavesTheCardYouSentBack() async throws {
        let w = try await CIWorld.asked(try await .holding())
        await w.rest()
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.polled()
        let round = try await w.roundRuns(typed: 1)
        expectEqual(try w.items().map { $0["id"] }, ["PRRT_3"])
        let one = try Rows.node("PRRT_1")
        #expect(await w.rounds.rework(w.pr, item: one, notes: "Only the first job."))
        let before = w.turns
        try await w.fails("stopped")
        await ended(round)
        #expect(w.heldItems.contains("PRRT_3"))
        // Claude Code stopped the session, so it does nothing any more.
        await w.show(.idle)
        try await w.goesOn(AgentTurn(items: [Self.saysNo]), from: before)
        expectEqual(w.question("PRRT_1")?.ask, .reply("They only read."))
        #expect(w.store.state.queue.isEmpty)
        #expect(w.heldItems.contains("PRRT_3") && !w.handled.contains("PRRT_3"))
        await w.end()
    }

    // Bifrost restarts in the turn of a card that you sent back. "No action" is still no answer to
    // it, and a proposal is.
    @Test func aCardYouSentBackStaysOneOverARestart() async throws {
        let w = try await CIWorld.asked(
            try await .holding(), config: ReviewsConfig(autoFix: false))
        await w.rest()
        let one = try Rows.node("PRRT_1")
        #expect(await w.rounds.rework(w.pr, item: one, notes: "Only the first job."))
        _ = try await w.roundRuns(typed: 1)
        try await w.restart()
        await w.show(.busy)
        await waitUntil { w.deps.clock.nextDeadline != nil }
        try w.does(AgentTurn(items: [AgentTurn.nothing("PRRT_1")]))
        await w.show(.idle)
        let settle = w.deps.clock.now.offset + RoundEnd.settle
        await waitUntil {
            w.deps.clock.nextDeadline?.offset == settle || w.prState.round?.phase != .running
        }
        try #require(w.prState.round?.phase == .running)
        #expect(!w.handled.contains("PRRT_1"))
        try w.does(AgentTurn(items: [Self.saysNo]))
        await w.rest()
        expectEqual(w.question("PRRT_1")?.ask, .reply("They only read."))
        #expect(!w.handled.contains("PRRT_1"))
        await w.end()
    }
    private static let saysNo = AgentTurn.proposes("PRRT_1", "reply", "They only read.")

    // The reviewer writes again under a card, and a round has taken it by the time you answer it
    // here. Your answer would be lost in what that round makes of it, so Bifrost doesn't take it.
    @Test func aCardThatARoundHasTakenTakesNoAnswer() async throws {
        let w = try await CIWorld.asked(try await .holding())
        await w.rest()
        w.threads[0].comments.append(
            WritesData.Comment(
                id: "PRRT_1r", login: "user-b", body: "Still not right.", at: Rows.at(-30)))
        let gate = TestGate()
        // The first diff is the one of the PR, and the second the one of the card's change.
        w.whenGit("diff", 2) { await gate.pass() }
        await w.polled()
        await gate.waitUntilHolding()
        let one = try Rows.node("PRRT_1")
        let round = try #require(w.prState.round)
        expectEqual(round.phase, .preparing)
        try #require(round.items[one] != nil)
        await expectEqual(w.rounds.rework(w.pr, item: one, notes: "Smaller."), false)
        await expectEqual(w.rounds.answerQuestions(w.pr, [one: .text("Smaller.")]), false)
        #expect(w.question("PRRT_1")?.answer == nil)
        gate.openAll()
        _ = try await w.roundRuns(typed: 1)
        let items = try w.items()
        expectEqual(items.map { $0["id"] }, ["PRRT_1"])
        expectEqual(items.first?["answer"], .null)
        await w.end()
    }

    // A token in a fix or in a reply waits for your eyes, and the rest of the round goes.
    @Test(arguments: ["lines", "message"])
    func whatMayBePrivateWaits(_ place: String) async throws {
        var turn = AgentTurn.fixes
        turn.items.append(AgentTurn.reply("PRRT_3", "Use \(Self.token)."))
        if place == "lines" { turn.files[Self.test] = CIWorld.lines(Self.token) } else {
            turn.message = "fix: use \(Self.token)"
        }
        let w = try await CIWorld.asked(try await .answeringThree(), turn, threads: Self.three)
        await w.rest()
        expectEqual(w.pushes, 0)
        expectEqual(w.branch, w.head)
        #expect(w.replies("PRRT_1").isEmpty)
        #expect(!w.isResolved("PRRT_1"))
        #expect(w.replies("PRRT_3").isEmpty)
        expectEqual(w.replies("PRRT_2"), ["It's fine as it is."])
        expectEqual(w.question("PRRT_3")?.mayHold, .token)
        expectEqual(w.question("PRRT_1")?.mayHold, .token)
        #expect(ProposalRules.applicable(w.prState, canEdit: { _ in true }).isEmpty)
        await w.end()
    }

    // Nobody can say what's in a fix that git can't show, so it doesn't go.
    @Test func aFixThatCannotBeReadStaysHere() async throws {
        let w = try await CIWorld.asked(try await .answering(), .fixes) {
            $0.breakGit("--src-prefix=a/")
        }
        await w.rest()
        expectEqual(w.pushes, 0)
        expectEqual(w.branch, w.head)
        #expect(w.replies("PRRT_1").isEmpty)
        #expect(w.heldItems.contains("PRRT_1"))
        #expect(w.prState.lastError != nil)
        await w.end()
    }

    // Somebody finished the conversation, or pushed a change to the same lines, while the agent
    // worked: nobody knows that the fix still fits, so it's kept and doesn't go.
    @Test(arguments: ["resolved", "pushed"])
    func aFixThatTheWorldOvertookIsKept(_ how: String) async throws {
        let w = try await CIWorld.asked(try await .answering(), .fixes) { w in
            if how == "resolved" { w.threads[0].resolved = true } else { w.land(w.commits.person) }
        }
        let before = w.branch
        await w.rest()
        expectEqual(w.branch, before)
        #expect(w.replies("PRRT_1").isEmpty)
        expectEqual(w.replies("PRRT_2"), ["It's fine as it is."])
        let held = try #require(w.change("PRRT_1"))
        await expectEqual(w.heldRefs(), [HeldRef(number: 7, commit: held.commit).name])
        expectEqual(w.question("PRRT_1")?.isQuiet, how == "resolved")
        expectEqual(w.notices.values.count, how == "resolved" ? 0 : 1)
        await expectEqual(w.changesInCopy(), "")
        await w.end()
    }

    // MARK: - GitHub or git says no

    // GitHub takes no push of the fix, so it's on a card, and one click sends it later with no new
    // turn of the agent. The other answer went at once.
    @Test func aFixThatGitHubRefusesGoesWithOneClick() async throws {
        let w = try await CIWorld.asked(try await .answering(), .fixes) { w in
            try w.refusePushes(true)
            try w.save("mine\n", at: "notes.txt")
        }
        await w.rest()
        expectEqual(w.branch, w.head)
        #expect(w.replies("PRRT_1").isEmpty)
        expectEqual(w.replies("PRRT_2"), ["It's fine as it is."])
        #expect(w.change("PRRT_1") != nil)
        expectEqual(w.notices.values.count, 1)
        // The fix is on the card and not in the copy any more, and your file is.
        await expectEqual(w.changesInCopy(), "?? notes.txt")
        await expectEqual(w.ask(["rev-parse", "HEAD"], in: .copy), w.head.hex)
        try w.refusePushes(false)
        let one = try Rows.node("PRRT_1")
        let end = await w.rounds.applyProposals(w.pr, items: [one])[one]
        await w.rest()
        #expect(w.branch != w.head, "\(String(describing: end))")
        expectEqual(w.replies("PRRT_1"), [w.fixedBy])
        #expect(w.isResolved("PRRT_1"))
        expectEqual(w.turns, 0)
        #expect(w.prState.questions.isEmpty)
        await w.end()
    }

    // You had the last word in a conversation and click Address comments, so you want it done after
    // all. A word of yours from after that click still stops it.
    @Test(arguments: [false, true])
    func aFixGoesUnlessYouAnsweredSinceTheClick(answers: Bool) async throws {
        func mine(_ id: String, _ minutes: Double) -> WritesData.Comment {
            WritesData.Comment(
                id: id, login: Rows.viewer, body: "Let me think.", at: Rows.at(minutes))
        }
        let threads = [WritesData.thread("PRRT_1", replies: [mine("PRRC_M", -60)])]
        let w = try await CIWorld.asked(try await .commented(), threads: threads)
        await w.rest()
        await w.rounds.handle(w.pr, copilot: false)
        let round = try await w.roundRuns()
        var turn = AgentTurn.fixes
        turn.items = [AgentTurn.fixed("PRRT_1")]
        try w.does(turn)
        if answers { w.threads[0].comments.append(mine("PRRC_N", 5)) }
        await w.show(.idle)
        await ended(round)
        await w.rest()
        expectEqual(w.pushes, answers ? 0 : 1)
        expectEqual(
            w.replies("PRRT_1"), ["Let me think.", answers ? "Let me think." : w.fixedBy])
        expectEqual(w.isResolved("PRRT_1"), !answers)
        await w.end()
    }

    // The agent left a server running, which would keep every later round out of the session. It's
    // stopped once the round is over, and the next round goes on in it. One that's open in the PR
    // Workspace, or whose PR has a question for you, stays.
    @Test(arguments: ["", "open", "a question"])
    func aCommandThatARoundLeftGoesWithTheSession(_ keeps: String) async throws {
        let stop = ["stop", "abcdef12"]
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        if keeps == "open" { w.rounds.sessions.show(CIWorld.session) }
        try w.does(keeps == "a question" ? .holds : .fixes)
        await w.leavesACommand()
        await ended(round)
        #expect(w.prState.lastError == nil)
        guard keeps.isEmpty else {
            await w.rest()
            #expect(!w.deps.calls.claudeRuns.contains(stop))
            return await w.end()
        }
        await w.sessionParks()
        await w.rounds.sessions.waitForEnd()
        expectEqual(w.deps.calls.claudeRuns.count { $0 == stop }, 1)
        await w.end()
    }

    // The card kept the session up, with the server that the agent left running in it. Your notes
    // are a reason to stop it, and the round goes on in the same session. When it can't be stopped
    // the row says that it's busy, and Try again still has your words.
    @Test(arguments: [true, false])
    func yourNotesGoOnWhereACommandRuns(stops: Bool) async throws {
        let w = try await CIWorld.asked(
            try await .holding(), config: ReviewsConfig(autoFix: false)
        ) { $0.resumesWhatItStops() }
        await w.rest()
        await w.leavesACommand()
        await w.pollEnds()
        #expect(w.deps.calls.claudeRuns.isEmpty)
        let one = try Rows.node("PRRT_1")
        if !stops {
            w.deps.calls.answerAlive { _ in true }
            let row = w.deps.lists.active
            w.deps.calls.answerClaude { _ in ExecResult(.exited(0)) }
            #expect(await w.rounds.rework(w.pr, item: one, notes: "Smaller."))
            let end = w.deps.clock.now.offset + SessionActions.deleteEndWait
            await waitUntil { w.deps.clock.nextDeadline?.offset == end }
            w.deps.clock.advance(by: SessionActions.deleteEndWait)
            await w.rest()
            expectEqual(w.prState.lastError, RoundFailure.sessionBusy.message(for: .request))
            expectEqual(w.question("PRRT_1")?.answer, "Smaller.")
            expectEqual(w.turns, 0)
            expectEqual(w.deps.lists.active, row)
            w.deps.calls.answerAlive { _ in false }
            w.resumesWhatItStops()
            await w.rounds.tryAgain(w.pr)
        } else {
            #expect(await w.rounds.rework(w.pr, item: one, notes: "Smaller."))
        }
        await w.isStopped(times: stops ? 1 : 2)
        let round = try await w.roundRuns()
        let resumed = w.deps.calls.claudeRuns.last { $0.first == "--bg" }
        expectEqual(resumed?.dropFirst().first, "--resume")
        let item = try w.items().first { $0["id"] == "PRRT_1" }
        expectEqual(item?["answer"], "Smaller.")
        try w.does(
            AgentTurn(
                files: [AgentTurn.workflow: "permissions: {}\n"],
                items: [AgentTurn.holds("PRRT_1", [AgentTurn.workflow])]))
        await w.show(.idle)
        await ended(round)
        #expect(w.prState.lastError == nil && w.change("PRRT_1") != nil)
        await w.end()
    }

    // GitHub goes away while the round sends its reply, with a question of the agent on its card by
    // then. You hear of the question all the same.
    @Test func aQuestionIsHeardWhenTheWritesStop() async throws {
        let plan = Steps.Plan(
            step: .first("write addPullRequestReviewThreadReply"), cut: .down(landed: false))
        let turn = AgentTurn(items: [AgentTurn.asks("PRRT_1"), AgentTurn.reply("PRRT_2")])
        let w = try await CIWorld.asked(try await .answering(), turn, plan: plan)
        await w.rest()
        #expect(w.prState.outbox != nil && w.prState.lastError != nil)
        expectEqual(w.notices.values, [.needsYou(w.pr, questions: 1)])
        await w.end()
    }

    // git can't make the commit of a change that waits for you, so its conversation waits for a
    // click and the row says why, also when the writes of the round stop as well.
    @Test(arguments: [false, true])
    func aChangeThatCantBeKeptIsOnTheRow(writesStop: Bool) async throws {
        let plan = Steps.Plan(
            step: .first("write addPullRequestReviewThreadReply"), cut: .down(landed: false))
        let w = try await CIWorld.asked(
            try await .answering(), .holds, plan: writesStop ? plan : nil
        ) { $0.breakGit("commit-tree") }
        await w.rest()
        let why = ProposalTexts.heldNotKept(ProposalTexts.eventLogDetails)
        let shown = try #require(w.prState.lastError)
        #expect(shown.hasSuffix(why))
        expectEqual(shown == why, !writesStop)
        expectEqual(w.heldItems, ["PRRT_1"])
        expectEqual(w.prState.waiting?.files, writesStop ? nil : [AgentTurn.workflow])
        expectEqual(w.prState.outbox != nil, writesStop)
        expectEqual(w.read(AgentTurn.workflow), "permissions: read-all\n")
        await w.end()
    }

    // The pull request closes just as the agent finishes. Nothing goes out, and its work stays in
    // the copy, as it does when the close comes first.
    @Test func aCloseAfterTheTurnKeepsTheWork() async throws {
        let w = try await CIWorld.asked(try await .answering(), .fixes) { $0.hub.state = "CLOSED" }
        await w.rest()
        #expect(w.prState.round == nil && w.writes.isEmpty)
        expectEqual(w.pushes, 0)
        expectEqual(w.read(Self.test), Self.fixed)
        await w.end()
    }

    // You click Stop session while Bifrost keeps the change of a round that's just over. Nothing of
    // it goes, and nothing is left for your next click to send.
    @Test func aStopWhileTheChangesAreKeptSendsNothing() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        try w.does(.holds)
        let stops = Recorder<Task<Void, Never>>()
        w.whenGit("commit-tree") { @MainActor [weak w] in
            guard let w else { return }
            stops.record(Task { await w.rounds.stopSession(w.pr) })
            await waitUntil { w.rounds.queue.halt(of: w.pr) == .userStop }
        }
        await w.show(.idle)
        await w.sessionParks()
        await ended(try #require(stops.values.first))
        await ended(round)
        await w.rest()
        #expect(w.prState.outbox == nil)
        #expect(w.prState.lastError != nil)
        expectEqual(w.heldItems, ["PRRT_1", "PRRT_2"])
        #expect(w.prState.questions.isEmpty)
        #expect(w.writes.isEmpty)
        await w.end()
    }

    // Address comments waits in the queue while an Apply stops in its push. That click came first,
    // so it doesn't send the push again. The change goes back on its card and the round goes on.
    @Test func aClickFromBeforeAPushDoesntRepeatIt() async throws {
        let plan = Steps.Plan(step: .first("git push"), cut: .down(landed: false))
        let w = try await CIWorld.asked(
            try await .holding(), config: ReviewsConfig(autoFix: false), plan: plan)
        await w.rest()
        w.threads.append(WritesData.thread("PRRT_3"))
        let (one, held) = (try Rows.node("PRRT_1"), try #require(w.change("PRRT_1")))
        let isReady = w.rounds.queue.isReady
        w.rounds.queue.isReady = { _ in false }
        await w.rounds.handle(w.pr, copilot: false)
        let end = await w.rounds.applyProposals(w.pr, items: [one])[one]
        expectEqual(
            w.prState.outbox?.posts.first { $0.id == OutboxRules.pushID }?.state, .sending,
            "The Apply ended with \(String(describing: end))")
        w.steps.isDown = false
        w.rounds.queue.isReady = isReady
        w.rounds.queue.wake()
        _ = try await w.roundRuns(typed: 1)
        expectEqual(w.pushes, 1)
        expectEqual(w.branch, w.head)
        #expect(w.writes.isEmpty)
        #expect(w.prState.outbox == nil)
        expectEqual(w.change("PRRT_1"), held)
        expectEqual(w.question("PRRT_1")?.line?.hasPrefix(ProposalTexts.notOnBranch), true)
        await w.end()
    }

    // Bifrost never commits in a repository with a submodule. The agent hears of it first, and when
    // it changes a file all the same, the file stays for you to look at.
    @Test func aRepositoryWithASubmoduleGetsOnlyItsReplies() async throws {
        let w = try await CIWorld.asked(try await .commented())
        await w.rest()
        let sub = try await w.submodule()
        w.land(sub)
        let round = try await w.roundRuns()
        expectEqual(try w.input()["canCommit"], false)
        try w.does(.fixes)
        await w.show(.idle)
        await ended(round)
        await w.rest()
        expectEqual(w.branch, sub)
        expectEqual(w.replies("PRRT_2"), ["It's fine as it is."])
        #expect(w.replies("PRRT_1").isEmpty)
        expectEqual(w.heldItems, ["PRRT_1"])
        expectEqual(w.prState.waiting?.files, [Self.test])
        #expect(w.prState.outbox == nil)
        // No later round or start takes it. You can.
        w.threads.append(WritesData.thread("PRRT_3"))
        await w.pollEnds()
        try await w.restart()
        await w.pollEnds()
        expectEqual(w.read(Self.test), Self.fixed)
        await expectEqual(w.rounds.changesToDiscard(w.pr), .files([Self.test]))
        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
        expectEqual(w.read(Self.test), CIWorld.lines("feat"))
        await w.end()
    }

    // GitHub never answered the push, so everything that says "Fixed by" waits. Don't send the rest
    // lets it go, and nothing more is sent.
    @Test func dontSendTheRestSendsNothing() async throws {
        let plan = Steps.Plan(step: .first("git push"), cut: .down(landed: false))
        let w = try await CIWorld.asked(try await .answering(), .fixes, plan: plan)
        await w.rest()
        w.steps.isDown = false
        #expect(w.prState.outbox != nil)
        #expect(w.prState.lastError != nil)
        #expect(await w.starts() == nil)
        await w.rest()
        let (writes, pushes) = (w.writes, w.pushes)
        await w.rounds.dropOutbox(w.pr, click: UserClick())
        #expect(w.prState.outbox == nil)
        #expect(w.heldItems.contains("PRRT_1"))
        #expect(await w.starts() == nil)
        expectEqual(w.writes, writes)
        expectEqual(w.pushes, pushes)
        expectEqual(w.branch, w.head)
        await w.end()
    }

    // Try again sends what an earlier round left before anything else, and nothing stops those
    // writes halfway: not Stop, not a merge, not Remove all clones.
    @Test(arguments: ["stop", "merge", "remove"])
    func whatBeganToGoIsSentToItsEnd(_ halt: String) async throws {
        let plan = Steps.Plan(
            step: .first("write addPullRequestReviewThreadReply"), cut: .down(landed: false))
        let turn = AgentTurn(items: [AgentTurn.reply("PRRT_1"), AgentTurn.reply("PRRT_2")])
        let w = try await CIWorld.asked(try await .answering(), turn, plan: plan)
        await w.rest()
        w.steps.isDown = false
        #expect(w.prState.outbox != nil)
        var (stop, removal): (Task<Void, Never>?, Task<String?, Never>?)
        var isHalted = false
        w.wrote = { [weak w] _ in
            guard let w, !isHalted else { return }
            isHalted = true
            switch halt {
            case "stop": stop = Task { await w.rounds.stopSession(w.pr) }
            case "merge":
                w.hub.state = "MERGED"
                w.rounds.afterPoll(Rows.answer(mine: []))
                w.hub.state = "OPEN"
            default:
                // Another round of the PR waits, and only that one goes.
                w.rounds.queue.add(QueuedJob(pr: w.pr, kind: .conflict, since: Rows.now))
                removal = Task { await w.rounds.removeAll { nil } }
                await waitUntil { w.rounds.queue.waiting.isEmpty }
            }
        }
        await w.rounds.tryAgain(w.pr)
        await ended(try #require(w.rounds.queue.task(of: w.pr)))
        if halt == "stop" { await w.sessionParks() }
        await ended(stop)
        _ = await removal?.value
        #expect(isHalted)
        for item in ["PRRT_1", "PRRT_2"] {
            expectEqual(w.replies(item), ["It's fine as it is."], "\(item)")
            #expect(w.isResolved(item), "\(item)")
        }
        #expect(w.prState.outbox == nil)
        expectEqual(w.turns, 0)
        await w.end()
    }

    // MARK: - The turn ends badly

    // Nothing goes out, the items wait for a click, and no poll starts it again. The row says why,
    // or offers to discard what the agent left in the copy, as no round starts over that.
    @Test(arguments: [
        ("too long", "The session took more than 30 minutes."),
        ("a prompt", "The session stopped to ask for something."),
        ("gone", "The session went away before it finished."),
        ("no result", "The session ended without a result."),
        ("a bad result", "Bifrost couldn't use the session's result (a missing item)."),
        ("stopped", nil),
        ("no start", "Claude Code reported a problem: No such model."),
    ])
    func aRoundThatFailsWaitsForAClick(_ how: String, why: String?) async throws {
        let w = try await CIWorld.asked(try await .commented())
        if how == "no start" {
            w.deps.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "No such model.") }
            await w.pollEnds()
        } else {
            let round = try await w.roundRuns()
            try w.does(.fixes, resultToo: false)
            try await w.fails(how)
            await ended(round)
        }
        #expect(w.writes.isEmpty)
        expectEqual(w.pushes, 0)
        expectEqual(w.branch, w.head)
        expectEqual(w.heldItems, ["PRRT_1", "PRRT_2"])
        #expect(w.prState.questions.isEmpty)
        #expect(w.notices.values.isEmpty)
        // The Event log says why, but for a stop, which was you.
        expectEqual(
            w.events.values,
            why.map { ["Huginn's work on the comments of \(w.pr.text) failed. \($0)"] } ?? [])
        let turns = w.turns
        let isClean = how == "no start"
        expectEqual(w.prState.waiting?.files, isClean ? nil : [Self.test])
        expectEqual(w.prState.waiting?.kind, isClean ? nil : .unpushedRequest)
        await isOver(w, error: isClean)
        await w.rest()
        expectEqual(w.turns, turns)
        // A click takes them again.
        await w.rounds.tryAgain(w.pr)
        #expect(w.prState.lastError == nil)
        #expect(w.prState.round != nil || !w.store.state.queue.isEmpty)
        await w.end()
    }

    // MARK: - No turn at all

    // GitHub says that there's nothing for Bifrost to do here by now, so no agent starts.
    @Test(arguments: ["closed", "merged", "somebody else's", "a fork", "resolved"])
    func aRoundThatHasNothingToDoStartsNoAgent(_ how: String) async throws {
        let w = try await CIWorld.asked(try await .commented())
        await w.rest()
        // The poll was a moment earlier, when it was all still open and yours.
        let poll = w.poll
        w.rounds.answer = { poll }
        switch how {
        case "closed": w.hub.state = "CLOSED"
        case "merged": w.hub.state = "MERGED"
        case "somebody else's": w.hub.author = "user-b"
        case "a fork": w.hub.isFork = true
        default: for index in w.threads.indices { w.threads[index].resolved = true }
        }
        await w.rounds.handle(w.pr, copilot: false)
        await w.rest()
        expectEqual(w.turns, 0)
        #expect(w.writes.isEmpty)
        #expect(w.prState.round == nil)
        // The click is still there for a PR that opens again.
        expectEqual(w.prState.handleOlder, ["closed", "merged"].contains(how))
        expectEqual(w.prState.lastError != nil, ["somebody else's", "a fork"].contains(how))
        await w.end()
    }

    // GitHub doesn't answer, so no poll asks again for a while. A click doesn't wait, and nor does
    // the first poll after that while.
    @Test func aReadThatFailsIsTriedNowAndThen() async throws {
        let w = try await CIWorld.asked(try await .commented())
        await w.rest()
        let poll = w.poll
        w.rounds.answer = { poll }
        w.hub.isDown = true
        func reads() -> Int { w.github.calls.count { $0 == .read(RequestQueries.contextName) } }
        func polls(after minutes: Int = 0) async throws {
            if minutes > 0 { try await w.pass(.seconds(minutes * 60)) }
            w.rounds.afterPoll(poll)
            await w.rest()
        }
        try await polls()
        expectEqual(reads(), 1)
        #expect(w.prState.lastError != nil)
        #expect(w.prState.held.isEmpty)
        try await polls()
        try await polls(after: 14)
        expectEqual(reads(), 1)
        await w.rounds.tryAgain(w.pr)
        await w.rest()
        expectEqual(reads(), 2)
        try await polls(after: 14)
        expectEqual(reads(), 2)
        try await polls(after: 1)
        expectEqual(reads(), 3)
        expectEqual(w.turns, 0)
        await w.end()
    }

    // GitHub doesn't answer right after the turn. The round asks again before it gives up on the
    // agent's work.
    @Test(arguments: [2, 3])
    func aReadAfterTheTurnIsTriedAgain(failures: Int) async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        let answers = w.github.onQuery
        var left = failures
        w.github.onQuery = { query in
            guard query.name == RequestQueries.contextName, left > 0 else { return answers?(query) }
            left -= 1
            return .failure(.timedOut)
        }
        try w.does(.fixes)
        await w.show(.idle)
        await ended(round)
        expectEqual(left, 0)
        let isRead = failures < 3
        expectEqual(w.pushes, isRead ? 1 : 0)
        expectEqual(w.prState.lastError == nil, isRead)
        expectEqual(w.heldItems.isEmpty, isRead)
        await w.end()
    }

    // The same when git can't say what's in the copy.
    @Test(arguments: [1, 3])
    func aCopyThatCantBeReadIsTriedAgain(failures: Int) async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        w.breakGit("status", times: failures)
        try w.does(.fixes)
        await w.show(.idle)
        await ended(round)
        let isRead = failures < 3
        expectEqual(w.pushes, isRead ? 1 : 0)
        expectEqual(w.prState.lastError == nil, isRead)
        #expect(w.prState.waiting == nil)
        await w.end()
    }

    // GitHub gave only part of a long list, and the rest may have an answer that's there already.
    // So nothing's done, and what Bifrost knows of waits for you.
    @Test func aCutListStartsNothing() async throws {
        let w = try await CIWorld.asked(try await .commented())
        await w.rest()
        let answers = w.github.onQuery
        w.github.onQuery = { query in
            let answer = answers?(query)
            guard query.name == RequestQueries.contextName, let answer else { return answer }
            return WritesData.together([
                answer, .success(WritesData.threads(CIWorld.two, cut: true)),
            ])
        }
        await w.rounds.handle(w.pr, copilot: false)
        await w.rest()
        expectEqual(w.turns, 0)
        #expect(w.writes.isEmpty)
        expectEqual(w.heldItems.sorted(), ["PRRT_1", "PRRT_2"])
        #expect(!w.prState.handleOlder)
        #expect(w.prState.checkedAt != nil)
        await isOver(w, error: true)
        await w.end()
    }

    // With the setting off a poll starts nothing, and Address comments still takes them all.
    @Test func withTheSettingOffOnlyYourClickStartsARound() async throws {
        let w = try await CIWorld.asked(
            try await .commented(), config: ReviewsConfig(autoFix: false))
        #expect(await w.starts() == nil)
        await w.rounds.handle(w.pr, copilot: false)
        #expect(w.prState.handleOlder)
        let round = try await w.roundRuns()
        #expect(!w.prState.handleOlder)
        try w.does(.fixes)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.handled, ["PRRT_1", "PRRT_2"])
        await isOver(w)
        await w.end()
    }

    // You click again while the round still waits for its turn. That's one round, not two.
    @Test func aSecondClickAddsNoRound() async throws {
        let w = try await CIWorld.asked(
            try await .commented(), config: ReviewsConfig(autoFix: false))
        await w.rest()
        let isReady = w.rounds.queue.isReady
        w.rounds.queue.isReady = { _ in false }
        for _ in 1...2 { await w.rounds.handle(w.pr, copilot: false) }
        expectEqual(w.store.state.queue.map(\.pr), [w.pr])
        w.rounds.queue.isReady = isReady
        w.rounds.queue.wake()
        try await w.round(AgentTurn(items: ["PRRT_1", "PRRT_2"].map(AgentTurn.nothing)))
        #expect(w.store.state.queue.isEmpty)
        await isOver(w)
        await w.end()
    }

    // The file doesn't say who asked for a round that waits, but the state does. So what you asked
    // for still goes before an older one of Bifrost's own after a restart.
    @Test func whatYouAskedForGoesFirstAfterARestart() async throws {
        let prs = try [21, 22, 23].map { try ReviewData.pr("Owner-A/Repo-A#\($0)") }
        let w = try await CIWorld.asked(try await .commented()) { w in
            await w.store.update { state in
                for pr in prs { state.prs[pr] = PRState() }
                state.prs[prs[1]]?.resolveNow = true
                state.queue = [
                    QueueEntry(pr: prs[0], kind: .conflict, at: Rows.at(-30)),
                    QueueEntry(pr: prs[1], kind: .conflict, at: Rows.at(-20)),
                    QueueEntry(pr: prs[2], kind: .review, at: Rows.at(-10)),
                ]
            }
            // There's no poll yet, so they all wait.
            w.rounds.start()
            expectEqual(w.rounds.queue.waiting, [prs[1], prs[2], prs[0]])
            w.rounds.stop()
        }
        await w.end()
    }

    // A check that a closed folder stopped doesn't stop a good fix, but the row says so until a
    // round has nothing to say, and the next agent hears of the folder.
    @Test func aCheckThatCouldNotRunIsOnTheRow() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        func refusedBefore() throws -> JSONValue? {
            let data = try Data(contentsOf: try #require(w.files).file("access", "json"))
            return try JSONDecoder().decode(JSONValue.self, from: data).object?["refusedBefore"]
        }
        expectEqual(try refusedBefore(), [])
        try w.wasRefused("cat: \(w.root)/.foo/a: Operation not permitted")
        var turn = AgentTurn.fixes
        turn.checks = "blocked"
        turn.extra["couldNotRun"] = [["check": "make test", "path": .string(w.root + "/.foo/a")]]
        try w.does(turn)
        await w.show(.idle)
        await ended(round)
        await w.rest()
        expectEqual(w.pushes, 1)
        expectEqual(w.prState.checksNote?.refused, [RefusedPlace(w.root + "/.foo", .closed)])
        #expect(w.prState.checksNote?.tip != nil)
        // CI on the fix says more than the note once it's passed, and it hasn't yet.
        w.later = .running
        #expect(Rows.mine(w.poll, w.store.state).first?.checks != nil)
        w.threads.append(WritesData.thread("PRRT_3"))
        let next = try await w.roundRuns(typed: 1)
        expectEqual(try refusedBefore(), ["~/.foo"])
        try w.does(AgentTurn(items: [AgentTurn.nothing("PRRT_3")]))
        await w.show(.idle)
        await ended(next)
        #expect(Rows.mine(w.poll, w.store.state).first?.checks == nil)
        expectEqual(w.prState.checksNote?.refused.count, 1)
        await w.end()
    }
}
