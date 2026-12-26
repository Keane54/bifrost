// A PR of the user that the poll no longer lists, as it merged, closed or just isn't in GitHub's
// answer: what goes of its copy, its session and its cards, and what must stay because it's
// somebody's work. When each of them goes is in AwayRuleTests.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("a PR that went away", .timeLimit(.minutes(3)), .tags(.realProcess))
struct AwayJourneyTests {
    private static let day = Duration.seconds(24 * 60 * 60)

    private func isThere(_ w: CIWorld) -> Bool {
        FileManager.default.fileExists(atPath: w.worktree)
    }
    private func removesSession(_ w: CIWorld) -> Bool {
        w.deps.calls.claudeRuns.contains(["rm", "abcdef12"])
    }

    // A reply that a round never sent.
    private func leavesAReply(_ w: CIWorld) async throws {
        let outbox = Outbox(
            headSHA: w.head, mergeBase: w.head, startedAt: Rows.at(-10), seen: [:],
            posts: [try Posts.reply("PRRT_1", "Done.")])
        await w.store.update { [pr = w.pr] in $0.prs[pr]?.outbox = outbox }
    }

    // GitHub's own words for it, whichever commit is on the branch.
    private func goes(_ w: CIWorld, _ state: String) {
        (w.hub.state, w.later.state) = (state, state)
    }

    // MARK: - Merged

    // A copy with nothing of its own in it goes with the session, and nobody hears of it. A fix
    // that a rebase took off the branch is still Bifrost's own.
    @Test(arguments: [false, true])
    func aMergeCleansUpWithoutAWord(rebased: Bool) async throws {
        let seed = rebased ? try await Seed.after("fixed", .fixes) : try await Seed.idle()
        let w = try await CIWorld.asked(seed)
        if rebased {
            #expect(w.branch != w.head)
            w.land(w.commits.person)
            _ = await w.ask(
                [
                    "fetch", "-q", "origin", "+refs/heads/feat:refs/remotes/origin/feat",
                    "+refs/pull/7/head:refs/bifrost/pr/7",
                ], in: .clone)
        }
        goes(w, "MERGED")
        await w.pollWithoutThePR()
        #expect(!isThere(w))
        #expect(removesSession(w))
        await expectEqual(w.saved().count, 0)
        #expect(w.prState.requestSession == nil)
        #expect(w.events.values.isEmpty, "\(w.events.values)")
        await w.end()
    }

    // Anything that isn't on GitHub is saved, also when it came while Bifrost was looking.
    @Test(arguments: [
        "a file", "a commit", "a file in the look", "a commit in the look", "a file made for you",
    ])
    func aMergeSavesWhatIsNotOnGitHub(_ what: String) async throws {
        let w = try await CIWorld.asked(try await .idle())
        let copy = w.worktree
        let commits = what.hasPrefix("a commit")
        let work: @Sendable () -> Void = {
            try? "mine\n".write(toFile: copy + "/mine.txt", atomically: false, encoding: .utf8)
            guard commits else { return }
            for arguments in [
                ["add", "mine.txt"],
                ["-c", "user.name=a", "-c", "user.email=a@example.com", "commit", "-qm", "mine"],
            ] {
                let git = Process()
                git.executableURL = URL(filePath: testGit)
                git.arguments = ["-C", copy] + arguments
                try? git.run()
                git.waitUntilExit()
            }
        }
        let input = CIWorld.layout(w.root).inputFolder(w.pr.repo, number: 7)
        if what == "a file made for you" {
            try "text\n".write(
                to: input.appending(path: "notes.md"), atomically: false, encoding: .utf8)
        } else if what.hasSuffix("the look") { w.whenGit("rev-list", 1, work) } else { work() }
        goes(w, "MERGED")
        await w.pollWithoutThePR()
        let saved = await w.saved()
        expectEqual(saved.count, 1)
        let folder = try #require(saved.first?.folder?.plainPath)
        let (file, text) =
            what == "a file made for you" ? ("notes.md", "text\n") : ("mine.txt", "mine\n")
        let found = [folder + "/" + file, folder + "/../input/" + file].contains {
            (try? String(contentsOfFile: $0, encoding: .utf8)) == text
        }
        #expect(found, "\(folder)")
        #expect(!isThere(w))
        expectEqual(w.events.values.count, 1)
        try await w.pass(WorkRule.readRetry)
        await w.pollWithoutThePR()
        expectEqual(w.events.values.count, 1)
        await w.end()
    }

    // The agent worked when it merged. The round stops and sends nothing, and the copy only goes
    // once Bifrost knows that the agent has stopped.
    @Test(arguments: [false, true])
    func aMergeStopsTheRound(isProved: Bool) async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        try w.does(.fixes)
        if isProved { w.deps.stopEmptiesTheList() } else {
            w.deps.calls.answerClaude { ExecResult(.exited($0.first == "stop" ? 1 : 0)) }
        }
        goes(w, "MERGED")
        await w.pollWithoutThePR()
        await ended(round)
        #expect(w.writes.isEmpty)
        expectEqual(w.pushes, 0)
        #expect(w.prState.round == nil)
        #expect(w.notices.values.isEmpty)
        try await w.pass(WorkRule.readRetry)
        await w.pollWithoutThePR()
        expectEqual(isThere(w), !isProved)
        expectEqual(w.read(CIWorld.test), isProved ? nil : CIWorld.lines("fixed"))
        await w.end()
    }

    // You have its session open in a terminal, or you gave it a name and it's yours now. The cards
    // go, and nothing stops and nothing moves. A terminal only puts that off until you're done.
    @Test(arguments: [false, true])
    func aSessionOfYoursOutlivesAMerge(isRenamed: Bool) async throws {
        let w = try await CIWorld.asked(try await .holding())
        if isRenamed {
            #expect(w.deps.registry.setAlias(CIWorld.session, "mine"))
        } else {
            await w.deps.openInTerminal("abcdef12")
        }
        goes(w, "MERGED")
        for _ in 1...2 {
            await w.pollWithoutThePR()
            #expect(isThere(w))
            #expect(w.prState.requestSession != nil)
            #expect(!w.deps.calls.claudeRuns.contains { ["stop", "rm"].contains($0.first) })
            #expect(w.prState.questions.isEmpty)
            await expectEqual(w.heldRefs(), [])
            expectEqual(
                w.events.values,
                [
                    "Reviews: \(w.pr.text) was merged. Bifrost kept its copy where it is, because "
                        + "you have a session in it.",
                    "Reviews: \(w.pr.text) was merged, so Bifrost deleted 1 proposal.",
                ])
            try await w.pass(WorkRule.readRetry)
        }
        if isRenamed { return await w.end() }
        await w.deps.openInTerminal(nil)
        try await w.pass(WorkRule.readRetry)
        await w.pollWithoutThePR()
        #expect(!isThere(w))
        #expect(removesSession(w))
        await w.end()
    }

    // Git is still making the copy for a round. A merge waits for that and then takes the whole
    // copy, and a PR that's only left out keeps its round, however long it's been.
    @Test(arguments: [false, true])
    func aCopyThatGitIsMakingStays(merges: Bool) async throws {
        let w = try await CIWorld.asked(try await .commented())
        await w.rest()
        let gate = TestGate()
        w.whenGit("worktree") { await gate.pass() }
        await w.polled()
        await gate.waitUntilHolding()
        if merges { goes(w, "MERGED") }
        await w.pollWithoutThePR()
        if !merges {
            try await w.pass(Self.day)
            await w.pollWithoutThePR()
            #expect(w.prState.leftOutSince != nil)
        }
        expectEqual(w.rounds.queue.halt(of: w.pr), merges ? .requestGone : nil)
        #expect(w.rounds.queue.runningJob(of: w.pr) != nil)
        #expect(w.prState.round != nil)
        #expect(isThere(w))
        gate.openAll()
        if merges {
            await w.rest()
            expectEqual(w.turns, 0)
            await w.pollWithoutThePR()
            #expect(!isThere(w))
            await expectEqual(w.saved().count, 0)
        } else {
            _ = try await w.roundRuns()
        }
        #expect(w.events.values.isEmpty, "\(w.events.values)")
        await w.end()
    }

    // GitHub didn't say what became of it, so nothing goes, and the next poll asks again.
    @Test func aReadThatFailsKeepsEverything() async throws {
        let w = try await CIWorld.asked(try await .idle())
        goes(w, "MERGED")
        w.hub.isDown = true
        await w.pollWithoutThePR()
        #expect(isThere(w))
        #expect(w.prState.requestSession != nil)
        w.hub.isDown = false
        await w.pollWithoutThePR()
        #expect(!isThere(w))
        #expect(w.prState.requestSession == nil)
        await w.end()
    }

    // A real Swift build, by a script of a script with what the round gave its session, goes to
    // Bifrost's folder and goes with the copy. One that doesn't know that variable, as an older
    // SwiftPM, builds in the copy, which is saved for its new files.
    @Test func aSwiftBuildOfTheAgentGoesWithTheCopy() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.rest()
        let flag = try #require(w.sessionStart.firstIndex(of: "--settings"))
        let settings = try JSONDecoder().decode(
            JSONValue.self, from: Data(w.sessionStart[flag + 1].utf8))
        let given = try #require(settings.object?["env"]?.object).compactMapValues(\.string)
        expectEqual(Array(given.keys), ["SWIFTPM_BUILD_DIR"])
        for (path, text) in [
            "Package.swift": """
            // swift-tools-version: 5.9
            import PackageDescription
            let package = Package(name: "tiny", targets: [.executableTarget(name: "tiny")])
            """,
            "Sources/tiny/main.swift": "print(1)",
            "check.sh": "sh scripts/build.sh",
            // The tests run in a sandbox, and macOS refuses SwiftPM's own inside it.
            "scripts/build.sh": """
            swift build --disable-sandbox --cache-path "$HOME/cache" \\
                --config-path "$HOME/config" --security-path "$HOME/security"
            """,
        ] { try w.save(text + "\n", at: path) }
        let home = ["PATH": "/usr/bin:/bin", "HOME": w.root + "/builds"]
        func builds(_ variables: [String: String]) async {
            let result = await ProcessRunner().run(
                Command(
                    "/bin/sh", ["check.sh"], directory: w.worktree,
                    environment: home.merging(variables) { $1 }, timeout: .seconds(120)))
            #expect(result.succeeded, "\(result.stdout)\(result.stderr)")
        }
        func hasOne(_ folder: String) -> Bool {
            let names = FileManager.default.enumerator(atPath: folder)?.compactMap { $0 as? String }
            return names?.contains { $0.hasSuffix("/tiny") } == true
        }
        let input = CIWorld.layout(w.root).inputFolder(w.pr.repo, number: 7).plainPath
        await builds(given)
        #expect(hasOne(input + "/build"))
        #expect(!FileManager.default.fileExists(atPath: w.worktree + "/.build"))
        await builds([:])
        #expect(hasOne(w.worktree + "/.build"))
        goes(w, "MERGED")
        await w.pollWithoutThePR()
        #expect(!hasOne(input))
        let saved = try #require(await w.saved().first?.folder).plainPath
        #expect(hasOne(saved + "/.build"))
        await w.end()
    }

    // MARK: - Closed

    // "Closed" comes in when a later poll has listed the PR again, so it's open and its round goes
    // on.
    @Test func anOldAnswerStopsNothing() async throws {
        let w = try await CIWorld.asked(try await .commented())
        let round = try await w.roundRuns()
        goes(w, "CLOSED")
        let gate = TestGate()
        w.github.onRead = { if $0 == RequestQueries.stateName { await gate.pass() } }
        w.rounds.afterPoll(Rows.answer(mine: []))
        await gate.waitUntilHolding()
        w.rounds.afterPoll(w.poll)
        gate.openAll()
        await w.rounds.sideWork.waitForEnd(of: .cleanUp, on: w.pr)
        #expect(w.rounds.queue.halt(of: w.pr) == nil)
        #expect(w.prState.leftOutSince == nil)
        goes(w, "OPEN")
        try w.does(.fixes)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.pushes, 1)
        await w.end()
    }

    // Replies that a round never sent wait for Try again as long as a card does, and the copy
    // waits with them.
    @Test func aCloseKeepsUnsentRepliesForThirtyDays() async throws {
        let w = try await CIWorld.asked(try await .idle()) { try await leavesAReply($0) }
        goes(w, "CLOSED")
        await w.pollWithoutThePR()
        try await w.pass(Self.day)
        await w.pollWithoutThePR()
        #expect(w.prState.outbox != nil)
        #expect(isThere(w))
        #expect(w.prState.requestSession != nil)
        try await w.pass(Self.day * 29)
        await w.pollWithoutThePR()
        #expect(w.prState.outbox == nil)
        #expect(!isThere(w))
        #expect(w.prState.requestSession == nil)
        #expect(w.events.values.isEmpty)
        await w.end()
    }

    // The copy goes after a day and the card stays, so a click still sends its change when the PR
    // opens again. After 30 days it goes as well, with its commit, and the Event log says so.
    @Test(arguments: [false, true])
    func aCloseKeepsTheCardsForThirtyDays(reopens: Bool) async throws {
        let w = try await CIWorld.asked(try await .holding())
        let held = try #require(w.change("PRRT_1"))
        let ref = HeldRef(number: 7, commit: held.commit).name
        goes(w, "CLOSED")
        await w.pollWithoutThePR()
        #expect(isThere(w))
        for _ in 1...2 {
            try await w.pass(Self.day)
            await w.pollWithoutThePR()
            #expect(!isThere(w))
            #expect(removesSession(w))
            expectEqual(w.change("PRRT_1"), held)
            await expectEqual(w.heldRefs(), [ref])
        }
        #expect(w.events.values.isEmpty)
        if reopens {
            goes(w, "OPEN")
            await w.pollEnds()
            expectEqual(w.turns, 0)
            #expect(w.prState.keptSince == nil)
            let one = try Rows.node("PRRT_1")
            _ = await w.rounds.applyProposals(w.pr, items: [one])
            await w.rest()
            expectEqual(w.branch, held.commit)
            expectEqual(w.replies("PRRT_1"), [w.fixedBy])
        } else {
            try await w.pass(Self.day * 28)
            await w.pollWithoutThePR()
            #expect(w.prState.questions.isEmpty)
            await expectEqual(w.heldRefs(), [])
            expectEqual(
                w.events.values,
                [
                    "Reviews: \(w.pr.text) has been closed for 30 days, so Bifrost deleted "
                        + "1 proposal."
                ])
        }
        await w.end()
    }

    // MARK: - Left out

    // GitHub's search can leave out an open PR for good. A clean copy goes after a day, counted
    // over a restart. One with your work in it stays, and so does one that a reply still waits
    // for, with one line to say so.
    @Test(arguments: ["nothing", "a file", "a reply"])
    func anOpenPRThatIsLeftOutKeepsYourWork(_ what: String) async throws {
        let stays = what != "nothing"
        let w = try await CIWorld.asked(try await .idle()) {
            if what == "a file" { try $0.save("mine\n", at: "mine.txt") }
            if what == "a reply" { try await leavesAReply($0) }
        }
        await w.pollWithoutThePR()
        #expect(isThere(w))
        // A kill before the time is saved only starts it over.
        #expect(await w.store.update { _ in })
        try await w.restart()
        try await w.pass(Self.day - .seconds(60))
        await w.pollWithoutThePR()
        #expect(isThere(w))
        for _ in 1...2 {
            try await w.pass(WorkRule.readRetry)
            await w.pollWithoutThePR()
            expectEqual(isThere(w), stays)
            expectEqual(
                w.events.values,
                stays
                    ? [
                        "Reviews: GitHub's search hasn't listed \(w.pr.text) for a day. Bifrost "
                            + "kept its copy where it is, because it has changes that aren't on "
                            + "GitHub."
                    ] : [])
        }
        await expectEqual(w.saved().count, 0)
        guard stays else { return await w.end() }
        expectEqual(w.read("mine.txt"), what == "a file" ? "mine\n" : nil)
        expectEqual(w.prState.outbox != nil, what == "a reply")
        #expect(!removesSession(w))
        // It's back, so the time starts over.
        await w.pollEnds()
        #expect(w.prState.leftOutSince == nil)
        await w.end()
    }

    // The list of your pull requests was cut short or came with an error, so this one may just be
    // missing from it. Only a merge cleans up, or a list that's always too long would keep every
    // finished copy.
    @Test(arguments: [("MERGED", true), ("MERGED", false), ("CLOSED", true), ("OPEN", false)])
    func aPartOfTheListOnlyCleansUpAMerge(_ state: String, isCut: Bool) async throws {
        let w = try await CIWorld.asked(try await .idle())
        goes(w, state)
        var poll = Rows.answer(mine: [], errors: isCut ? [] : ["Something went wrong."])
        poll.mineCut = isCut
        await w.pollWithoutThePR(poll)
        expectEqual(isThere(w), state != "MERGED")
        expectEqual(removesSession(w), state == "MERGED")
        #expect(w.prState.leftOutSince == nil && w.prState.keptSince == nil)
        await w.end()
    }

    // MARK: - Remove all clones

    // Bifrost quit while a round sent its replies, and nothing goes on with them yet. The round
    // goes like any other, and what it hadn't sent waits for Try again.
    @Test func removeAllEndsARoundThatNothingRuns() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        try await leavesAReply(w)
        await w.store.update { [pr = w.pr, head = w.head] in
            $0.prs[pr]?.round = ActiveRound(
                phase: .posting, startedAt: Rows.at(-10), at: Rows.at(-10), headSHA: head,
                baseSHA: head, kind: .request)
        }
        #expect(await w.rounds.removeAll { nil } == nil)
        #expect(w.prState.round == nil && w.prState.outbox != nil)
        #expect(w.prState.lastError != nil)
        await w.end()
    }

    @Test func removeAllTakesTheSessionToo() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.pollEnds()
        #expect(await w.rounds.removeAll { nil } == nil)
        #expect(removesSession(w))
        #expect(w.prState.requestSession == nil)
        await w.end()
    }

    // The folders go once a clean-up that runs has ended, as both work on the same copy.
    @Test func removeAllWaitsForACleanUp() async throws {
        let w = try await CIWorld.asked(try await .idle())
        await w.rest()
        let (gate, rounds, pr) = (TestGate(), w.rounds, w.pr)
        w.github.onRead = { if $0 == RequestQueries.stateName { await gate.pass() } }
        rounds.afterPoll(Rows.answer(mine: []))
        await gate.waitUntilHolding()
        let hadEnded = Recorder<Bool>()
        let removal = Task {
            await rounds.removeAll {
                hadEnded.record(!rounds.sideWork.runs(.cleanUp, on: pr))
                return nil
            }
        }
        // Long enough for a removal that doesn't wait to get to the folders.
        try await Task.sleep(for: .milliseconds(300))
        gate.openAll()
        #expect(await ended(removal) == nil)
        expectEqual(hadEnded.values, [true])
        await w.end()
    }
}
