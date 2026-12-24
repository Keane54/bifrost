// CI rounds from end to end on a real git (docs/behaviour/reviews.md, "My PRs"). The rules have
// their own tables (CIRoundRuleTests, CIRoundEndTests), so a journey is here for one of two
// reasons: only the real thing shows it, such as what git makes of a rename or what becomes of a
// person's file in the copy, or it shows that the round asks a rule at all and does what it says.
import BifrostFoundation
import BifrostSessions
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("CI rounds from end to end", .timeLimit(.minutes(3)), .tags(.realProcess))
struct CIRoundJourneyTests {
    private static let test = CIWorld.test, app = CIWorld.app
    private static let again = Hub(jobs: [Hub.Job(id: 201, run: 9001)])

    // MARK: - From a poll to the branch

    // Two failures in a row each get a fix, the second in the session that's there. The re-run goes
    // too, and then only a question is left.
    @Test func eachFailureGetsAFixUntilTheBudgetIsGone() async throws {
        let w = try await CIWorld(try await .fresh(), coAuthor: true)
        let first = try await w.roundRuns()
        let files = try #require(w.files)
        #expect(w.deps.calls.claudeRuns.first?.last == PRSessionArgs.ciPrompt(files.input))
        let input = try w.input()
        #expect(input["allowed"] == ["fix", "retry"] && input["answer"] == .null)
        #expect(input["failed"]?.array?.compactMap { $0.object?["name"] } == ["test", "lint"])
        let log = CIInput.Files.log(files, job: try #require(JobID(101)))
        #expect(try String(contentsOf: log, encoding: .utf8).contains("line eleven is wrong"))
        #expect(w.read(Self.test) == CIWorld.lines("feat"))
        try w.works(.fixesTest)
        await w.show(.idle)
        await ended(first)
        let fix = w.branch, identity = try #require(GitTestRepo.identity)
        #expect(
            await w.ask(["log", "--format=%P %an %s %G?", "\(w.head.hex)..feat"])
                == "\(w.head.hex) \(identity.name) \(CIWorld.message) N")
        #expect(await w.ask(["show", "feat:" + Self.test]) + "\n" == CIWorld.lines("fixed"))
        #expect(w.mark?.chain == [w.head, fix] && w.mark?.fixes == 1)
        #expect(
            await w.ask(["log", "-1", "--format=%B", "feat"])
                == CIWorld.message + "\n\n" + CoAuthor(w.config.requestModel).trailer)
        #expect(w.polls.values.count == 1 && w.notices.values.isEmpty && w.events.values.isEmpty)

        w.later = Self.again
        try await w.round(.fixes([Self.test: Data(CIWorld.lines("again").utf8)]), typed: 1)
        #expect(w.mark?.chain == [w.head, fix, w.branch] && w.mark?.fixes == 2)
        w.later = Hub(jobs: [Hub.Job(id: 102, run: 9003)])
        let third = try await w.roundRuns(typed: 2)
        #expect(try w.input()["allowed"] == ["retry"])
        try w.works(.reruns)
        await w.show(.idle)
        await ended(third)
        #expect(w.reruns == [9003] && w.mark?.retries == 1)
        w.later = Hub(jobs: [Hub.Job(id: 103, run: 9004)])
        await w.pollEnds()
        #expect(w.mark?.question?.text == CIStop.limits.question && w.turns == 3)
        #expect(w.notices.values == [.needsYou(w.pr, questions: 1)])
        #expect(await w.starts() == nil)
        await w.end()
    }

    // A log over the limit goes in cut, and one that GitHub doesn't give is named as missing.
    @Test func theAgentHearsWhatsWrongWithALog() async throws {
        let w = try await CIWorld(try await .fresh())
        let line = String(repeating: "x", count: 99) + "\n"
        w.github.answers["job-log 101"] = .success(Data(String(repeating: line, count: 2_100).utf8))
        w.github.answers["job-log 102"] = nil
        _ = try await w.roundRuns()
        let file = CIInput.Files.log(try #require(w.files), job: try #require(JobID(101)))
        let log = try String(contentsOf: file, encoding: .utf8)
        #expect(log.hasPrefix(CILog.cutNote))
        #expect(log.utf8.count <= CILog.keptBytes + CILog.cutNote.utf8.count)
        let failed = try #require(try w.input()["failed"]?.array).compactMap(\.object)
        #expect(failed.first?["logCut"] == .bool(true))
        #expect(failed.last?["logMissing"] == "gone" && failed.last?["log"] == .null)
        await w.end()
    }

    // Bifrost couldn't read all it had written down about the PR, so the budget counts as spent.
    @Test func aRecordInDoubtSpendsTheBudget() async throws {
        let w = try await CIWorld(try await .asked())
        let pr = w.pr
        await w.store.update { state in
            state.prs[pr]?.ci = nil
            state.prs[pr]?.markInDoubt = true
        }
        await w.pollEnds()
        #expect(w.mark?.question?.text == CIStop.limits.question && w.turns == 0)
        #expect(!w.prState.markInDoubt)
        await w.end()
    }

    // The poll is behind GitHub: the round reads the head again before it does anything, and then
    // leaves that failure alone for a while.
    @Test func aRoundGoesByAFreshRead() async throws {
        let w = try await CIWorld(try await .held())
        #expect(await w.rounds.answerQuestions(w.pr, [CIHold.item: .handleMyself]))
        w.land(w.commits.person)
        w.later = Hub()
        let poll = w.poll
        w.later.rollup = "PENDING"
        w.rounds.afterPoll(poll)
        #expect(!w.isAtRest)
        await w.rest()
        #expect(w.turns == 0 && w.prState.round == nil && w.mark?.question == nil)
        w.rounds.afterPoll(poll)
        #expect(w.isAtRest)
        await w.rest()
        try await w.clock.sleep(for: WorkRule.readRetry + .seconds(1))
        w.rounds.afterPoll(poll)
        #expect(!w.isAtRest)
        await w.end()
    }

    // The poll reads the state of the PR itself while the round makes its last read, and doesn't
    // take the round away under it.
    @Test(arguments: ["CLOSED", "MERGED"])
    func aPRThatEndsLetsTheRoundEndItself(_ state: String) async throws {
        var hub = Hub()
        hub.state = state
        let w = try await CIWorld(try await .running(), turn: .fixesTest, hub: hub) { w in
            w.github.onRead = { [weak w] name in
                guard let w, name == HeadQueries.name else { return }
                w.github.onRead = nil
                await w.pollWithoutThePR()
            }
        }
        await w.rest()
        #expect(w.github.onRead == nil && w.branch == w.head && w.prState.round == nil)
        #expect((w.held?.question.outOfDate == true) == (state == "CLOSED"))
        await w.pollWithoutThePR()
        #expect((w.read(Self.test) != nil) == (state == "CLOSED"))
        await w.end()
    }

    // Writes of another round wait, and their fix can be in the copy, so nothing touches it. The
    // answer is there for the round after them.
    @Test func aRoundWaitsForWritesThatWait() async throws {
        let w = try await CIWorld(try await .asked())
        let (pr, head) = (w.pr, w.head)
        let item = try #require(NodeID("PRRT_4"))
        await w.store.update { state in
            state.prs[pr]?.outbox = Outbox(
                headSHA: head, mergeBase: head, startedAt: Rows.now, seen: [:],
                posts: [OutboxPost(id: "1", state: .todo, write: .resolve(item: item))])
        }
        #expect(await w.rounds.answerCI(pr, .text("Fix the test.")))
        await w.rest()
        #expect(w.turns == 0 && w.mark?.question?.answer == "Fix the test.")
        #expect(w.prState.outbox != nil && w.github.calls.isEmpty)
        await w.end()
    }

    // MARK: - Questions and answers

    // The answer goes to the same session with the question, and lets the round fix it.
    @Test func anAnswerGoesToTheAgent() async throws {
        let w = try await CIWorld(try await .asked())
        #expect(w.mark?.question?.text == "Is it down?" && w.mark?.question?.byClaude == true)
        #expect(w.rounds.ciQuestion(of: w.pr) != nil)
        #expect(await w.starts() == nil)
        w.fixesCI(false)
        #expect(w.rounds.ciQuestion(of: w.pr) == nil)
        #expect(await !w.rounds.answerCI(w.pr, .text("Yes.")))
        w.fixesCI(true)
        await w.store.update { $0.ciConsent = nil }
        #expect(w.rounds.ciQuestion(of: w.pr) == nil)
        #expect(await !w.rounds.answerCI(w.pr, .text("Yes.")))
        await w.store.update { $0.consentToCIFix() }
        for text in ["   ", String(repeating: "a", count: Question.maxAnswer + 1)] {
            #expect(await !w.rounds.answerCI(w.pr, .text(text)))
        }
        #expect(await w.rounds.answerCI(w.pr, .text(" Fix the test. ")))
        let round = try await w.roundRuns(typed: 1)
        #expect(
            try w.input()["answer"] == ["question": "Is it down?", "answer": "Fix the test."])
        try w.works(.fixesTest)
        await w.show(.idle)
        await ended(round)
        #expect(w.branch != w.head && w.mark?.question == nil && w.mark?.fixes == 1)
        await w.end()
    }

    // The checks pass, so there's nothing to ask any more, nor to work on with an answer that was
    // waiting for the next failure.
    @Test func aPassEndsTheQuestion() async throws {
        for answered in [false, true] {
            let w = try await CIWorld(try await .asked(), hub: .running)
            if answered { #expect(await w.rounds.answerCI(w.pr, .text("Fix the test."))) }
            await w.rest()
            #expect(w.turns == 0 && w.mark?.question != nil)
            w.hub = .passed
            #expect(await w.starts() == nil)
            #expect(w.mark?.question == nil && w.mark?.chain == [w.head])
            await w.end()
        }
    }

    @Test func aHeadYouHandleStartsNoRound() async throws {
        let w = try await CIWorld(try await .asked())
        #expect(await w.rounds.answerCI(w.pr, .handleMyself))
        w.hub = Self.again
        #expect(w.mark?.question == nil)
        #expect(await w.starts() == nil)
        await w.end()
    }

    // A round that fails says why on the card, and Try again gives the agent what you typed.
    @Test func tryAgainSendsYourAnswerOnceMore() async throws {
        let w = try await CIWorld(try await .asked())
        w.breakGit("fetch")
        #expect(await w.rounds.answerCI(w.pr, .text("Fix the test.")))
        await w.rest()
        #expect(w.mark?.question?.step == .again && w.turns == 0)
        #expect(await w.starts() == nil)
        w.breakGit(nil)
        #expect(await w.rounds.retryCI(w.pr))
        _ = try await w.roundRuns(typed: 1)
        #expect(try w.input()["answer"]?.object?["answer"] == "Fix the test.")
        await w.end()
    }

    // MARK: - The checks before the push

    // What the round asks once the fix is ready, and what it does about each answer.
    @Test(arguments: ["passed", "running", "down", "merged", "off"])
    func aFixThatIsntPlainlyNeededIsntPushed(_ now: String) async throws {
        var hub = now == "passed" ? Hub.passed : now == "running" ? .running : Hub()
        hub.isDown = now == "down"
        if now == "merged" { hub.state = "MERGED" }
        let w = try await CIWorld(
            try await .running(), turn: .fixesTest, hub: hub, fixesCI: now != "off")
        await w.rest()
        #expect(w.branch == w.head && !w.steps.names.contains("git push"))
        #expect(w.prState.round == nil && w.read(Self.test) == CIWorld.lines("feat"))
        switch now {
        case "passed": #expect(w.held?.question.outOfDate == true && w.polls.values.count == 1)
        case "running":
            #expect(w.held?.question.outOfDate == false && w.notices.values == [.ciFixHeld(w.pr)])
            #expect(w.line == ProposalTexts.ciHeld(.running, and: nil))
        case "down": #expect(w.line == ProposalTexts.ciHeld(.cantTell, and: nil))
        default:
            let why = now == "off" ? CIDropped.turnedOff : .merged
            // The second line says that the commit is among the saved ones.
            #expect(w.held == nil && w.events.values.first == why.eventLine(for: w.pr))
            #expect(await w.repos.saved.list().count == 1 && w.events.values.count == 2)
        }
        await w.end()
    }

    // Somebody pushes before the fix does. The read may show it, or only the branch itself.
    @Test(arguments: [false, true])
    func aFixNeverGoesOverSomebodysCommit(readShowsIt: Bool) async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesTest) { w in
            let person = w.commits.person
            w.whenGit("commit") { [weak w] in w?.land(person) }
            if !readShowsIt { w.later.head = w.head }
            w.later.jobs = Hub().jobs
        }
        await w.rest()
        #expect(w.branch == w.commits.person)
        // One whose push had begun may have been there, so it's in the chain.
        #expect(w.held?.question.outOfDate == true && w.mark?.chain.count == (readShowsIt ? 1 : 2))
        await w.end()
    }

    // The setting goes off after the fix or the re-run was saved and just before it goes.
    @Test func turningItOffStopsWhatHasntGoneYet() async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesTest) { w in
            w.whenSaved({ $0.round?.phase == .posting }) { w.fixesCI(false) }
        }
        await w.rest()
        #expect(w.branch == w.head && !w.steps.names.contains("git push"))
        #expect(w.held == nil)
        #expect(w.events.values.first == CIDropped.turnedOff.eventLine(for: w.pr))
        await w.end()

        for sent in [0, 1] {
            let w = try await CIWorld(try await .running(), turn: .reruns) { w in
                if sent == 0 {
                    w.whenSaved({ $0.round?.phase == .posting }) { w.fixesCI(false) }
                } else {
                    w.github.onWrite = { [weak w] _ in w?.fixesCI(false) }
                }
            }
            await w.rest()
            #expect(w.reruns.count == sent && w.mark?.retrying == (sent == 0 ? nil : w.head))
            #expect(w.mark?.retries == 1 && w.mark?.question == nil && w.prState.round == nil)
            await w.end()
        }
    }

    // A re-run never goes over one that somebody else started.
    @Test func aRerunGoesByAFreshRead() async throws {
        let w = try await CIWorld(try await .running(), turn: .reruns, hub: .running)
        await w.rest()
        #expect(w.reruns.isEmpty && w.mark?.retries == 0 && w.mark?.question == nil)
        await w.end()
    }

    // MARK: - What git makes of a fix

    // Everything but a plain edit of a test waits for you, going by git's own patch.
    @Test(arguments: ["app", "rename", "binary", "fewer lines", "token", "flag", "no flag"])
    func aFixThatWantsYourEyesWaits(_ kind: String) async throws {
        let fixed = CIWorld.lines("fixed"), token = "ghp_" + String(repeating: "a", count: 36)
        let turn: CIWorld.Turn =
            switch kind {
            case "app": .fixesApp
            case "rename":
                .fixes([Self.test: nil, Self.test + ".skip": Data(CIWorld.lines("feat").utf8)])
            case "binary":
                .fixes([Self.test: Data(fixed.utf8), "tests/data.bin": Data([0, 1, 2, 0xFF])])
            case "fewer lines": .fixes([Self.test: Data("line 1\n".utf8)])
            case "token": .fixes([Self.test: Data(CIWorld.lines(token).utf8)])
            case "flag": .fixes([Self.test: Data(fixed.utf8)], changes: true)
            default: .fixes([Self.test: Data(fixed.utf8)], changes: nil)
            }
        let line =
            switch kind {
            case "app": "changes src/app.ts"
            case "rename": "removes or skips tests in tests/a.test.ts.skip"
            case "binary": "changes tests/data.bin and 1 more file"
            case "fewer lines": "removes or skips tests in tests/a.test.ts"
            case "token": "may contain a token"
            default: ProposalTexts.ciHeld(.changesBehaviour, and: nil)
            }
        let w = try await CIWorld(try await .running(), turn: turn)
        await w.rest()
        #expect(w.branch == w.head && w.line?.hasSuffix(line) == true, "\(w.line ?? "no card")")
        #expect(w.held?.question.mayHold == (kind == "token" ? .token : nil))
        #expect(w.mark?.fixes == 1 && w.read(Self.test) == CIWorld.lines("feat"))
        // The card holds this failure up, and a new one too.
        w.hub = Self.again
        #expect(await w.starts() == nil)
        await w.end()
    }

    // Bifrost never commits in a repository with a submodule, so no agent starts there.
    @Test func aRepositoryWithASubmoduleGetsAQuestion() async throws {
        let w = try await CIWorld(try await .fresh())
        _ = await w.ask(["read-tree", w.head.hex])
        _ = await w.ask(["update-index", "--add", "--cacheinfo", "160000,\(w.head.hex),sub"])
        let tree = await w.ask(["write-tree"])
        let commit = await w.ask([
            "-c", "user.name=a", "-c", "user.email=a@example.com", "commit-tree", "-p", w.head.hex,
            "-m", "sub", tree,
        ])
        w.land(try #require(CommitID(commit)))
        w.later = Hub()
        await w.pollEnds()
        let stop = CIStop.session(.commitRefused(.repositoryWithSubmodule))
        #expect(w.mark?.question?.text == stop.question && w.turns == 0)
        #expect(await w.starts() == nil)
        await w.end()
    }

    // MARK: - The work of a person

    // A person's file in the copy never goes out and never goes away. One that the fix has too
    // stops the fix.
    @Test func aPersonsFileStaysInTheCopyAndOutOfTheFix() async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesTest) { w in
            try w.write("mine\n", to: "person.txt")
        }
        await w.rest()
        #expect(await w.ask(["diff", "--name-only", w.head.hex, "feat"]) == Self.test)
        #expect(w.read("person.txt") == "mine\n" && w.prState.waiting == nil)
        // The next round finds it before it moves the copy, and starts no turn over it.
        w.later = Self.again
        await w.pollEnds()
        #expect(w.prState.waiting?.kind == .unpushedCI)
        #expect(w.prState.waiting?.files == ["person.txt"])
        #expect(w.turns == 0 && w.read("person.txt") == "mine\n" && w.mark?.handledHead == w.head)
        #expect(await w.starts() == nil)
        // Once you've discarded it, the failure gets its round.
        await w.rest()
        _ = await w.rounds.changesToDiscard(w.pr)
        #expect(await w.rounds.discardChanges(w.pr, click: UserClick()) == .discarded)
        _ = try await w.roundRuns(typed: 1)
        #expect(w.read("person.txt") == nil)
        await w.end()

        // An edit of the fix's own file once the turn is over isn't the agent's. The first look at
        // the copy ends the turn, so this comes with the second.
        let v = try await CIWorld(try await .running(), turn: .fixesTest) { w in
            let file = w.worktree + "/" + Self.test
            w.whenGit("status", 2) {
                try? "mine\n".write(toFile: file, atomically: false, encoding: .utf8)
            }
        }
        await v.rest()
        #expect(v.branch == v.head && v.read(Self.test) == "mine\n" && v.held == nil)
        #expect(v.prState.waiting?.files == [Self.test] && v.mark?.fixes == 0)
        #expect(v.prState.waiting?.kind == .unpushedCI)
        #expect(v.mark?.handledHead == nil && v.mark?.question == nil)
        await v.end()
    }

    // A fix on a card leaves the copy, also when a person's file keeps the copy as it is.
    @Test func aHeldFixLeavesACopyThatStays() async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesApp) { w in
            try w.write("mine\n", to: "person.txt")
        }
        await w.rest()
        #expect(w.held != nil && w.branch == w.head)
        #expect(await w.ask(["rev-parse", "HEAD"], in: .copy) == w.head.hex)
        #expect(await w.ask(["status", "--porcelain"], in: .copy) == "?? person.txt")
        await w.end()
    }

    // You asked the agent for something of your own in the session: that isn't the round's to push,
    // and the round's fix may have it in the same files, so it stays put as well.
    @Test func yourOwnRequestStopsTheFix() async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesTest) { w in
            try w.asksOwnRequest()
        }
        await w.rest()
        await waitUntil { w.prState.waiting != nil }
        #expect(w.branch == w.head && w.held == nil && w.mark?.fixes == 0)
        #expect(w.mark?.handledHead == nil && w.mark?.question == nil)
        #expect(w.read(Self.test) == CIWorld.lines("fixed"))
        await w.end()

        // A re-run doesn't touch the copy, so it goes all the same and the change stays.
        let u = try await CIWorld(try await .running(), turn: .reruns) { w in
            try w.write(CIWorld.lines("renamed"), to: Self.test)
            try w.asksOwnRequest()
        }
        await u.rest()
        await waitUntil { u.prState.waiting != nil }
        #expect(u.reruns == [9001, 9002] && u.mark?.retries == 1 && u.mark?.question == nil)
        #expect(u.branch == u.head && u.read(Self.test) == CIWorld.lines("renamed"))
        await u.end()

        // One that's there before the turn goes first, and then the round starts again.
        let v = try await CIWorld(try await .asked()) { w in
            try w.write(CIWorld.lines("fixed"), to: Self.test)
            try w.asksOwnRequest()
        }
        v.rounds.own.isAtRest(v.pr)
        #expect(await v.rounds.answerCI(v.pr, .text("Fix the test.")))
        await v.rest()
        #expect(v.turns == 0 && v.branch != v.head)
        #expect(await v.ask(["log", "-1", "--format=%s", "feat"]) == "refactor: rename it")
        await v.end()
    }

    // You're in the session, so the failure waits for the next free poll.
    @Test func aBusySessionLeavesTheFailureUntried() async throws {
        let w = try await CIWorld(try await .asked())
        await w.show(.busy)
        (w.hub, w.later) = (.passed, Hub())
        w.land(w.commits.person)
        let run = Task {
            await w.rounds.runCI(QueuedJob(pr: w.pr, kind: .ci, since: Rows.now), saved: nil)
        }
        let end = w.deps.clock.now.offset + PRSessions.busyWait
        await waitUntil { w.deps.clock.nextDeadline?.offset == end }
        w.deps.clock.advance(by: PRSessions.busyWait)
        await ended(run)
        #expect(w.turns == 0 && w.prState.round == nil && w.prState.waiting == nil)
        #expect(w.mark?.handledHead == nil && w.mark?.question == nil)
        await w.end()
    }

    // The agent says that the checks of its fix failed, so nothing asks it to write its result
    // again, where it could change that one word.
    @Test func aFixWhoseChecksFailedGetsNoSecondTry() async throws {
        let w = try await CIWorld(try await .fresh())
        let round = try await w.roundRuns()
        try w.works(.fixesTest)
        let file = try #require(w.files).result
        let result = try String(contentsOf: file, encoding: .utf8)
        try result.replacing("\"passed\"", with: "\"failed\"").write(
            to: file, atomically: false, encoding: .utf8)
        let limit = w.deps.clock.nextDeadline?.offset
        await w.show(.idle)
        let due = w.deps.clock.now.offset + RoundEnd.settle
        await waitUntil { w.deps.clock.nextDeadline?.offset == due }
        w.deps.clock.advance(by: RoundEnd.settle)
        await waitUntil { w.deps.clock.nextDeadline?.offset == limit }
        await w.deps.poll()
        await ended(round)
        #expect(w.prompts.sends.isEmpty && w.held == nil && w.branch == w.head)
        #expect(w.mark?.question?.text.contains("the checks field of a fix") == true)
        await w.end()
    }

    // claude doesn't start, so the card says why and no poll tries it again.
    @Test func aSessionThatDoesntStartAsks() async throws {
        let w = try await CIWorld(try await .fresh())
        w.deps.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "No such model.") }
        await w.pollEnds()
        let why = StepReason(.claudeReported("No such model."))
        #expect(w.mark?.question?.text == CIStop.session(.startFailed(why)).question)
        #expect(w.mark?.question?.step == .again && w.events.values.count == 1)
        #expect(await w.starts() == nil)
        await w.end()
    }

    // Stop, a prompt that needs a person, and a session that went: nothing's pushed, the card says
    // which, and no round starts by itself.
    @Test(arguments: ["stopped", "blocked", "gone"])
    func aTurnThatEndsBadlyAsks(_ how: String) async throws {
        let w = try await CIWorld(try await .fresh())
        let round = try await w.roundRuns()
        var stop: Task<Void, Never>?
        switch how {
        case "stopped": stop = Task { await w.rounds.stopSession(w.pr) }
        case "blocked": await w.show(.waiting, waitingFor: "permission")
        default: await w.deps.sessionGoes(CIWorld.session)
        }
        if how != "gone" { await w.sessionParks() }
        await ended(round)
        await ended(stop)
        let failure: RoundFailure =
            how == "stopped" ? .stopped : how == "blocked" ? .blocked : .sessionEnded
        #expect(w.mark?.question?.text == CIStop.session(failure).question)
        #expect(w.branch == w.head && w.mark?.fixes == 0 && w.prState.lastError == nil)
        #expect(w.prState.round == nil)
        #expect(await w.starts() == nil)
        await w.end()
    }

    // Remove all clones takes the round along, and the failure is there for the next poll.
    @Test func removingTheClonesLeavesTheFailureUntried() async throws {
        let w = try await CIWorld(try await .fresh())
        let round = try await w.roundRuns()
        #expect(await w.rounds.removeAll(then: { nil }) == nil)
        await ended(round)
        #expect(w.prState.round == nil && w.mark?.question == nil && w.mark?.handledHead == nil)
        w.rounds.afterPoll(w.poll)
        #expect(!w.isAtRest)
        await w.end()
    }

    // MARK: - After a quit in the push

    // Whatever GitHub says by then, a fix that's on the branch is recorded, and one that isn't
    // never goes there without a click.
    @Test(arguments: [false, true], ["the same", "passed", "down", "closed", "merged"])
    func aCutOffPushIsLookedForFirst(landed: Bool, _ now: String) async throws {
        var hub = now == "passed" ? Hub.passed : Hub()
        hub.isDown = now == "down"
        if ["closed", "merged"].contains(now) { hub.state = now.uppercased() }
        let w = try await CIWorld(try await .posting(landed: landed), hub: hub, later: hub)
        await w.rest()
        #expect(!w.steps.names.contains("git push") && (w.branch == w.head) != landed)
        #expect(w.prState.round == nil && w.mark?.fixes == 1 && w.mark?.chain.count == 2)
        switch (now, landed) {
        case ("down", _):
            #expect(w.held?.question.outOfDate == false && w.mark?.question != nil)
        case (_, true): #expect(w.held == nil && w.mark?.chain == [w.head, w.branch])
        case ("merged", false):
            #expect(w.held == nil)
            #expect(w.events.values.first == CIDropped.merged.eventLine(for: w.pr))
        default: #expect(w.held?.question.outOfDate == (now != "the same"))
        }
        // The next poll that shows it settles the rest, and a click does it for the other.
        (w.hub, w.later) = (Hub(), .running)
        if landed || now == "the same" || now == "down" {
            await w.pollEnds()
            if w.held != nil { _ = await w.apply() }
            #expect(w.held == nil && w.mark?.chain == [w.head, w.branch])
            #expect(await w.ask(["rev-list", "--count", "\(w.head.hex)..feat"]) == "1")
        }
        await w.end()
    }

    // GitHub makes its own commit of a signed fix, so the copy stays on Bifrost's. A merge still
    // deletes it, also when an older Bifrost kept no ref of where it put the copy.
    @Test func aMergeAfterASignedFixDeletesTheCopy() async throws {
        for named in [true, false] {
            let w = try await CIWorld(try await .running(), turn: .fixesTest, signed: true)
            await w.rest()
            let own = await w.ask(["rev-parse", "HEAD"], in: .copy)
            try #require(w.branch == w.commits.signed && own != w.branch.hex)
            if !named {
                _ = await w.ask(["update-ref", "-d", "refs/bifrost/placed/7/\(own)"], in: .clone)
            }
            w.later.state = "MERGED"
            await w.pollWithoutThePR()
            #expect(!FileManager.default.fileExists(atPath: w.worktree))
            await w.repos.saved.idle()
            #expect(await w.repos.saved.list().isEmpty && w.events.values.isEmpty)
            await w.end()
        }
    }

    // GitHub signed the fix itself and somebody pushed on top, so only the branch knows.
    @Test func aSignedFixIsFoundUnderOtherCommits() async throws {
        let w = try await CIWorld(try await .posting(landed: false), hub: Hub(isDown: true))
        await w.rest()
        try #require(w.held != nil)
        let tree = await w.ask(["rev-parse", w.commits.signed.hex + "^{tree}"])
        var top = w.commits.signed.hex
        for _ in 1...25 {
            top = await w.ask([
                "-c", "user.name=a", "-c", "user.email=a@example.com", "commit-tree", "-p", top,
                "-m", "on top", tree,
            ])
        }
        w.land(try #require(CommitID(top)))
        w.breakGit("fetch")
        await w.pollEnds()
        #expect(w.held?.question.outOfDate == false)
        w.breakGit(nil)
        await w.pollEnds()
        #expect(w.held == nil && w.mark?.chain.contains(w.commits.signed) == true)
        await w.end()
    }

    // git can't read the finished fix. Bifrost keeps trying at the polls, and it isn't lost.
    @Test func aFixGitCantReadIsTriedAgain() async throws {
        let w = try await CIWorld(try await .posting(landed: false), broken: "cat-file")
        await w.rest()
        let fix = try #require(w.mark?.question?.fix)
        #expect(w.held == nil && w.mark?.chain == [w.head, fix])
        // While a round has the fix in hand, an answer isn't taken.
        w.rounds.afterPoll(w.poll)
        #expect(await !w.rounds.answerCI(w.pr, .text("Pin it.")))
        await w.rest()
        #expect(w.mark?.question?.fix == fix)
        w.breakGit(nil)
        await w.pollEnds()
        #expect(w.held?.change.commit == fix && w.mark?.question == nil && w.mark?.fixes == 1)
        await w.end()

        let v = try await CIWorld(try await .posting(landed: false), broken: "cat-file")
        await v.rest()
        for _ in 1...3 { await v.pollEnds() }
        #expect(v.mark?.question?.text == ProposalTexts.ciFixUnreadable)
        #expect(await v.starts() == nil && v.turns == 0)
        // It doesn't hold up the PR: the next failure gets its round, and so does an answer.
        v.breakGit(v.mark?.question?.fix?.hex)
        v.land(v.commits.person)
        v.later = Hub()
        _ = try await v.roundRuns(typed: 1)
        #expect(v.mark?.chain == [v.commits.person])
        await v.end()
    }

    // Once a poll is done with it, an answer takes over from a fix that git couldn't read.
    @Test func anAnswerTakesOverFromAnUnreadableFix() async throws {
        let w = try await CIWorld(try await .posting(landed: false), broken: "cat-file")
        await w.rest()
        w.breakGit(nil)
        #expect(await w.rounds.answerCI(w.pr, .text("Pin it.")))
        #expect(w.mark?.question?.answer == "Pin it.")
        _ = try await w.roundRuns(typed: 1)
        #expect(w.held == nil)
        await w.end()
    }

    // The commit of the fix that was on its way is gone. It may have been on the branch, so the
    // same failure asks instead of getting another one.
    @Test func aFixThatWasOnItsWayAndIsGoneIsntMadeAgain() async throws {
        let gone = try #require(CommitID(String(repeating: "f", count: 40)))
        let w = try await CIWorld(try await .posting(landed: false)) { w in
            let pr = w.pr
            w.store.change { $0.prs[pr]?.round?.fixSHA = gone }
        }
        await w.rest()
        #expect(w.mark?.question?.text.hasPrefix("Bifrost couldn't push the agent's fix") == true)
        #expect(w.mark?.question?.fix == nil && w.held == nil && w.mark?.chain == [w.head, gone])
        #expect(await w.starts() == nil)
        w.hub = .passed
        #expect(await w.starts() == nil && w.mark?.question == nil)
        w.hub = Self.again
        await w.pollEnds()
        #expect(w.mark?.question?.text == ProposalTexts.ciFixTakenOff && w.turns == 0)
        await w.end()
    }

    // Bifrost made a commit and it isn't on the branch any more, so somebody may have taken it off.
    @Test func aFixTakenOffTheBranchIsntMadeAgain() async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesTest)
        await w.rest()
        try #require(w.branch != w.head)
        w.land(w.head)
        w.hub = Self.again
        await w.pollEnds()
        #expect(w.mark?.question?.text == ProposalTexts.ciFixTakenOff && w.turns == 0)
        #expect(w.notices.values == [.needsYou(w.pr, questions: 1)])
        #expect(await w.starts() == nil)
        #expect(await w.rounds.answerCI(w.pr, .text("Try once more.")))
        #expect(!w.isAtRest)
        await w.end()
    }

    // MARK: - A fix on its card

    // Apply pushes the very commit that was held, and asks nobody for a review.
    @Test func applyPushesTheHeldCommit() async throws {
        let w = try await CIWorld(try await .held())
        let fix = try #require(w.held).change.commit
        w.hub = Self.again
        // The failure isn't the one it was made for, so the first click only says so.
        let said = ProposalTexts.ciUnclear(.cantTell)
        #expect(await w.apply() == .failed(said) && w.branch == w.head)
        #expect(await w.apply() == .done(pushed: fix) && w.branch == fix)
        #expect(w.mark?.chain == [w.head, fix] && w.held == nil)
        #expect(w.github.calls.allSatisfy { if case .write = $0 { false } else { true } })
        await w.end()
    }

    // The fix goes in a submission by the rules of an Apply.
    @Test func aHeldFixGoesInASubmission() async throws {
        for passes in [false, true] {
            let w = try await CIWorld(try await .held())
            let fix = try #require(w.held).change.commit
            let made = try await w.rounds.putTogether(
                [DraftFix(id: CIHold.item, commit: fix)], on: w.head, of: w.pr
            ).get()
            if passes { w.hub = .passed }
            let why = await w.rounds.refusal(of: made.push, on: w.pr, checked: [], shown: [:])
            #expect(why == (passes ? ProposalTexts.fixesChanged : nil))
            #expect(w.held?.question.outOfDate == passes)
            if !passes {
                #expect(try await w.rounds.push(made.push, on: w.pr, sends: true) == fix)
                await w.rounds.landed(made.push, on: w.pr)
                #expect(w.branch == fix && w.held == nil && w.mark?.chain == [w.head, fix])
            }
            await w.end()
        }
    }

    // The head passed or moved under the card, so nothing of it goes any more.
    @Test(arguments: ["passed", "moved", "moved unseen"])
    func applyNeverPushesAFixNobodyNeeds(_ now: String) async throws {
        let w = try await CIWorld(try await .held(), hub: now == "passed" ? .passed : Hub())
        if now != "passed" { w.land(w.commits.person) }
        if now == "moved unseen" { w.later = Hub(head: w.head) }
        let before = w.branch
        #expect(await w.apply() == .outOfDate)
        #expect(w.branch == before && w.held?.question.outOfDate == true)
        #expect(w.prState.outbox == nil)
        await w.end()
    }

    // The fix is on the branch already: a poll sees it there, or a click finds it.
    @Test func aFixThatGotThereAnywayIsRecorded() async throws {
        for click in [false, true] {
            let down = Hub(isDown: true)
            let w = try await CIWorld(try await .posting(landed: true), hub: down, later: down)
            await w.rest()
            try #require(w.held != nil && w.branch != w.head)
            w.later = .passed
            if click {
                #expect(await w.apply() == .done(pushed: w.branch))
            } else {
                await w.pollEnds()
            }
            #expect(w.held == nil && w.mark?.chain == [w.head, w.branch] && w.mark?.fixes == 1)
            #expect(w.mark?.question == nil && !w.steps.names.contains("git push"))
            await w.end()
        }
    }

    // An Apply that a quit cut off goes on at the next poll only for the same failure, and never
    // when its push may have gone (CIRoundCutTests has those).
    @Test(arguments: ["passed", "running", "down"])
    func aKeptApplyNeverGoesOnUnclearCI(_ now: String) async throws {
        var hub = now == "passed" ? Hub.passed : now == "running" ? .running : Hub()
        hub.isDown = now == "down"
        let w = try await CIWorld(try await .applying(pushBegan: false), hub: hub)
        try #require(w.prState.outbox != nil)
        await w.pollEnds()
        #expect((w.prState.outbox != nil) == (now == "down") && w.branch == w.head)
        #expect(w.held?.question.outOfDate == (now == "passed"))
        for _ in 1...5 { await w.pollEnds() }
        #expect(w.prState.outbox == nil && w.held != nil && w.branch == w.head)
        await w.end()
    }

    // Try again on an Apply that stopped is a click like the first, so it says what CI does.
    @Test func tryAgainOnAnApplyIsAClick() async throws {
        let w = try await CIWorld(try await .applying(pushBegan: false), hub: .running)
        let pr = w.pr, fix = try #require(w.held).change.commit
        await w.store.update { $0.prs[pr]?.outbox?.stopped = true }
        await w.rounds.tryAgain(pr)
        await w.rest()
        #expect(w.branch == w.head && w.prState.lastError == ProposalTexts.ciUnclear(.running))
        await w.rounds.tryAgain(pr)
        await w.rest()
        #expect(w.branch == fix && w.held == nil && w.prState.lastError == nil)
        await w.end()
    }

    // The commit of an Apply that a quit cut off is gone, and so is its card in one case. It ends
    // there, and only a fix that may have been on the branch isn't made again.
    @Test(arguments: [false, true], [false, true])
    func aKeptApplyWithNoCommitEnds(pushBegan: Bool, hasCard: Bool) async throws {
        let w = try await CIWorld(try await .applying(pushBegan: pushBegan))
        let pr = w.pr, fix = try #require(w.held).change.commit
        if !hasCard { await w.store.update { $0.prs[pr]?.questions[CIHold.item] = nil } }
        let ref = HeldRef(number: 7, commit: fix).name
        _ = await w.ask(["update-ref", "-d", ref], in: .clone)
        await w.pollEnds()
        #expect(w.prState.outbox == nil && w.held == nil && w.branch == w.head)
        #expect(w.events.values.count == 1 && w.mark?.userHandles == (pushBegan ? w.head : nil))
        await w.end()
    }

    // A request round sends what an earlier one left first, but not a fix that nobody can say is
    // still needed.
    @Test func aRequestRoundNeverSendsAKeptCIFix() async throws {
        let w = try await CIWorld(
            try await .applying(pushBegan: false), hub: Hub(isDown: true))
        await w.rounds.handle(w.pr, copilot: false)
        await w.rest()
        #expect(w.branch == w.head && w.held?.question.outOfDate == false)
        #expect(w.prState.outbox == nil && w.events.values.count >= 1)
        await w.end()
    }

    // The commit went from the clone. The failure gets another fix, unless the first one may have
    // been on the branch.
    @Test(arguments: [false, true])
    func aFixThatsGoneFromTheClone(mayHaveBeenPushed: Bool) async throws {
        let w = try await CIWorld(
            try await mayHaveBeenPushed ? .posting(landed: false) : .held())
        await w.rest()
        try FileManager.default.removeItem(at: w.repos.layout.clone(w.pr.repo))
        let end = await w.apply()
        #expect(end == .lost(mayHaveBeenPushed ? .leftToUser : .madeAgain))
        #expect(w.held == nil && w.branch == w.head && w.events.values.count >= 1)
        w.hub = Self.again
        let starts = await w.starts()
        #expect((starts == nil) == mayHaveBeenPushed)
        await w.end()
    }

    // git has a bad moment, which says nothing about the fix or about where it is.
    @Test(arguments: ["for-each-ref", "merge-base"])
    func aBadMomentOfGitLeavesTheCardAlone(_ verb: String) async throws {
        let w = try await CIWorld(try await .held(), broken: verb)
        if verb == "merge-base" { w.land(w.commits.person) }
        let card = w.held?.question, before = w.branch
        #expect(await w.apply() == .failed(ProposalTexts.couldntReadChange))
        #expect(w.held?.question == card && w.prState.outbox == nil && w.branch == before)
        await w.end()
    }

    // Ask for changes gives the agent your notes and one more fix, and the old one goes.
    @Test func askForChangesStartsARoundWithYourNotes() async throws {
        let w = try await CIWorld(try await .held(), hub: .running)
        let fix = try #require(w.held).change.commit
        #expect(await !w.rounds.rework(w.pr, item: CIHold.item, notes: "Only the test."))
        #expect(w.line?.contains(ProposalTexts.ciUnclear(.running).prefix(10).dropFirst(3)) == true)
        w.hub = .passed
        #expect(await !w.rounds.rework(w.pr, item: CIHold.item, notes: "Only the test."))
        #expect(w.held?.question.outOfDate == true)
        await w.end()

        let v = try await CIWorld(try await .held())
        #expect(await v.rounds.rework(v.pr, item: CIHold.item, notes: "Only the test."))
        #expect(v.held == nil)
        _ = try await v.roundRuns(typed: 1)
        #expect(await HeldChanges(git: v.repos.git).find(fix, pr: v.pr) == .gone)
        #expect(try v.input()["answer"]?.object?["answer"] == "Only the test.")
        #expect(try v.input()["allowed"] == ["fix", "retry"])
        await v.end()
    }

    // I'll handle it on the card drops the fix and leaves the head to you, but only a fix that's
    // still current says anything about the head.
    @Test func handlingAHeldFixYourselfStopsTheRounds() async throws {
        for passed in [false, true] {
            let w = try await CIWorld(try await .held(), hub: passed ? .passed : Hub())
            let fix = try #require(w.held).change.commit
            await w.pollEnds()
            #expect(w.held?.question.outOfDate == passed)
            #expect(await w.rounds.answerQuestions(w.pr, [CIHold.item: .handleMyself]))
            #expect(await HeldChanges(git: w.repos.git).find(fix, pr: w.pr) == .gone)
            await w.rest()
            w.hub = Self.again
            #expect(w.held == nil)
            let starts = await w.starts()
            #expect((starts != nil) == passed)
            await w.end()
        }
    }
}
