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
    // too, and then only a question is left. A fix that waits for your click counts like one that
    // goes by itself.
    @Test(arguments: [false, true])
    func eachFailureGetsAFixUntilTheBudgetIsGone(secondWaits: Bool) async throws {
        let w = try await CIWorld(try await .fresh(), coAuthor: true)
        let worked = Recorder<LogTask>()
        w.rounds.log = .joining(w.events, worked: worked)
        let first = try await w.roundRuns()
        let files = try #require(w.files)
        expectEqual(w.sessionStart.last, PRSessionArgs.ciPrompt(files.input))
        #expect(w.sessionStart.contains("--restricted"))
        // Nothing else is in the folder that the agent may read.
        let id = files.id
        expectEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: files.folder.plainPath)),
            [
                "input-\(id).json", "mode-\(id).md", "full-\(id).diff", "access-\(id).json",
                "log-101-\(id).txt", "log-102-\(id).txt",
            ])
        let input = try w.input()
        expectEqual(input["allowed"], ["fix", "retry"])
        expectEqual(input["answer"], .null)
        expectEqual(input["failed"]?.array?.compactMap { $0.object?["name"] }, ["test", "lint"])
        let diff = try #require(input["files"]?.object?["fullDiff"]?.string)
        #expect(try String(contentsOfFile: diff, encoding: .utf8).contains("+line eleven feat"))
        let log = CIInput.Files.log(files, job: try #require(JobID(101)))
        #expect(try String(contentsOf: log, encoding: .utf8).contains("line eleven is wrong"))
        expectEqual(w.read(Self.test), CIWorld.lines("feat"))
        try w.works(.fixesTest)
        await w.show(.idle)
        await ended(first)
        let fix = w.branch, identity = try #require(GitTestRepo.identity)
        await expectEqual(
            w.ask(["log", "--format=%P %an %s %G?", "\(w.head.hex)..feat"]),
            "\(w.head.hex) \(identity.name) \(CIWorld.message) N")
        await expectEqual(w.ask(["show", "feat:" + Self.test]) + "\n", CIWorld.lines("fixed"))
        expectEqual(w.mark?.chain, [w.head, fix])
        expectEqual(w.mark?.fixes, 1)
        await expectEqual(
            w.ask(["log", "-1", "--format=%B", "feat"]),
            CIWorld.message + "\n\n" + CoAuthor(w.config.requestModel).trailer)
        expectEqual(w.polls.values.count, 1)
        #expect(w.notices.values.isEmpty)
        #expect(w.events.values.isEmpty)
        expectEqual(worked.values, [.round(.ci, w.pr)])

        w.later = Self.again
        let second = try await w.roundRuns(typed: 1)
        let sent = RecordingPromptInput.Send(
            session: CIWorld.session, text: PRSessionArgs.ciPrompt(try #require(w.files).input))
        expectEqual(w.prompts.sends, [sent])
        try w.works(
            secondWaits ? .fixesApp : .fixes([Self.test: Data(CIWorld.lines("again").utf8)]))
        await w.show(.idle)
        await ended(second)
        expectEqual(w.mark?.fixes, 2)
        if secondWaits {
            await w.rest()
            let held = try #require(w.held).change
            expectEqual(held.base, fix)
            expectEqual(w.mark?.chain, [w.head, fix])
            await expectEqual(w.apply(), .done(pushed: held.commit))
        }
        expectEqual(w.mark?.chain, [w.head, fix, w.branch])
        expectEqual(w.mark?.fixes, 2)
        w.later = Hub(jobs: [Hub.Job(id: 102, run: 9003)])
        let third = try await w.roundRuns(typed: 2)
        try expectEqual(w.input()["allowed"], ["retry"])
        try expectEqual(w.input()["tried"], ["fixes": 2, "retries": 0])
        try w.works(.reruns)
        await w.show(.idle)
        await ended(third)
        expectEqual(w.reruns, [9003])
        expectEqual(w.mark?.retries, 1)
        w.later = Hub(jobs: [Hub.Job(id: 103, run: 9004)])
        await w.pollEnds()
        expectEqual(w.mark?.question?.text, CIStop.limits.question)
        expectEqual(w.turns, 3)
        expectEqual(
            w.notices.values,
            (secondWaits ? [.ciFixHeld(w.pr)] : []) + [.needsYou(w.pr, questions: 1)])
        #expect(await w.starts() == nil)
        await w.end()
    }

    // git fails for a moment after the turn, at the look for your own work or at the commit, and
    // the fix still goes.
    @Test(arguments: [nil, "status"])
    func aBadMomentOfGitLosesNoFix(after verb: String?) async throws {
        let w = try await CIWorld(try await .fresh())
        let round = try await w.roundRuns()
        w.breakGit("status", after: verb, times: 1)
        try w.works(.fixesTest)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.mark?.chain, [w.head, w.branch])
        #expect(w.mark?.question == nil)
        await w.end()
    }

    // The agent gets the reason that the window shows, with the file as the repository has it. A
    // log that says nothing brings the one of the whole job, and one that GitHub doesn't give is
    // named as missing and has no file. GitHub says nothing about other commits here, and the
    // round goes on without that.
    @Test func theAgentHearsWhatTheLogsSay() async throws {
        let w = try await CIWorld(try await .fresh())
        w.hub.jobs.append(Hub.Job(id: 103, run: 9002, name: "build"))
        w.github.answers["step-log 102 4"] = .success(Data("it broke\n".utf8))
        for read in ["step-log 103 4", "job-log 103"] {
            w.github.answers[read] = .failure(.refused("gh: Not Found (HTTP 404)"))
        }
        _ = try await w.roundRuns()
        let failed = try #require(try w.input()["failed"]?.array).compactMap(\.object)
        let cause = try #require(failed.first?["cause"]?.object)
        #expect(cause["file"] == .string(Self.test) && cause["logLine"] == 2)
        for fact in ["passedAt", "failedCommits", "onTarget"] {
            expectEqual(failed.first?[fact], .null)
        }
        let path = try #require(failed[1]["jobLog"]?.string)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "all of the job\n")
        #expect(failed.last?["logMissing"] == "gone" && failed.last?["log"] == .null)
        let file = CIInput.Files.log(try #require(w.files), job: try #require(JobID(103)))
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        await w.end()
    }

    // The agent hears where the job last passed and that it fails on the target as well. It has no
    // network, and the clone only gets the contents of a commit when git needs them, so they have
    // to be there before its turn.
    @Test func theAgentHearsWhereTheJobLastPassed() async throws {
        let w = try await CIWorld(try await .fresh())
        let next = w.commits.person
        w.land(next)
        w.later = Hub()
        func commit(_ id: CommitID, _ conclusion: String) -> JSONValue {
            let run: JSONValue = [
                "__typename": "CheckRun", "name": "test", "status": "COMPLETED",
                "conclusion": .string(conclusion), "databaseId": 90,
                "checkSuite": [
                    "app": ["slug": "github-actions"], "workflowRun": ["databaseId": 80],
                ],
            ]
            return [
                "oid": .string(id.hex),
                "statusCheckRollup": [
                    "state": "FAILURE",
                    "contexts": ["pageInfo": ["hasNextPage": false], "nodes": [run]],
                ],
            ]
        }
        let commits = [commit(w.head, "SUCCESS"), commit(next, "FAILURE")]
        w.github.answers[CommitChecksQuery.name] = .success(
            ReviewData.json([
                "data": [
                    "repository": [
                        "pullRequest": [
                            "commits": ["nodes": .array(commits.map { ["commit": $0] })]
                        ],
                        "ref": ["target": commit(w.commits.base, "FAILURE")],
                    ]
                ]
            ]))
        _ = try await w.roundRuns()
        let failed = try #require(try w.input()["failed"]?.array?.first?.object)
        #expect(failed["passedAt"] == .string(w.head.hex) && failed["failedCommits"] == 1)
        expectEqual(failed["onTarget"], "failed")
        try FileManager.default.moveItem(atPath: w.root + "/sources", toPath: w.root + "/gone")
        let diff = await w.ask(["diff", w.head.hex, next.hex], in: .copy)
        #expect(diff.contains("-line eleven feat") && diff.contains("+line eleven person"))
        await w.end()
    }

    // Somebody pushes between the read of the head and the fetch, so the round is over, and no log
    // is read for it.
    @Test func aHeadThatMovesBeforeTheFetchReadsNoLog() async throws {
        let w = try await CIWorld(try await .fresh())
        w.later = Hub(head: w.head)
        w.land(w.commits.person)
        await w.pollEnds()
        #expect(w.turns == 0 && w.mark?.question == nil)
        #expect(w.steps.names.contains("git fetch"))
        #expect(!w.steps.names.contains { $0.hasPrefix("read job") })
        await w.end()
    }

    // The line drops before the agent starts, or no log comes at all. That asks nothing of anybody,
    // it's one line in the Event log, and a later poll starts the same round.
    @Test(arguments: ["head", "logs"])
    func aLineThatDropsBeforeTheTurnIsTriedAgain(_ what: String) async throws {
        let w = try await CIWorld(try await .fresh())
        let logs = w.github.answers
        if what == "head" { w.hub.isDown = true } else {
            for job in [101, 102] { w.github.answers["job \(job)"] = .failure(.timedOut) }
        }
        await w.pollEnds()
        #expect(w.turns == 0 && w.mark?.question == nil && w.prState.lastError == nil)
        #expect(w.notices.values.isEmpty && w.events.values.count == 1)
        w.hub.isDown = false
        w.github.answers = logs
        #expect(await w.starts() == nil)
        try await w.clock.sleep(for: WorkRule.readRetry + .seconds(1))
        _ = try await w.roundRuns()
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
        expectEqual(w.mark?.question?.text, CIStop.limits.question)
        expectEqual(w.turns, 0)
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
        expectEqual(w.turns, 0)
        #expect(w.prState.round == nil)
        #expect(w.mark?.question == nil)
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
        #expect(w.github.onRead == nil)
        expectEqual(w.branch, w.head)
        #expect(w.prState.round == nil)
        expectEqual((w.held?.question.outOfDate == true), (state == "CLOSED"))
        await w.pollWithoutThePR()
        expectEqual((w.read(Self.test) != nil), (state == "CLOSED"))
        // One that opens again with that failure gets a round for it.
        if state == "CLOSED" {
            w.hub = Hub()
            #expect(await w.starts() != nil)
        }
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
        expectEqual(w.turns, 0)
        expectEqual(w.mark?.question?.answer, "Fix the test.")
        #expect(w.prState.outbox != nil)
        #expect(w.github.calls.isEmpty)
        await w.store.update { $0.prs[pr]?.outbox = nil }
        try await w.clock.sleep(for: WorkRule.readRetry + .seconds(1))
        _ = try await w.roundRuns(typed: 1)
        try expectEqual(w.input()["answer"]?.object?["answer"], "Fix the test.")
        await w.end()
    }

    // You answer, and the round of it stops before its turn: you've turned the setting off, or a
    // file of yours is in the copy. The answer is still there once that's out of the way.
    @Test(arguments: ["the setting", "your file"])
    func anAnswerOutlivesARoundThatCantStart(_ stop: String) async throws {
        let w = try await CIWorld(try await .asked()), isFile = stop == "your file"
        if isFile { try w.write("mine\n", to: "person.txt") }
        #expect(await w.rounds.answerCI(w.pr, .text("Fix the test.")))
        if !isFile { w.fixesCI(false) }
        await w.rest()
        expectEqual(w.turns, 0)
        #expect(w.prState.round == nil)
        #expect(w.mark?.handledHead == nil)
        expectEqual(w.prState.waiting?.kind, (isFile ? .unpushedCI : nil))
        if isFile {
            _ = await w.rounds.changesToDiscard(w.pr)
            await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
        } else {
            w.fixesCI(true)
        }
        _ = try await w.roundRuns(typed: 1)
        try expectEqual(w.input()["answer"]?.object?["answer"], "Fix the test.")
        await w.end()
    }

    // MARK: - Questions and answers

    // The answer goes to the same session with the question, and lets the round fix it once more
    // with the budget used up, also when Bifrost quits during the turn.
    @Test(arguments: [false, true]) func anAnswerGoesToTheAgent(quits: Bool) async throws {
        let w = try await CIWorld(try await .asked()), pr = w.pr
        await w.store.update { $0.prs[pr]?.ci?.fixes = CIRule.maxFixes }
        expectEqual(w.mark?.question?.text, "Is it down?")
        expectEqual(w.mark?.question?.byClaude, true)
        #expect(w.rounds.ciQuestion(of: w.pr) != nil)
        #expect(await w.starts() == nil)
        w.fixesCI(false)
        #expect(w.rounds.ciQuestion(of: w.pr) == nil)
        #expect(await !w.rounds.answerCI(w.pr, .text("Yes.")))
        #expect(await !w.rounds.answerCI(w.pr, .handleMyself))
        #expect(w.mark?.userHandles == nil)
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
        try expectEqual(
            w.input()["answer"], ["question": "Is it down?", "answer": "Fix the test."])
        try w.works(.fixesTest)
        if quits { try await w.restart() } else { await w.show(.idle) }
        await ended(round)
        await w.rest()
        #expect(w.branch != w.head)
        #expect(w.mark?.question == nil)
        expectEqual(w.mark?.fixes, CIRule.maxFixes + 1)
        await w.end()
    }

    // The agent leaves an edit in the copy and asks something. Its result doesn't name that file,
    // so nobody can say whose edit it is, and it stays.
    @Test func aQuestionLeavesTheAgentsEdit() async throws {
        let edit = CIWorld.lines("fixed")
        let w = try await CIWorld(try await .running(), turn: .asks) {
            try $0.write(edit, to: Self.test)
        }
        await w.rest()
        expectEqual(w.mark?.question?.text, "Is it down?")
        expectEqual(w.read(Self.test), edit)
        await expectEqual(w.copyIsAt(), w.head)
        expectEqual(w.branch, w.head)
        expectEqual(w.notices.values, [.needsYou(w.pr, questions: 1)])
        expectEqual(Rows.mine(w.poll, w.store.state, w.config).first?.questions, 1)
        await w.end()
    }

    // The checks pass, so there's nothing to ask any more, nor to work on with an answer that was
    // waiting for the next failure, and the row offers Merge.
    @Test func aPassEndsTheQuestion() async throws {
        for answered in [false, true] {
            let w = try await CIWorld(try await .asked(), hub: .running)
            if answered { #expect(await w.rounds.answerCI(w.pr, .text("Fix the test."))) }
            await w.rest()
            expectEqual(w.turns, 0)
            #expect(w.mark?.question != nil)
            w.hub = .passed
            #expect(await w.starts() == nil)
            #expect(w.mark?.question == nil)
            expectEqual(w.mark?.chain, [w.head])
            var poll = w.poll
            poll.mine[0].mergeStatus = .clean
            poll.mine[0].mergeSettings = MergeSettings(allowed: [.squash], viewerDefault: .squash)
            let offer = MergeOffer(head: w.head, base: "main", method: .squash, methods: [.squash])
            expectEqual(
                Rows.mine(poll, w.store.state, w.config).first?.mineState?.claude,
                .readyToMerge(offer))
            await w.end()
        }
    }

    // Remove all clones takes no answer while it goes on, and the question is still there after it.
    @Test func noAnswerWhileTheClonesGo() async throws {
        let w = try await CIWorld(try await .asked())
        let taken = await w.rounds.removeAll {
            await w.rounds.answerCI(w.pr, .text("Fix the test.")) ? "taken" : nil
        }
        #expect(taken == nil)
        #expect(await w.rounds.answerCI(w.pr, .text("Fix the test.")))
        await w.end()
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
        // The longest answer there can be, to the last character.
        let typed = String(repeating: "a", count: Question.maxAnswer)
        w.breakGit("fetch")
        #expect(await w.rounds.answerCI(w.pr, .text(typed)))
        await w.rest()
        expectEqual(w.mark?.question?.step, .again)
        expectEqual(w.turns, 0)
        #expect(await w.starts() == nil)
        w.breakGit(nil)
        #expect(await w.rounds.retryCI(w.pr))
        _ = try await w.roundRuns(typed: 1)
        try expectEqual(w.input()["answer"]?.object?["answer"], .string(typed))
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
        expectEqual(w.branch, w.head)
        #expect(!w.steps.names.contains("git push"))
        #expect(w.prState.round == nil)
        expectEqual(w.read(Self.test), CIWorld.lines("feat"))
        switch now {
        case "passed":
            expectEqual(w.held?.question.outOfDate, true)
            expectEqual(w.polls.values.count, 1)
            expectEqual(w.events.values, [CIUnused.passed.eventLine(for: w.pr)])
            #expect(w.notices.values.isEmpty)
        case "running":
            expectEqual(w.held?.question.outOfDate, false)
            expectEqual(w.notices.values, [.ciFixHeld(w.pr)])
            expectEqual(w.line, ProposalTexts.ciHeld(.running, and: nil))
        case "down": expectEqual(w.line, ProposalTexts.ciHeld(.cantTell, and: nil))
        default:
            let why = now == "off" ? CIDropped.turnedOff : .merged
            // The second line says that the commit is among the saved ones.
            #expect(w.held == nil)
            expectEqual(w.events.values.first, why.eventLine(for: w.pr))
            let saved = await w.repos.saved.list()
            expectEqual(saved.map { $0.reasons.map(\.kind) }, [[.earlierCommits]])
            expectEqual(w.events.values.count, 2)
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
        expectEqual(w.branch, w.commits.person)
        // One whose push had begun may have been there, so it's in the chain.
        expectEqual(w.held?.question.outOfDate, true)
        expectEqual(w.mark?.chain.count, (readShowsIt ? 1 : 2))
        expectEqual(w.events.values, [CIUnused.moved.eventLine(for: w.pr)])
        #expect(w.notices.values.isEmpty)
        await w.end()
    }

    // The setting goes off after the fix or the re-run was saved and just before it goes.
    @Test func turningItOffStopsWhatHasntGoneYet() async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesTest) { w in
            w.whenSaved({ $0.round?.phase == .posting }) { w.fixesCI(false) }
        }
        await w.rest()
        expectEqual(w.branch, w.head)
        #expect(!w.steps.names.contains("git push"))
        #expect(w.held == nil)
        expectEqual(w.events.values.first, CIDropped.turnedOff.eventLine(for: w.pr))
        // Its push never began, so nobody can have taken it off, and the failure gets another round
        // once the setting is on again. The one that didn't go still counts.
        expectEqual(w.mark?.chain, [w.head])
        w.fixesCI(true)
        _ = try await w.roundRuns(typed: 1)
        try expectEqual(w.input()["tried"]?.object?["fixes"], 1)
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
            expectEqual(w.reruns.count, sent)
            expectEqual(w.mark?.retrying, (sent == 0 ? nil : w.head))
            expectEqual(w.mark?.retries, 1)
            #expect(w.mark?.question == nil)
            #expect(w.prState.round == nil)
            await w.end()
        }
    }

    // A submission has the PR's turn, so the finished fix waits. What came meanwhile counts: Stop,
    // the setting, and somebody's push. The turn goes back however the round ends.
    @Test(arguments: ["nothing", "stop", "off", "a push"])
    func aFixWaitsForThePRsTurn(_ meanwhile: String) async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesTest) { w in
            await w.rounds.turns.take(w.pr)
        }
        let turns = w.rounds.turns
        await waitUntil { turns.waiting[w.pr]?.count == 1 }
        let round = try #require(w.rounds.queue.task(of: w.pr))
        expectEqual(w.prState.round?.phase, .running)
        #expect(w.prState.round?.fixSHA != nil)
        #expect(w.github.calls.isEmpty)
        var stop: Task<Void, Never>?
        switch meanwhile {
        case "stop":
            stop = Task { await w.rounds.stopSession(w.pr) }
            await waitUntil { w.rounds.queue.halt(of: w.pr) == .userStop }
        case "off": w.fixesCI(false)
        case "a push":
            w.later = Hub()
            w.land(w.commits.person)
        default: break
        }
        let before = w.branch
        turns.give(w.pr)
        if stop != nil { await w.sessionParks() }
        await ended(round)
        await ended(stop)
        #expect(!turns.isTaken(w.pr))
        #expect(w.prState.round == nil)
        if meanwhile == "nothing" {
            expectEqual(w.mark?.chain, [w.head, w.branch])
            #expect(w.branch != w.head)
        } else {
            expectEqual(w.branch, before)
            #expect(!w.steps.names.contains("git push"))
        }
        switch meanwhile {
        case "stop":
            #expect(w.github.calls.isEmpty)
            #expect(w.held == nil)
            expectEqual(w.mark?.question?.text, CIStop.session(.stopped).question)
            expectEqual(w.read(Self.test), CIWorld.lines("feat"))
        case "off":
            #expect(w.held == nil)
            expectEqual(w.events.values.first, CIDropped.turnedOff.eventLine(for: w.pr))
        case "a push": expectEqual(w.held?.question.outOfDate, true)
        default: #expect(w.held == nil)
        }
        await w.end()
    }

    // A re-run never goes over one that somebody else started.
    @Test func aRerunGoesByAFreshRead() async throws {
        let w = try await CIWorld(try await .running(), turn: .reruns, hub: .running)
        await w.rest()
        #expect(w.reruns.isEmpty)
        expectEqual(w.mark?.retries, 0)
        #expect(w.mark?.question == nil)
        await w.end()
    }

    // GitHub refuses to run a workflow again until it has closed it, which can take a moment after
    // its last job. So that spends nothing, and a later poll gets to it.
    @Test func aRerunWaitsForTheWorkflowToEnd() async throws {
        let w = try await CIWorld(try await .running(), turn: .reruns) { w in
            let run = #"{"name":"ci","run_attempt":1,"status":"in_progress"}"#
            w.github.answers["run 9002"] = .success(Data(run.utf8))
        }
        await w.rest()
        #expect(w.reruns.isEmpty && w.mark?.retries == 0 && w.mark?.question == nil)
        await w.end()
    }

    // One that GitHub refuses doesn't stop the next, and only when none goes is there anything to
    // ask. The next failure on that commit is what came out of the re-run, so that's over too.
    @Test(arguments: [1, 2]) func aRefusedRerunIsOnlyForThatWorkflow(_ refused: Int) async throws {
        let w = try await CIWorld(try await .running(), turn: .reruns) { w in
            let no = GitHubError.refused("Must have admin rights to Repository. (HTTP 403)")
            w.github.queued[FakeGitHub.rerunKey] = Array(repeating: .failure(no), count: refused)
        }
        await w.rest()
        expectEqual(w.reruns, [9001, 9002])
        #expect(w.mark?.retries == 1 && w.events.values.count == 1)
        expectEqual(w.polls.values.count, 1)
        expectEqual(w.mark?.retrying, (refused == 1 ? w.head : nil))
        expectEqual(w.mark?.question == nil, (refused == 1))
        if refused == 1 {
            w.hub = Self.again
            _ = try await w.roundRuns(typed: 1)
            #expect(w.mark?.retrying == nil)
        }
        await w.end()
    }

    // GitHub doesn't take a change to a workflow from this login. The question says what to run,
    // and GitHub's own line is in the Event log.
    @Test func aRefusedWorkflowFileSaysWhy() async throws {
        let line =
            "refusing to allow an OAuth App to create or update workflow without workflow scope"
        let w = try await CIWorld(try await .running(), turn: .fixesTest, signed: true) { w in
            w.github.onWrite = { _ in }
            w.github.answers["createCommitOnBranch"] = .failure(.refused(line))
        }
        await w.rest()
        expectEqual(w.branch, w.head)
        expectEqual(w.mark?.question?.text, CIStop.push(.workflowScope(line)).question)
        #expect(w.events.values.contains { $0.contains(line) })
        await w.end()
    }

    // MARK: - What git makes of a fix

    // Everything but a plain edit of a test waits for you, going by git's own patch.
    @Test(arguments: [
        "app", "rename", "binary", "fewer lines", "commented out", "token", "flag", "no flag",
    ])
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
            case "commented out":
                .fixes([
                    Self.test: Data(
                        fixed.replacing(
                            "line eleven fixed", with: "/* line eleven feat */\nline eleven fixed"
                        ).utf8)
                ])
            case "token": .fixes([Self.test: Data(CIWorld.lines(token).utf8)])
            case "flag": .fixes([Self.test: Data(fixed.utf8)], changes: true)
            default: .fixes([Self.test: Data(fixed.utf8)], changes: nil)
            }
        let line =
            switch kind {
            case "app": "changes src/app.ts"
            case "rename": "removes or skips tests in tests/a.test.ts.skip"
            case "binary": "changes tests/data.bin and 1 more file"
            case "fewer lines", "commented out": "removes or skips tests in tests/a.test.ts"
            case "token": "may contain a token"
            default: ProposalTexts.ciHeld(.changesBehaviour, and: nil)
            }
        let w = try await CIWorld(try await .running(), turn: turn)
        await w.rest()
        expectEqual(w.branch, w.head, "\(w.line ?? "no card")")
        expectEqual(w.line?.hasSuffix(line), true, "\(w.line ?? "no card")")
        expectEqual(w.held?.question.mayHold, (kind == "token" ? .token : nil))
        expectEqual(w.mark?.fixes, 1)
        expectEqual(w.read(Self.test), CIWorld.lines("feat"))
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
        expectEqual(w.mark?.question?.text, stop.question)
        expectEqual(w.turns, 0)
        #expect(w.notices.values.isEmpty)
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
        await expectEqual(w.ask(["diff", "--name-only", w.head.hex, "feat"]), Self.test)
        expectEqual(w.read("person.txt"), "mine\n")
        #expect(w.prState.waiting == nil)
        // The next round finds it before it moves the copy, and starts no turn over it.
        w.later = Self.again
        await w.pollEnds()
        expectEqual(w.prState.waiting?.kind, .unpushedCI)
        expectEqual(w.prState.waiting?.files, ["person.txt"])
        expectEqual(w.turns, 0)
        expectEqual(w.read("person.txt"), "mine\n")
        expectEqual(w.mark?.handledHead, w.head)
        #expect(await w.starts() == nil)
        // Once you've discarded it, the failure gets its round.
        await w.rest()
        _ = await w.rounds.changesToDiscard(w.pr)
        await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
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
        expectEqual(v.branch, v.head)
        expectEqual(v.read(Self.test), "mine\n")
        #expect(v.held == nil)
        expectEqual(v.prState.waiting?.files, [Self.test])
        expectEqual(v.mark?.fixes, 0)
        expectEqual(v.prState.waiting?.kind, .unpushedCI)
        #expect(v.mark?.handledHead == nil)
        #expect(v.mark?.question == nil)
        await v.end()
    }

    // A fix on a card leaves the copy, also when a person's file keeps the copy as it is.
    @Test func aHeldFixLeavesACopyThatStays() async throws {
        let w = try await CIWorld(try await .running(), turn: .fixesApp) { w in
            try w.write("mine\n", to: "person.txt")
        }
        await w.rest()
        #expect(w.held != nil)
        expectEqual(w.branch, w.head)
        await expectEqual(w.ask(["rev-parse", "HEAD"], in: .copy), w.head.hex)
        await expectEqual(w.ask(["status", "--porcelain"], in: .copy), "?? person.txt")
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
        expectEqual(w.branch, w.head)
        #expect(w.held == nil)
        expectEqual(w.mark?.fixes, 0)
        #expect(w.mark?.handledHead == nil)
        #expect(w.mark?.question == nil)
        expectEqual(w.read(Self.test), CIWorld.lines("fixed"))
        await w.end()

        // A re-run doesn't touch the copy, so it goes all the same and the change stays.
        let u = try await CIWorld(try await .running(), turn: .reruns) { w in
            try w.write(CIWorld.lines("renamed"), to: Self.test)
            try w.asksOwnRequest()
        }
        await u.rest()
        await waitUntil { u.prState.waiting != nil }
        expectEqual(u.reruns, [9001, 9002])
        expectEqual(u.mark?.retries, 1)
        #expect(u.mark?.question == nil)
        expectEqual(u.branch, u.head)
        expectEqual(u.read(Self.test), CIWorld.lines("renamed"))
        await u.end()

        // One that's there before the turn goes first, and then the round starts again.
        let v = try await CIWorld(try await .asked(), later: Hub())
        try v.write(CIWorld.lines("fixed"), to: Self.test)
        try v.asksOwnRequest()
        v.whenGit("push") { [weak v] in v?.followBranch() }
        #expect(await v.rounds.answerCI(v.pr, .text("Fix the test.")))
        _ = try await v.roundRuns(typed: 1)
        #expect(v.branch != v.head)
        await expectEqual(v.ask(["log", "-1", "--format=%s", "feat"]), "refactor: rename it")
        await v.end()
    }

    // Requests of yours that keep coming don't send the round round without end: it has let two
    // go first, says that the session is busy and leaves the third where it is.
    @Test func yourOwnRequestsGoFirstOnlySoOften() async throws {
        let w = try await CIWorld(try await .asked(), later: Hub()), pr = w.pr
        await w.store.update { $0.prs[pr]?.ci = nil }
        try w.write("limit = 20\n", to: Self.app)
        try w.asksOwnRequest(on: w.head)
        w.whenGit("push") { @MainActor [weak w] in
            guard let w else { return }
            w.followBranch()
            try? w.write("limit = 30\n", to: Self.app)
            try? w.asksOwnRequest(on: w.branch)
        }
        let run = Task {
            await w.rounds.runCI(
                QueuedJob(pr: pr, kind: .ci, since: Rows.now), saved: nil,
                yields: ReviewRounds.maxYields - 1)
        }
        await ended(run)
        expectEqual(w.pushes, 1)
        expectEqual(w.turns, 0)
        expectEqual(w.mark?.question?.text, CIStop.session(.sessionBusy).question)
        #expect(FileManager.default.fileExists(atPath: w.ownRequestFile.plainPath))
        expectEqual(w.read(Self.app), "limit = 30\n")
        await w.end()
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
        expectEqual(w.turns, 0)
        #expect(w.prState.round == nil)
        #expect(w.prState.waiting == nil)
        #expect(w.mark?.handledHead == nil)
        #expect(w.mark?.question == nil)
        await w.show(.idle)
        _ = try await w.roundRuns(typed: 1)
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
        #expect(w.prompts.sends.isEmpty)
        #expect(w.held == nil)
        expectEqual(w.branch, w.head)
        expectEqual(w.mark?.question?.text.contains("the checks field of a fix"), true)
        await w.end()
    }

    // claude doesn't start, so the card says why and no poll tries it again.
    @Test func aSessionThatDoesntStartAsks() async throws {
        let w = try await CIWorld(try await .fresh())
        w.deps.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "No such model.") }
        await w.pollEnds()
        let why = StepReason(.claudeReported("No such model."))
        expectEqual(w.mark?.question?.text, CIStop.session(.startFailed(why)).question)
        expectEqual(w.mark?.question?.step, .again)
        expectEqual(
            w.events.values,
            ["Bifrost couldn't fix the failed checks of \(w.pr.text). \(why.log)"])
        #expect(w.notices.values.isEmpty)
        #expect(await w.starts() == nil)
        await w.end()
    }

    // Stop, a prompt that needs a person, and a session that went: nothing's pushed, the card says
    // which, what the agent had edited stays, and no round starts by itself. The Event log says why
    // too, but not for a stop, which was you.
    @Test(arguments: ["stopped", "blocked", "gone"])
    func aTurnThatEndsBadlyAsks(_ how: String) async throws {
        let w = try await CIWorld(try await .fresh())
        let round = try await w.roundRuns()
        let edit = CIWorld.lines("fixed")
        try w.write(edit, to: Self.test)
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
        expectEqual(w.mark?.question?.text, CIStop.session(failure).question)
        let line =
            switch how {
            case "stopped": nil as String?
            case "blocked": "The session stopped to ask for something."
            default: "The session went away before it finished."
            }
        expectEqual(
            w.events.values,
            line.map { ["Bifrost couldn't fix the failed checks of \(w.pr.text). \($0)"] } ?? [])
        #expect(w.notices.values.isEmpty)
        expectEqual(w.read(Self.test), edit)
        expectEqual(w.branch, w.head)
        expectEqual(w.mark?.fixes, 0)
        #expect(w.prState.lastError == nil)
        #expect(w.prState.round == nil)
        #expect(await w.starts() == nil)
        await w.end()
    }

    // Remove all clones takes the round along, and the failure is there for the next poll. A round
    // that went on after a restart doesn't know which failure came before it.
    @Test(arguments: [false, true])
    func removingTheClonesLeavesTheFailureUntried(afterRestart: Bool) async throws {
        let w = try await CIWorld(try await .fresh())
        var round = try await w.roundRuns()
        if afterRestart {
            try await w.restart()
            round = try #require(w.rounds.queue.task(of: w.pr))
            await w.show(.busy)
            let limit = w.deps.clock.now.offset + ReviewRounds.limit
            await waitUntil { w.deps.clock.nextDeadline?.offset == limit }
        }
        #expect(await w.rounds.removeAll(then: { nil }) == nil)
        await ended(round)
        #expect(w.prState.round == nil)
        #expect(w.mark?.question == nil)
        #expect(w.mark?.handledHead == nil)
        w.rounds.afterPoll(w.poll)
        #expect(!w.isAtRest)
        await w.end()
    }

    // The push went and its answer got lost, and so did the look on the branch after it. The fix
    // may be there, so it's in the chain, and a failure on it keeps the budget.
    @Test func aPushNobodyKnowsTheEndOfKeepsItsBudget() async throws {
        let plan = Steps.Plan(step: .first("git push"), cut: .lost(landed: true))
        let w = try await CIWorld(
            try await .running(), turn: .fixesTest, later: Self.again, plan: plan
        ) { $0.breakGit("fetch", after: "push") }
        await w.rest()
        try #require(w.branch != w.head)
        #expect(w.held == nil)
        expectEqual(w.mark?.question?.byClaude, false)
        expectEqual(w.mark?.chain, [w.head, w.branch])
        expectEqual(w.mark?.fixes, 1)
        w.breakGit(nil)
        let next = try await w.roundRuns(typed: 1)
        try expectEqual(w.input()["tried"]?.object?["fixes"], 1)
        try w.works(.asks)
        await w.show(.idle)
        await ended(next)
        expectEqual(w.pushes, 1)
        await w.end()
    }

    // MARK: - After a quit in the push

    // Whatever GitHub says by then, a fix that's on the branch is recorded, and one that isn't
    // never goes there without a click.
    @Test(
        arguments: [false, true],
        ["the same", "passed", "down", "no fetch", "closed", "merged", "off"])
    func aCutOffPushIsLookedForFirst(landed: Bool, _ now: String) async throws {
        var hub = now == "passed" ? Hub.passed : Hub()
        hub.isDown = now == "down"
        if ["closed", "merged"].contains(now) { hub.state = now.uppercased() }
        let w = try await CIWorld(
            try await .posting(landed: landed), hub: hub, later: hub,
            broken: now == "no fetch" ? "fetch" : nil, fixesCI: now != "off")
        await w.rest()
        #expect(!w.steps.names.contains("git push"))
        #expect((w.branch == w.head) != landed)
        #expect(w.prState.round == nil)
        expectEqual(w.mark?.fixes, 1)
        expectEqual(w.mark?.chain.count, 2)
        switch (now, landed) {
        case ("down", _), ("no fetch", _):
            expectEqual(w.held?.question.outOfDate, false)
            expectEqual(w.line, ProposalTexts.ciHeld(.maybePushed))
            expectEqual((w.mark?.question != nil), (now == "down"))
            expectEqual(w.notices.values, [.ciFixHeld(w.pr)])
        case (_, true):
            #expect(w.held == nil)
            expectEqual(w.mark?.chain, [w.head, w.branch])
            #expect(w.mark?.question == nil)
            #expect(w.events.values.isEmpty)
            expectEqual(w.polls.values.count, 1)
        case ("merged", false), ("off", false):
            #expect(w.held == nil)
            let why = now == "off" ? CIDropped.turnedOff : .merged
            expectEqual(w.events.values.first, why.eventLine(for: w.pr))
        default:
            expectEqual(w.held?.question.outOfDate, (now != "the same"))
            let why = now == "passed" ? CIUnused.passed : .closed
            expectEqual(
                w.events.values, (now == "the same" ? [] : [why.eventLine(for: w.pr)]))
        }
        if !landed || w.held != nil { await expectEqual(w.copyIsAt(), w.head) }
        // One that opens again with the same failure gets looked at again.
        if now == "closed", !landed { expectEqual(w.mark?.handled, []) }

        w.breakGit(nil)
        if now == "off" { w.fixesCI(true) }
        (w.hub, w.later) = (Hub(), .running)
        if landed || ["the same", "down", "no fetch"].contains(now) {
            // The card only speaks of the push, so when CI fails some other way by now, the first
            // click says that and the second one goes.
            if now == "down", !landed {
                w.hub = Self.again
                await expectEqual(w.apply(), .failed(ProposalTexts.ciUnclear(.cantTell)))
                expectEqual(w.branch, w.head)
            }
            // The next poll that shows it settles the rest, and a click does it for the other.
            await w.pollEnds()
            if w.held != nil { _ = await w.apply() }
            #expect(w.held == nil)
            expectEqual(w.mark?.chain, [w.head, w.branch])
            await expectEqual(w.ask(["rev-list", "--count", "\(w.head.hex)..feat"]), "1")
        } else if now != "merged" {
            // Somebody may have taken it off, so when the head fails again Bifrost asks and makes
            // no other one.
            let card = w.held?.change
            w.hub = Self.again
            await w.pollEnds()
            expectEqual(w.mark?.question?.text, ProposalTexts.ciFixTakenOff)
            expectEqual(w.held?.change, card)
            expectEqual(w.turns, 0)
            expectEqual(w.branch, w.head)
        }
        await w.end()
    }

    // The branch went with the PR, so nobody can say whether the fix was on it.
    @Test(arguments: ["CLOSED", "MERGED"])
    func aFixWhoseBranchIsGoneIsntLookedFor(_ state: String) async throws {
        let seed = try await Seed.posting(landed: false)
        let hub = Hub(state: state, head: seed.commits.head)
        let w = try await CIWorld(seed, hub: hub, later: hub) { w in
            _ = await w.ask(["update-ref", "-d", "refs/heads/feat"])
        }
        await w.rest()
        let isMerged = state == "MERGED"
        expectEqual(w.held?.question.outOfDate, (isMerged ? nil : true))
        expectEqual(
            w.events.values.first,
            isMerged
                ? CIDropped.branchGone.eventLine(for: w.pr)
                : CIUnused.closed.eventLine(for: w.pr))
        #expect(w.mark?.question == nil)
        #expect(w.notices.values.isEmpty)
        await expectEqual(w.copyIsAt(), w.head)
        // Nobody else has the fix of a merged one any more, and the other one is on its card.
        let saved = await w.repos.saved.list()
        expectEqual(saved.map { $0.reasons.map(\.kind) }, isMerged ? [[.earlierCommits]] : [])
        await w.end()
    }

    // Bifrost quits twice in a row. The second start finds the fix on its card and leaves it.
    @Test func aSecondRestartChangesNothing() async throws {
        let w = try await CIWorld(try await .posting(landed: false), hub: .passed)
        await w.rest()
        let fix = try #require(w.held).change.commit
        try await w.restart()
        await w.rest()
        expectEqual(w.held?.change.commit, fix)
        expectEqual(w.held?.question.outOfDate, true)
        await expectEqual(w.refs(), [fix])
        expectEqual(w.mark?.fixes, 1)
        expectEqual(w.branch, w.head)
        expectEqual(w.events.values, [CIUnused.passed.eventLine(for: w.pr)])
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
            #expect(await w.repos.saved.list().isEmpty)
            #expect(w.events.values.isEmpty)
            await w.end()
        }
    }

    // GitHub signed the fix itself and somebody pushed on top, so only the branch knows. A poll
    // finds it, or a click on Apply, also with signing turned off since. Nobody has seen the
    // checks of a fix that a start puts on its card.
    @Test(arguments: [false, true])
    func aSignedFixIsFoundUnderOtherCommits(byClick: Bool) async throws {
        let w = try await CIWorld(try await .posting(landed: false), hub: Hub(isDown: true))
        await w.rest()
        try #require(w.held != nil)
        #expect(w.held?.question.checks == nil)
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
        expectEqual(w.held?.question.outOfDate, false)
        w.breakGit(nil)
        if byClick {
            await expectEqual(w.apply(), .done(pushed: w.commits.signed))
        } else {
            await w.pollEnds()
        }
        #expect(w.held == nil)
        expectEqual(w.mark?.chain.contains(w.commits.signed), true)
        await w.end()
    }

    // git can't read the finished fix. Bifrost keeps trying at the polls, and it isn't lost.
    @Test func aFixGitCantReadIsTriedAgain() async throws {
        let w = try await CIWorld(try await .posting(landed: false), broken: "cat-file")
        await w.rest()
        let fix = try #require(w.mark?.question?.fix)
        #expect(w.held == nil)
        expectEqual(w.mark?.chain, [w.head, fix])
        // While a round has the fix in hand, an answer isn't taken. Another try says nothing new.
        let lines = w.events.values
        w.rounds.afterPoll(w.poll)
        #expect(await !w.rounds.answerCI(w.pr, .text("Pin it.")))
        await w.rest()
        expectEqual(w.mark?.question?.fix, fix)
        expectEqual(w.events.values, lines)
        w.breakGit(nil)
        await w.pollEnds()
        expectEqual(w.held?.change.commit, fix)
        #expect(w.mark?.question == nil)
        expectEqual(w.mark?.fixes, 1)
        await w.end()

        let v = try await CIWorld(try await .posting(landed: false), broken: "cat-file")
        await v.rest()
        for _ in 1...3 { await v.pollEnds() }
        expectEqual(v.mark?.question?.text, ProposalTexts.ciFixUnreadable)
        #expect(await v.starts() == nil)
        expectEqual(v.turns, 0)
        // It says that it has given up, once.
        let given =
            "Reviews: git still can't read the finished CI fix for \(v.pr.text), so Bifrost has "
            + "stopped trying."
        expectEqual(v.events.values.filter { $0 == given }, [given])
        expectEqual(v.events.values.last, given)
        // It doesn't hold up the PR: the next failure gets its round, and so does an answer.
        v.breakGit(v.mark?.question?.fix?.hex)
        v.land(v.commits.person)
        v.later = Hub()
        _ = try await v.roundRuns(typed: 1)
        expectEqual(v.mark?.chain, [v.commits.person])
        await v.end()
    }

    // The head passes while git can't read the fix. A pass ends no question that keeps a fix, so
    // once git can, it's kept as unused like any other.
    @Test func aFixGitCouldntReadIsKeptAfterAPass() async throws {
        let w = try await CIWorld(try await .posting(landed: false), broken: "cat-file")
        await w.rest()
        let fix = try #require(w.mark?.question?.fix)
        w.hub = .passed
        await w.pollEnds()
        expectEqual(w.mark?.question?.fix, fix)
        w.breakGit(nil)
        await w.pollEnds()
        expectEqual(w.held?.change.commit, fix)
        expectEqual(w.held?.question.outOfDate, true)
        #expect(w.mark?.question == nil)
        expectEqual(w.branch, w.head)
        await w.end()
    }

    // Once a poll is done with it, an answer takes over from a fix that git couldn't read.
    @Test func anAnswerTakesOverFromAnUnreadableFix() async throws {
        let w = try await CIWorld(try await .posting(landed: false), broken: "cat-file")
        await w.rest()
        w.breakGit(nil)
        #expect(await w.rounds.answerCI(w.pr, .text("Pin it.")))
        expectEqual(w.mark?.question?.answer, "Pin it.")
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
        expectEqual(w.mark?.question?.text.hasPrefix("Bifrost couldn't push Huginn's fix"), true)
        #expect(w.mark?.question?.fix == nil)
        #expect(w.held == nil)
        expectEqual(w.mark?.chain, [w.head, gone])
        #expect(await w.starts() == nil)
        w.hub = .passed
        #expect(await w.starts() == nil)
        #expect(w.mark?.question == nil)
        w.hub = Self.again
        await w.pollEnds()
        expectEqual(w.mark?.question?.text, ProposalTexts.ciFixTakenOff)
        expectEqual(w.turns, 0)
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
        expectEqual(w.mark?.question?.text, ProposalTexts.ciFixTakenOff)
        expectEqual(w.turns, 0)
        expectEqual(w.notices.values, [.needsYou(w.pr, questions: 1)])
        #expect(await w.starts() == nil)
        await w.rest()
        #expect(await w.rounds.answerCI(w.pr, .text("Try once more.")))
        #expect(!w.isAtRest)
        await w.end()
    }

    // MARK: - A fix on its card

    // Apply pushes the very commit that was held, and asks nobody for a review.
    @Test func applyPushesTheHeldCommit() async throws {
        let w = try await CIWorld(try await .held())
        let fix = try #require(w.held).change.commit, line = try #require(w.line)
        w.hub = Self.again
        // The failure isn't the one it was made for, so the first click only says so, and the card
        // still says why the fix waits.
        let said = ProposalTexts.ciUnclear(.cantTell)
        await expectEqual(w.apply(), .failed(said))
        expectEqual(w.line, ProposalTexts.ciHeld(line, now: .cantTell))
        expectEqual(w.branch, w.head)
        await expectEqual(w.apply(), .done(pushed: fix))
        expectEqual(w.branch, fix)
        expectEqual(w.mark?.chain, [w.head, fix])
        #expect(w.held == nil)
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
            expectEqual(why, (passes ? ProposalTexts.fixesChanged : nil))
            expectEqual(w.held?.question.outOfDate, passes)
            if !passes {
                try await expectEqual(w.rounds.push(made.push, on: w.pr, sends: true), fix)
                await w.rounds.landed(made.push, on: w.pr)
                expectEqual(w.branch, fix)
                #expect(w.held == nil)
                expectEqual(w.mark?.chain, [w.head, fix])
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
        await expectEqual(w.apply(), .outOfDate)
        expectEqual(w.branch, before)
        expectEqual(w.held?.question.outOfDate, true)
        #expect(w.prState.outbox == nil)
        await w.end()
    }

    // The fix is on the branch already: a poll sees it there, or a click finds it. It can also be a
    // held one, whose Apply a round for the PR's comments took back while GitHub was down.
    @Test(arguments: ["a poll", "a click", "a poll after another round"])
    func aFixThatGotThereAnywayIsRecorded(_ how: String) async throws {
        let down = Hub(isDown: true), isTakenBack = how == "a poll after another round"
        let w: CIWorld
        if isTakenBack {
            let plan = Steps.Plan(step: .first("git push"), cut: .quitAfter)
            w = try await CIWorld(try await .held(), later: down, plan: plan)
            _ = await w.apply()
            try await w.restart()
            await w.rounds.handle(w.pr, copilot: false)
        } else {
            w = try await CIWorld(try await .posting(landed: true), hub: down, later: down)
        }
        await w.rest()
        try #require(w.held?.question.outOfDate == false && w.branch != w.head)
        #expect(w.prState.outbox == nil)
        w.later = .passed
        if how == "a click" {
            await expectEqual(w.apply(), .done(pushed: w.branch))
        } else {
            await w.pollEnds()
        }
        #expect(w.held == nil)
        expectEqual(w.mark?.chain, [w.head, w.branch])
        expectEqual(w.mark?.fixes, 1)
        #expect(w.mark?.question == nil)
        #expect(!w.steps.names.contains("git push"))
        await w.end()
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
        expectEqual((w.prState.outbox != nil), (now == "down"))
        expectEqual(w.branch, w.head)
        expectEqual(w.held?.question.outOfDate, (now == "passed"))
        for _ in 1...5 { await w.pollEnds() }
        #expect(w.prState.outbox == nil)
        #expect(w.held != nil)
        expectEqual(w.branch, w.head)
        await w.end()
    }

    // Nobody can check it for a few polls, so it goes back to its card with one line, and holds up
    // the PR no longer. One whose push had begun may be on GitHub, so it's in the chain.
    @Test(arguments: [false, true])
    func anApplyNobodyCanCheckGoesBack(pushBegan: Bool) async throws {
        let w = try await CIWorld(
            try await .applying(pushBegan: pushBegan), hub: Hub(isDown: true))
        let (line, fix) = (w.line, try #require(w.held).change.commit)
        for _ in 1..<5 { await w.pollEnds() }
        #expect(w.prState.outbox != nil)
        #expect(w.events.values.isEmpty)
        for _ in 1...2 { await w.pollEnds() }
        #expect(w.prState.outbox == nil)
        let why = pushBegan ? CIHoldReason.maybePushed : .cantTell
        expectEqual(w.events.values, [ProposalTexts.ciApplyHeld(w.pr, [why])])
        expectEqual(w.line, ProposalTexts.ciHeld(line, now: why))
        expectEqual(w.held?.question.outOfDate, false)
        expectEqual(w.mark?.chain, (pushBegan ? [w.head, fix] : [w.head]))
        expectEqual(w.branch, w.head)
        await w.end()
    }

    // GitHub is back and the same failure still stands, so the Apply goes on by itself. The one
    // read that says so is the last thing before the push.
    @Test func aKeptApplyGoesByOneRead() async throws {
        let w = try await CIWorld(
            try await .applying(pushBegan: false), hub: Hub(isDown: true))
        let fix = try #require(w.held).change.commit
        await w.pollEnds()
        #expect(w.prState.outbox != nil)
        w.hub = Hub()
        let before = w.steps.names.count
        await w.pollEnds()
        expectEqual(w.branch, fix)
        expectEqual(w.mark?.chain, [w.head, fix])
        let steps = w.steps.names.dropFirst(before)
        expectEqual(
            steps.filter { $0.hasPrefix("read ") || $0 == "git push" },
            ["read \(HeadQueries.name)", "git push"])
        await w.end()
    }

    // Try again on an Apply that stopped is a click like the first, so it says what CI does.
    @Test func tryAgainOnAnApplyIsAClick() async throws {
        let w = try await CIWorld(try await .applying(pushBegan: false), hub: .running)
        let pr = w.pr, fix = try #require(w.held).change.commit
        await w.store.update { $0.prs[pr]?.outbox?.stopped = true }
        await w.rounds.tryAgain(pr)
        await w.rest()
        expectEqual(w.branch, w.head)
        expectEqual(w.prState.lastError, ProposalTexts.ciUnclear(.running))
        await w.rounds.tryAgain(pr)
        await w.rest()
        expectEqual(w.branch, fix)
        #expect(w.held == nil)
        #expect(w.prState.lastError == nil)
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
        #expect(w.prState.outbox == nil)
        #expect(w.held == nil)
        expectEqual(w.branch, w.head)
        expectEqual(w.events.values.count, 1)
        expectEqual(w.mark?.userHandles, (pushBegan ? w.head : nil))
        await w.end()
    }

    // A request round sends what an earlier one left first, but not a fix that nobody can say is
    // still needed.
    @Test func aRequestRoundNeverSendsAKeptCIFix() async throws {
        let w = try await CIWorld(
            try await .applying(pushBegan: false), hub: Hub(isDown: true))
        let line = w.line
        await w.rounds.handle(w.pr, copilot: false)
        await w.rest()
        expectEqual(w.branch, w.head)
        expectEqual(w.held?.question.outOfDate, false)
        expectEqual(w.line, ProposalTexts.ciHeld(line, now: .cantTell))
        #expect(w.prState.outbox == nil)
        #expect(w.events.values.contains(ProposalTexts.ciApplyHeld(w.pr, [.cantTell])))
        await w.end()
    }

    // The commit went from the clone. The failure gets another fix, unless the first one may have
    // been on the branch. Then only your answer to the question about it does that.
    @Test(arguments: [false, true])
    func aFixThatsGoneFromTheClone(mayHaveBeenPushed: Bool) async throws {
        let w = try await CIWorld(
            try await mayHaveBeenPushed ? .posting(landed: false) : .held())
        await w.rest()
        try FileManager.default.removeItem(at: w.repos.layout.clone(w.pr.repo))
        let end = await w.apply(), lost = mayHaveBeenPushed ? LostFix.leftToUser : .madeAgain
        expectEqual(end, .lost(lost))
        #expect(w.held == nil)
        expectEqual(w.branch, w.head)
        expectEqual(w.events.values.last, ProposalTexts.ciFixLostEvent(w.pr, lost))
        w.hub = Self.again
        let starts = await w.starts()
        expectEqual((starts == nil), mayHaveBeenPushed)
        if mayHaveBeenPushed {
            await w.rest()
            let question = w.rounds.ciQuestion(of: w.pr)?.question
            expectEqual(question?.text, ProposalTexts.ciFixMayHaveGone)
            #expect(await w.rounds.answerCI(w.pr, .text("Try it again.")))
            #expect(w.mark?.userHandles == nil)
            #expect(!w.isAtRest)
        }
        await w.end()
    }

    // git has a bad moment, which says nothing about the fix or about where it is.
    @Test(arguments: ["for-each-ref", "merge-base"])
    func aBadMomentOfGitLeavesTheCardAlone(_ verb: String) async throws {
        let w = try await CIWorld(try await .held(), broken: verb)
        if verb == "merge-base" { w.land(w.commits.person) }
        let card = w.held?.question, before = w.branch
        await expectEqual(w.apply(), .failed(ProposalTexts.couldntReadChange))
        expectEqual(w.held?.question, card)
        #expect(w.prState.outbox == nil)
        expectEqual(w.branch, before)
        // The same click works once git does.
        w.breakGit(nil)
        let fix = try #require(w.held).change.commit
        await expectEqual(
            w.apply(), verb == "merge-base" ? .outOfDate : .done(pushed: fix))
        await w.end()
    }

    // The head passed, so nobody needs the fix, and then it fails again. The next fix takes its
    // place on the card and in the clone, and both count.
    @Test func aNewFixTakesThePlaceOfAnUnusedOne() async throws {
        let w = try await CIWorld(try await .held(), hub: .passed)
        let old = try #require(w.held).change.commit
        await w.pollEnds()
        expectEqual(w.held?.question.outOfDate, true)
        w.hub = Self.again
        try await w.round(.fixes([Self.app: Data("limit = 30\n".utf8)]), typed: 1)
        let new = try #require(w.held)
        #expect(new.change.commit != old && !new.question.outOfDate)
        await expectEqual(w.refs(), [new.change.commit])
        expectEqual(w.mark?.fixes, 2)
        expectEqual(w.mark?.chain, [w.head])
        await w.end()
    }

    // Revise gives the agent your notes and one more fix, and the old one goes.
    @Test func askForChangesStartsARoundWithYourNotes() async throws {
        let w = try await CIWorld(try await .held(), hub: .running)
        let fix = try #require(w.held).change.commit
        #expect(await !w.rounds.rework(w.pr, item: CIHold.item, notes: "Only the test."))
        expectEqual(
            w.line?.contains(ProposalTexts.ciUnclear(.running).prefix(10).dropFirst(3)), true)
        w.hub = .passed
        #expect(await !w.rounds.rework(w.pr, item: CIHold.item, notes: "Only the test."))
        expectEqual(w.held?.question.outOfDate, true)
        await w.end()

        let v = try await CIWorld(try await .held())
        #expect(await v.rounds.rework(v.pr, item: CIHold.item, notes: "Only the test."))
        #expect(v.held == nil)
        _ = try await v.roundRuns(typed: 1)
        await expectEqual(HeldChanges(git: v.repos.git).find(fix, pr: v.pr), .gone)
        try expectEqual(v.input()["answer"]?.object?["answer"], "Only the test.")
        try expectEqual(v.input()["allowed"], ["fix", "retry"])
        await v.end()
    }

    // The same with a server that the agent left running in the session, which goes for your notes.
    @Test func yourNotesOnAFixStopACommand() async throws {
        let w = try await CIWorld(try await .held()) { $0.resumesWhatItStops() }
        await w.leavesACommand()
        #expect(await w.rounds.rework(w.pr, item: CIHold.item, notes: "Only the test."))
        await w.isStopped()
        _ = try await w.roundRuns()
        let resumed = w.deps.calls.claudeRuns.last { $0.first == "--bg" }
        expectEqual(resumed?.dropFirst().first, "--resume")
        try expectEqual(w.input()["answer"]?.object?["answer"], "Only the test.")
        await w.end()
    }

    // Dismiss on the card drops the fix and leaves the head to you, but only a fix that's
    // still current says anything about the head.
    @Test func handlingAHeldFixYourselfStopsTheRounds() async throws {
        for passed in [false, true] {
            let w = try await CIWorld(try await .held(), hub: passed ? .passed : Hub())
            let fix = try #require(w.held).change.commit
            await w.pollEnds()
            expectEqual(w.held?.question.outOfDate, passed)
            // It isn't a question that you could answer.
            #expect(await !w.rounds.answerQuestions(w.pr, [CIHold.item: .text("Push it.")]))
            #expect(await w.rounds.answerQuestions(w.pr, [CIHold.item: .handleMyself]))
            await expectEqual(HeldChanges(git: w.repos.git).find(fix, pr: w.pr), .gone)
            await w.rest()
            w.hub = Self.again
            #expect(w.held == nil)
            let starts = await w.starts()
            expectEqual((starts != nil), passed)
            await w.end()
        }
    }
}
