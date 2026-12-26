// Conflict rounds from end to end on a real git (docs/behaviour/reviews.md, "Merge conflicts"), one
// for each way a round can end. The decisions have their own tables (ConflictRuleTests,
// ConflictRoundRuleTests, ConflictRoundEndTests), what git makes of a merge is in
// ConflictMergeTests, and a quit in ConflictRoundCutTests. So a journey shows what only the whole
// thing does, such as what becomes of a person's file in the copy, or that the round asks a rule
// at all and does what it says.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("conflict rounds from end to end", .timeLimit(.minutes(3)), .tags(.realProcess))
struct ConflictRoundJourneyTests {
    private static let app = CIWorld.app
    private static let feat = CIWorld.lines("feat"), both = CIWorld.lines("both")

    // The round is over and nothing of it went anywhere.
    private func nothingWent(_ w: CIWorld, sourceLocation: SourceLocation = #_sourceLocation) {
        expectEqual(w.pushes, 0, sourceLocation: sourceLocation)
        #expect(w.prState.round == nil, sourceLocation: sourceLocation)
        #expect(!w.prState.resolveNow, sourceLocation: sourceLocation)
        #expect(w.prState.lastError == nil, sourceLocation: sourceLocation)
    }

    // The copy is back at the commit, as it is there.
    private func copyIsClean(
        _ w: CIWorld, at commit: CommitID, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await expectEqual(w.copyIsAt(), commit, sourceLocation: sourceLocation)
        await expectEqual(
            w.ask(["status", "--porcelain"], in: .copy), "", sourceLocation: sourceLocation)
    }

    // MARK: - A merge that goes

    // From a poll to the branch. The PR's checks fail as well and Bifrost may fix them, but the
    // conflicts go first.
    @Test func aConflictGetsAMergeOnTheBranch() async throws {
        let w = try await CIWorld.conflicting(try await .conflict(), coAuthor: true)
        await w.store.update { $0.consentToCIFix() }
        w.fixesCI(true)
        let worked = Recorder<LogTask>()
        w.rounds.log = .joining(w.events, worked: worked)
        let round = try await w.roundRuns()
        let running = try #require(w.prState.round), files = try #require(w.files)
        expectEqual(running.kind, .conflict)
        expectEqual(running.target, "main")
        #expect(w.store.state.queue.isEmpty)
        expectEqual(w.conflict?.outcome, .working)
        expectEqual(w.conflict?.head, w.head)
        expectEqual(w.conflict?.base, w.commits.base)
        expectEqual(w.sessionStart.last, PRSessionArgs.conflictPrompt(files.input))
        #expect(w.sessionStart.contains("--restricted"))
        await expectEqual(w.copyIsAt(), running.startSHA)
        expectEqual(w.read(Self.app)?.contains("<<<<<<<"), true)
        try expectEqual(w.input()["conflicts"], [.string(Self.app)])
        let folder = files.input.deletingLastPathComponent().plainPath
        expectEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: folder)),
            [
                "input-\(files.id).json", "mode-\(files.id).md", "ours-\(files.id).diff",
                "theirs-\(files.id).diff", "access-\(files.id).json",
            ])
        try w.settles(.both)
        await w.show(.idle)
        await ended(round)

        let merge = w.branch
        await expectEqual(
            w.ask(["log", "--first-parent", "--format=%P %G?", "\(w.head.hex)..feat"]),
            "\(w.head.hex) \(w.commits.base.hex) N")
        await expectEqual(
            w.ask(["log", "-1", "--format=%B", "feat"]),
            "Merge main into feat\n\n" + CoAuthor(w.config.requestModel).trailer)
        await expectEqual(w.text(of: merge), Self.both)
        expectEqual(w.conflict?.outcome, .pushed(merge))
        #expect(w.kept == nil)
        expectEqual(w.mark?.chain, [w.head, merge])
        #expect(w.prState.round == nil)
        #expect(w.prState.lastError == nil)
        #expect(w.prState.waiting == nil)
        await copyIsClean(w, at: merge)
        expectEqual(w.pushes, 1)
        expectEqual(w.polls.values.count, 1)
        #expect(w.events.values.isEmpty)
        expectEqual(worked.values, [.round(.conflict, w.pr)])
        await w.end()
    }

    // Both sides may keep their lines (merge=union), so git finishes the merge and no agent has a
    // part in it. The copy was on another commit, and gets the files of the merge.
    @Test func aMergeThatGitFinishesNeedsNoAgent() async throws {
        let seed = try await Seed.conflict(union: true)
        let w = try await CIWorld.conflicting(seed, pushes: false) { w in
            try await w.repos.clones.ensureClone(w.pr.repo)
            _ = try await w.repos.git.fetchPR(w.pr, base: try #require(BranchName("main")))
            _ = try await w.repos.copies.placeWorktree(w.pr, head: w.commits.base)
        }
        await w.pollEnds()
        expectEqual(w.turns, 0)
        expectEqual(w.branch, w.head)
        expectEqual(w.conflict?.outcome, .resolved(""))
        await w.push(try #require(w.kept).commit)
        let merge = w.branch
        await expectEqual(
            w.ask(["log", "--first-parent", "--format=%P %s", "\(w.head.hex)..feat"]),
            "\(w.head.hex) \(w.commits.base.hex) Merge main into feat")
        await expectEqual(
            w.text(of: merge),
            Self.feat.replacing("line eleven feat\n", with: "line eleven feat\nline eleven main\n"))
        expectEqual(w.conflict?.outcome, .pushed(merge))
        expectEqual(w.turns, 0)
        await copyIsClean(w, at: merge)
        await w.end()
    }

    // MARK: - A merge that waits

    // With the setting off, or before you've said yes to it, the merge stays on this Mac until you
    // push that one, and nothing else does it.
    @Test(arguments: [true, false])
    func aFinishedMergeWaitsForYou(_ asks: Bool) async throws {
        let w = try await CIWorld.conflicting(try await .resolving(), .both, pushes: asks) { w in
            if asks { await w.store.update { $0.mergePushConsent = nil } }
        }
        await w.rest()
        nothingWent(w)
        expectEqual(w.conflict?.outcome, .resolved(""))
        expectEqual(w.store.state.asksAboutPushes(resolves: true), asks)
        let kept = try #require(w.kept)
        expectEqual(kept.files, [Self.app])
        expectEqual(kept.target, "main")
        await copyIsClean(w, at: w.head)
        try await w.restart()
        #expect(await w.nextPollStarts() == nil)
        expectEqual(w.row?.mineState?.claude, .mergeReady(nil))
        expectEqual(w.row?.merge?.commit, kept.commit)
        expectEqual(w.row?.resolvable, false)
        await w.rest()
        await w.rounds.resolveNow(w.pr)
        await w.push(w.commits.base)
        await w.rounds.discardMerge(w.pr, w.commits.base)
        nothingWent(w)
        expectEqual(w.kept, kept)
        await w.push(kept.commit)
        expectEqual(w.branch, kept.commit)
        expectEqual(w.conflict?.outcome, .pushed(kept.commit))
        #expect(w.kept == nil)
        await expectEqual(w.refs(), [])
        await copyIsClean(w, at: kept.commit)
        expectEqual(w.turns, 0)
        await w.end()
    }

    // A submission has the PR's turn, so the merge waits for it, whether you click Push merge or
    // Bifrost pushes it by itself.
    @Test(arguments: [true, false])
    func aMergeWaitsForThePRsTurn(_ clicks: Bool) async throws {
        let w = try await CIWorld.conflicting(
            clicks ? try await .merged() : try await .resolving(), clicks ? nil : .both
        ) { w in
            if !clicks { await w.rounds.turns.take(w.pr) }
        }
        let turns = w.rounds.turns
        if clicks {
            await w.rest()
            await turns.take(w.pr)
            await w.rounds.pushMerge(w.pr, try #require(w.kept).commit, click: UserClick())
        }
        await waitUntil { turns.waiting[w.pr]?.count == 1 || w.pushes > 0 }
        expectEqual(w.pushes, 0)
        expectEqual(w.branch, w.head)
        let round = try #require(w.rounds.queue.task(of: w.pr))
        turns.give(w.pr)
        await ended(round)
        expectEqual(w.pushes, 1)
        expectEqual(w.conflict?.outcome, .pushed(w.branch))
        #expect(!turns.isTaken(w.pr))
        await w.end()
    }

    // Bifrost may push, and asks git, GitHub and your own draft first. A no from any of them leaves
    // the merge to you, with the reason.
    @Test(arguments: ["one side", "approved", "submission", "GitHub is down", "turned off"])
    func somethingInTheWayLeavesTheMergeToYou(_ what: String) async throws {
        let turn = what == "one side" ? Settles.line("main") : .both
        let w = try await CIWorld.conflicting(try await .resolving(), turn) { w in
            switch what {
            case "approved": try w.branchSays(approvers: ["reviewer-b"])
            case "submission": try await w.submits()
            case "GitHub is down": w.beforeTheFirstRead { $0.hub.isDown = true }
            case "turned off":
                w.github.onRead = { [weak w] name in
                    if name == BranchQueries.mergingName { w?.resolves(true, pushes: false) }
                }
            default: break
            }
        }
        await w.rest()
        nothingWent(w)
        let wait: MergeWait? =
            switch what {
            case "one side": .oneSided(OneSided(path: Self.app, target: "main"))
            case "approved": .approved(["reviewer-b"])
            case "submission": .submission
            case "turned off": nil
            default: .notRead
            }
        expectEqual(w.conflict?.outcome, .resolved(wait?.message ?? ""))
        let kept = try #require(w.kept)
        await expectEqual(w.refs(), [kept.commit])
        await copyIsClean(w, at: w.head)
        // Nothing sends it later by itself.
        w.hub = .conflicting
        w.github.onRead = nil
        try w.branchSays()
        #expect(await w.nextPollStarts() == nil)
        expectEqual(w.row?.mineState?.claude, .mergeReady(wait?.message))
        await w.end()
    }

    // The merge is gone from the clone, or somebody pushed before you clicked. A round makes a new
    // one, which waits as well.
    @Test(arguments: ["gone", "a push"])
    func aMergeThatNoLongerFitsIsMadeAgain(_ what: String) async throws {
        let w = try await CIWorld.conflicting(
            try await .merged(), later: .conflicting, pushes: false)
        await w.rest()
        var old = try #require(w.kept).commit
        if what == "gone" {
            old = try #require(CommitID(String(repeating: "f", count: 40)))
            let (pr, gone) = (w.pr, old)
            await w.store.update { $0.prs[pr]?.conflict?.kept?.commit = gone }
        } else {
            let poll = w.poll
            w.rounds.answer = { poll }
            w.land(w.commits.person)
        }
        let head = w.branch
        await w.rest()
        await w.rounds.pushMerge(w.pr, old, click: UserClick())
        try await w.round(.line("again"), typed: 1)
        nothingWent(w)
        expectEqual(w.branch, head)
        expectEqual(w.conflict?.outcome, .resolved(""))
        expectEqual(w.conflict?.head, head)
        let new = try #require(w.kept).commit
        #expect(new != old)
        await expectEqual(
            w.ask(["log", "-1", "--format=%P", new.hex], in: .clone),
            "\(head.hex) \(w.commits.base.hex)")
        if what == "a push" { await expectEqual(w.refs(), [new]) }
        await w.end()
    }

    // MARK: - A round that fails

    // The agent can't, so the row says why and nothing tries that pair again but you, in the
    // session that's there. With the settings off your click only resolves.
    @Test func whatTheAgentCantDoIsForYou() async throws {
        let w = try await CIWorld.conflicting(
            try await .resolving(), .asks("Only you can pick the line."))
        await w.rest()
        nothingWent(w)
        let reason = ConflictFailure.claude("Only you can pick the line.").message
        expectEqual(w.conflict?.outcome, .failed(reason))
        #expect(w.kept == nil)
        await copyIsClean(w, at: w.head)
        #expect(await w.nextPollStarts() == nil)
        expectEqual(w.row?.mineState?.claude, .conflicts(reason))

        w.resolves(false, pushes: false)
        let again = try await w.resolveNowRuns()
        #expect(w.prState.resolveNow)
        let sent = try #require(w.prompts.sends.first)
        expectEqual(sent.session, CIWorld.session)
        expectEqual(sent.text, PRSessionArgs.conflictPrompt(try #require(w.files).input))
        try w.settles(.both)
        await w.show(.idle)
        await ended(again)
        nothingWent(w)
        expectEqual(w.conflict?.outcome, .resolved(""))
        #expect(w.kept != nil)
        await w.end()
    }

    // git fails for a moment after the turn, at the look for your own work or at the merge
    // commit, and the resolved files are still there for the next try.
    @Test(arguments: [nil, "status"])
    func aBadMomentOfGitLosesNoMerge(after verb: String?) async throws {
        let w = try await CIWorld.conflicting(try await .conflict())
        let round = try await w.roundRuns()
        w.breakGit("status", after: verb, times: 1)
        try w.settles(.both)
        await w.show(.idle)
        await ended(round)
        expectEqual(w.pushes, 1)
        await expectEqual(w.text(of: w.branch), Self.both)
        expectEqual(w.conflict?.outcome, .pushed(w.branch))
        await w.end()
    }

    // What the agent made isn't fit to go, so it isn't even kept, and no click can push it.
    @Test(arguments: ["markers", "token", "unread"])
    func aMergeThatIsntFitToGoIsntKept(_ what: String) async throws {
        let turn: Settles =
            switch what {
            case "markers": .nothing
            case "token": .line("ghp_" + String(repeating: "a", count: 36))
            default: .both
            }
        // The one command that shows the lines neither side had.
        let w = try await CIWorld.conflicting(
            try await .resolving(), turn, broken: what == "unread" ? "--cc" : nil)
        await w.rest()
        nothingWent(w)
        let failure: ConflictFailure =
            switch what {
            case "markers": .markersLeft
            case "token": .mayHold(.token, path: Self.app)
            default: .mayHold(.unread, path: "")
            }
        expectEqual(w.conflict?.outcome, .failed(failure.message))
        #expect(w.kept == nil)
        await expectEqual(w.refs(), [])
        await copyIsClean(w, at: w.head)
        await w.end()
    }

    // The branch is protected, so the merge is still there for when it isn't. It never was on the
    // branch, so it's not in the chain either.
    @Test func aPushThatGitHubRefusesKeepsTheMerge() async throws {
        let w = try await CIWorld.conflicting(try await .resolving(), .both) { w in
            let hook = "\(w.root)/sources/\(w.pr.repo.key).git/hooks/pre-receive"
            try FileManager.default.createDirectory(
                atPath: (hook as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try "#!/bin/sh\necho 'protected branch' >&2\nexit 1\n".write(
                toFile: hook, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        }
        await w.rest()
        expectEqual(w.branch, w.head)
        expectEqual(w.conflict?.outcome, .failed(ConflictFailure.push(.refused("")).message))
        let kept = try #require(w.kept).commit
        await expectEqual(w.refs(), [kept])
        expectEqual(w.mark?.chain, [w.head])
        await copyIsClean(w, at: w.head)
        #expect(await w.nextPollStarts() == nil)
        expectEqual(w.pushes, 1)
        try FileManager.default.removeItem(
            atPath: "\(w.root)/sources/\(w.pr.repo.key).git/hooks/pre-receive")
        await w.push(kept)
        expectEqual(w.branch, kept)
        expectEqual(w.mark?.chain, [w.head, kept])
        expectEqual(w.turns, 0)
        await w.end()
    }

    // Stop, a prompt that needs a person, a session that went and one that takes too long: nothing
    // goes and the row says which. What the agent wrote goes with it, but never a person's file.
    @Test(arguments: ["stopped", "blocked", "gone", "too long"])
    func aTurnThatEndsBadlySaysWhy(_ how: String) async throws {
        let w = try await CIWorld.conflicting(try await .conflict())
        let round = try await w.roundRuns()
        let markers = try #require(w.prState.round?.startSHA)
        let hasFile = ["stopped", "too long"].contains(how)
        if hasFile { try w.write("mine\n", to: "person.txt") }
        try w.write(Self.both, to: Self.app)
        var stop: Task<Void, Never>?
        switch how {
        case "stopped": stop = Task { await w.rounds.stopSession(w.pr) }
        case "blocked": await w.show(.waiting, waitingFor: "permission")
        case "gone": await w.deps.sessionGoes(CIWorld.session)
        default: w.deps.clock.advance(by: ReviewRounds.limit)
        }
        if how != "gone" { await w.sessionParks() }
        await ended(round)
        await ended(stop)
        nothingWent(w)
        let failure: RoundFailure =
            switch how {
            case "stopped": .stopped
            case "blocked": .blocked
            case "gone": .sessionEnded
            default: .timeout
            }
        expectEqual(w.conflict?.outcome, .failed(ConflictFailure.session(failure).message))
        #expect(w.kept == nil)
        #expect(await w.nextPollStarts() == nil)
        if hasFile {
            await expectEqual(w.copyIsAt(), markers)
            expectEqual(w.read("person.txt"), "mine\n")
        } else {
            await copyIsClean(w, at: w.head)
            expectEqual(w.read(Self.app), Self.feat)
        }
        await w.end()
    }

    // claude doesn't start, so the row says why, the Event log has one line, and no poll tries it
    // again.
    @Test func aSessionThatDoesntStartSaysWhy() async throws {
        let w = try await CIWorld.conflicting(try await .conflict())
        w.deps.calls.answerClaude { _ in ExecResult(.exited(1), stderr: "No such model.") }
        await w.pollEnds()
        nothingWent(w)
        let why = StepReason(.claudeReported("No such model."))
        expectEqual(
            w.conflict?.outcome, .failed(ConflictFailure.session(.startFailed(why)).message))
        expectEqual(w.events.values.count, 1)
        await copyIsClean(w, at: w.head)
        #expect(await w.nextPollStarts() == nil)
        await w.end()
    }

    // GitHub didn't say what the base is and can't be read, so there's no pair for a mark, and the
    // Event log is the only place that says so.
    @Test func aFailureWithNoPairIsInTheEventLog() async throws {
        let w = try await CIWorld.conflicting(try await .merged()) { w in
            let pr = w.pr
            await w.store.update { $0.prs[pr]?.conflict = nil }
        }
        await w.rest()
        var poll = w.poll
        poll.mine[0].baseSHA = ""
        w.hub.isDown = true
        w.rounds.answer = { poll }
        await w.rounds.resolveNow(w.pr)
        await w.rest()
        nothingWent(w)
        #expect(w.conflict == nil)
        expectEqual(w.events.values.count, 1)
        expectEqual(w.events.values.first?.contains(w.pr.text), true)
        await w.end()
    }

    // MARK: - A round that ends without a word

    // The poll is behind GitHub: the round reads the head again, does nothing, and leaves that pair
    // alone for a while. With the setting off there's no wait, so turning it on works at once.
    @Test func aRoundGoesByAFreshRead() async throws {
        let w = try await CIWorld.conflicting(try await .unresolved()) { w in
            let pr = w.pr
            await w.store.update { $0.prs[pr]?.conflict = nil }
        }
        await w.rest()
        let poll = w.poll
        w.rounds.answer = { poll }
        w.hub.mergeable = "MERGEABLE"
        func polls() async -> Bool {
            await w.rest()
            w.rounds.afterPoll(poll)
            let starts = !w.isAtRest
            await w.rest()
            return starts
        }
        #expect(await polls())
        nothingWent(w)
        #expect(w.conflict == nil)
        expectEqual(w.turns, 0)
        #expect(await !polls())
        try await w.clock.sleep(for: WorkRule.readRetry - .seconds(1))
        #expect(await !polls())
        try await w.clock.sleep(for: .seconds(2))
        #expect(await polls())

        try await w.clock.sleep(for: WorkRule.readRetry + .seconds(1))
        w.resolves(false, pushes: true)
        await w.rounds.resolveNow(w.pr)
        await w.rest()
        nothingWent(w)
        w.resolves(true, pushes: true)
        #expect(await polls())
        await w.end()
    }

    // The agent has finished, and by then the merge isn't wanted: somebody pushed, whether the read
    // shows it or only the branch does, or you turned the setting off. The pair counts as untried.
    @Test(arguments: ["a push", "an unseen push", "off"])
    func aMergeNobodyNeedsAnyMoreGoesNowhere(_ meanwhile: String) async throws {
        let w = try await CIWorld.conflicting(
            try await .resolving(), .both, later: .conflicting
        ) { w in
            if meanwhile == "an unseen push" { w.later.head = w.head }
            w.beforeTheFirstRead {
                if meanwhile == "off" { $0.resolves(false, pushes: false) } else {
                    $0.land($0.commits.person)
                }
            }
        }
        await w.rest()
        nothingWent(w)
        expectEqual(w.branch, (meanwhile == "off" ? w.head : w.commits.person))
        #expect(w.conflict == nil)
        await expectEqual(w.refs(), [])
        await copyIsClean(w, at: w.head)
        expectEqual(w.mark?.chain, [w.head])
        await w.end()
    }

    // GitHub moved the PR on to another branch while Bifrost was away, so this is a merge of the
    // old one. An older Bifrost didn't write down which branch it was, so its merge waits.
    @Test(arguments: ["release", nil])
    func aMergeOnlyGoesWhereItWasMadeFor(_ target: String?) async throws {
        let w = try await CIWorld.conflicting(try await .resolving(), .both) { w in
            let pr = w.pr
            await w.store.update { $0.prs[pr]?.round?.target = target }
        }
        await w.rest()
        nothingWent(w)
        expectEqual(w.branch, w.head)
        await copyIsClean(w, at: w.head)
        if target == nil {
            expectEqual(w.conflict?.outcome, .resolved(MergeWait.notRead.message))
            let kept = try #require(w.kept)
            #expect(kept.target == nil)
            await w.push(kept.commit)
            expectEqual(w.branch, kept.commit)
        } else {
            #expect(w.conflict == nil)
            await expectEqual(w.refs(), [])
        }
        await w.end()
    }

    // The PR merged while the agent worked: the round ends, and its session, copy and mark go.
    @Test func aPRThatMergesTakesTheRoundAlong() async throws {
        let w = try await CIWorld.conflicting(try await .conflict())
        let round = try await w.roundRuns()
        w.deps.stopEmptiesTheList()
        w.hub.state = "MERGED"
        await w.pollWithoutThePR()
        await ended(round)
        await waitUntil { !w.rounds.sideWork.runs(.cleanUp, on: w.pr) }
        nothingWent(w)
        #expect(w.deps.calls.claudeRuns.contains(["rm", "abcdef12"]))
        #expect(w.conflict == nil)
        #expect(w.prState.requestSession == nil)
        #expect(!FileManager.default.fileExists(atPath: w.worktree))
        expectEqual(w.branch, w.head)
        await w.end()
    }

    // Remove all clones takes the round along, and a click of yours with it.
    @Test(arguments: ["a round", "a click in the queue"])
    func removingTheClonesLeavesThePairUntried(_ what: String) async throws {
        let waits = what == "a click in the queue"
        let w = try await CIWorld.conflicting(try await .conflict()) { w in
            guard waits else { return }
            // The clone isn't trusted yet, which the click waits for.
            try "{}".write(
                toFile: w.root + "/.claude.json", atomically: false, encoding: .utf8)
        }
        let pr = w.pr
        var round: Task<Void, Never>?
        if waits {
            await w.agentStarts()
            await waitUntil { w.store.state.queue.count == 1 && w.prState.round == nil }
        } else {
            round = try await w.roundRuns()
        }
        await w.store.update { $0.prs[pr]?.resolveNow = true }
        let failure = await w.rounds.removeAll {
            #expect(!w.prState.resolveNow)
            // Another click while the clones go does nothing.
            await w.rounds.resolveNow(pr)
            #expect(w.store.state.queue.isEmpty)
            #expect(!w.prState.resolveNow)
            return nil
        }
        #expect(failure == nil)
        await ended(round)
        nothingWent(w)
        #expect(w.conflict == nil)
        #expect(w.store.state.queue.isEmpty)
        expectEqual(w.branch, w.head)
        await w.end()
    }

    // Claude Code doesn't trust the clone yet, so the round waits in the queue for you to say yes.
    @Test func aCloneYouDontTrustYetHoldsTheRound() async throws {
        let w = try await CIWorld.conflicting(try await .conflict()) { w in
            try "{}".write(
                toFile: w.root + "/.claude.json", atomically: false, encoding: .utf8)
        }
        await w.agentStarts()
        await waitUntil { w.store.state.queue.count == 1 && w.prState.round == nil }
        expectEqual(w.store.state.queue.first?.kind, .conflict)
        expectEqual(w.turns, 0)
        #expect(w.conflict == nil)
        await w.end()
    }

    // Claude Code itself says so, with the merge and its markers in the copy by then. The merge
    // goes again, and nothing says that the agent is at it, as you can still cancel the round.
    @Test func aRefusedTrustLeavesNoMergeInTheCopy() async throws {
        let w = try await CIWorld.conflicting(try await .conflict())
        w.deps.calls.answerClaude { _ in
            ExecResult(.exited(1), stderr: "Workspace not trusted. Run claude first.")
        }
        await w.polled()
        await waitUntil {
            w.turns == 1 && w.store.state.queue.count == 1 && w.prState.round == nil
        }
        #expect(w.conflict == nil)
        await copyIsClean(w, at: w.head)
        await w.end()
    }

    // MARK: - The work of a person

    // A person's file in the copy stops the merge, whenever it got there, and stays. So does what
    // the agent wrote, until you discard the lot.
    @Test(arguments: ["in the turn", "after the turn", "as git makes the merge"])
    func aPersonsFileStopsTheMergeAndStays(_ when: String) async throws {
        let w = try await CIWorld.conflicting(try await .resolving(), .both) { w in
            let file = w.worktree + "/person.txt"
            let saves: @Sendable () -> Void = {
                try? "mine\n".write(toFile: file, atomically: false, encoding: .utf8)
            }
            switch when {
            case "in the turn": saves()
            case "after the turn": w.whenGit("status", 1, saves)
            default: w.whenGit("add", 1, saves)
            }
        }
        let markers = w.prState.round?.startSHA
        await w.rest()
        func itStays() async {
            nothingWent(w)
            #expect(w.conflict == nil)
            expectEqual(w.prState.waiting?.kind, .unpushed)
            expectEqual(w.prState.waiting?.files, ["person.txt"])
            expectEqual(w.read("person.txt"), "mine\n")
            expectEqual(w.read(Self.app), Self.both)
            await expectEqual(w.copyIsAt(), markers)
        }
        await itStays()
        #expect(await w.nextPollStarts() == nil)
        // Resolve now looks before it touches anything, and starts no turn over it.
        await w.rest()
        await w.rounds.resolveNow(w.pr)
        await w.rest()
        await itStays()
        expectEqual(w.turns, 0)
        if when == "in the turn" {
            _ = await w.rounds.changesToDiscard(w.pr)
            await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
            await copyIsClean(w, at: w.head)
            #expect(w.prState.waiting == nil)
        }
        await w.end()
    }

    // You asked the agent for something of your own while it resolved the conflicts. The copy has
    // both in it, so neither goes, and you hear of it, also when the agent couldn't resolve them.
    // Nor does a request on what's left of the round, as that commit is only in Bifrost's clone.
    @Test(arguments: ["in the turn", "as git makes the merge", "the agent can't"])
    func yourOwnRequestStopsTheMerge(_ when: String) async throws {
        let late = when == "as git makes the merge"
        let w = try await CIWorld.conflicting(try await .resolving(), .both) { w in
            let markers = try #require(w.prState.round?.startSHA)
            if when == "the agent can't" { try w.settles(.asks("Only you can pick the line.")) }
            if !late { return try w.asksOwnRequest(on: markers) }
            let (file, data) = (w.ownRequestFile, CIWorld.ownRequest(w.pr, on: markers))
            w.whenGit("add") { try? data.write(to: file) }
        }
        let markers = try #require(w.prState.round?.startSHA)
        await w.rest()
        func itsRefused() async {
            nothingWent(w)
            #expect(w.conflict == nil)
            #expect(w.prState.outbox == nil)
            expectEqual(w.prState.waiting?.kind, .askAgain)
            expectEqual(w.prState.waiting?.reason, OwnRequestStop.conflictMerge.message)
            expectEqual(w.prState.waiting?.files, [Self.app])
            #expect(!FileManager.default.fileExists(atPath: w.ownRequestFile.plainPath))
            await expectEqual(w.copyIsAt(), markers)
            expectEqual(w.read(Self.app), Self.both)
        }
        await itsRefused()
        if !late {
            let pr = w.pr
            await w.store.update { $0.prs[pr]?.waiting = nil }
            try w.asksOwnRequest(on: markers)
            w.rounds.checkOwnRequest(w.pr)
            await waitUntil { w.prState.waiting != nil }
            await w.rest()
            await itsRefused()
            await expectEqual(w.rounds.changesToDiscard(w.pr), .files([Self.app]))
            await expectEqual(w.rounds.discardChanges(w.pr, click: UserClick()), .discarded)
            await copyIsClean(w, at: w.head)
        }
        await w.end()
    }

    // One that's there before the round goes first, by itself. A round that has let two of them go
    // first says that the session is busy, and leaves the third where it is.
    @Test func yourOwnRequestGoesBeforeTheRound() async throws {
        let change = CIWorld.lines("renamed")
        let w = try await CIWorld.conflicting(try await .unresolved())
        try w.write(change, to: Self.app)
        try w.asksOwnRequest(on: w.head)
        await w.rounds.resolveNow(w.pr)
        await w.rest()
        expectEqual(w.turns, 0)
        await expectEqual(
            w.ask(["log", "--format=%P %s", "\(w.head.hex)..feat"]),
            "\(w.head.hex) refactor: rename it")
        await expectEqual(w.text(of: w.branch), change)
        await w.end()

        let v = try await CIWorld.conflicting(try await .unresolved())
        await v.rest()
        try v.write(change, to: Self.app)
        try v.asksOwnRequest(on: v.head)
        await v.rounds.runConflict(
            QueuedJob(pr: v.pr, kind: .conflict, since: Rows.now), saved: nil,
            yields: ReviewRounds.maxYields)
        nothingWent(v)
        expectEqual(v.conflict?.outcome, .failed(ConflictFailure.session(.sessionBusy).message))
        #expect(FileManager.default.fileExists(atPath: v.ownRequestFile.plainPath))
        expectEqual(v.read(Self.app), change)
        await v.end()
    }

    // You're in the session, so the pair waits for the next free poll.
    @Test func aBusySessionLeavesThePairUntried() async throws {
        let w = try await CIWorld.conflicting(try await .unresolved()) { w in
            let pr = w.pr
            await w.store.update { $0.prs[pr]?.conflict = nil }
        }
        await w.show(.busy)
        #expect(await w.nextPollStarts() == nil)
        await w.rest()
        let run = Task {
            await w.rounds.runConflict(
                QueuedJob(pr: w.pr, kind: .conflict, since: Rows.now), saved: nil)
        }
        let end = w.deps.clock.now.offset + PRSessions.busyWait
        await waitUntil { w.deps.clock.nextDeadline?.offset == end }
        w.deps.clock.advance(by: PRSessions.busyWait)
        await ended(run)
        nothingWent(w)
        expectEqual(w.turns, 0)
        #expect(w.conflict == nil)
        #expect(w.prState.waiting == nil)
        await copyIsClean(w, at: w.head)
        await w.show(.idle)
        await w.rest()
        #expect(await w.nextPollStarts() != nil)
        await w.end()
    }

    // You're in the session, or a file of yours is in the copy, when the round has its merge. Yours
    // stays as it is. The copy only moves with a merge that went, as its files are the same.
    @Test(arguments: ["in use", "a file", "in use, and a push"])
    func theCopyNeverMovesUnderYou(_ why: String) async throws {
        let w = try await CIWorld.conflicting(
            try await .resolving(), .both, later: .conflicting
        ) { w in
            if why.hasSuffix("push") { w.later.head = w.head }
            w.github.onRead = { [weak w] name in
                guard let w, name == BranchQueries.mergingName else { return }
                if why == "a file" { try? w.write("mine\n", to: "person.txt") } else {
                    await w.show(.busy)
                }
                if why.hasSuffix("push") { w.land(w.commits.person) }
            }
        }
        let markers = w.prState.round?.startSHA
        await w.rest()
        #expect(w.prState.round == nil)
        expectEqual(w.read(Self.app), Self.both)
        if why.hasSuffix("push") {
            expectEqual(w.branch, w.commits.person)
            await expectEqual(w.copyIsAt(), markers)
        } else {
            expectEqual(w.conflict?.outcome, .pushed(w.branch))
            await expectEqual(w.copyIsAt(), w.branch)
            if why == "a file" { expectEqual(w.read("person.txt"), "mine\n") }
        }
        await w.end()
    }

    // MARK: - Other work of the PR

    // While anything else of the PR runs, no poll starts a round and none of the clicks do a thing.
    @Test func nothingStartsBesideOtherWorkOfThePR() async throws {
        let w = try await CIWorld.conflicting(try await .merged())
        await w.rest()
        let pr = w.pr, kept = try #require(w.kept)
        let mark = w.conflict
        for work in SideWork.allCases {
            for conflict in [mark, nil] {
                await w.store.update { $0.prs[pr]?.conflict = conflict }
                let held = w.rounds.sideWork.hold(work, on: pr)
                await w.rounds.pushMerge(pr, kept.commit, click: UserClick())
                await w.rounds.discardMerge(pr, kept.commit)
                await w.rounds.resolveNow(pr)
                w.rounds.queueConflicts(w.poll)
                #expect(w.store.state.queue.isEmpty, "\(work)")
                #expect(w.rounds.queue.task(of: pr) == nil, "\(work)")
                #expect(!w.prState.resolveNow, "\(work)")
                expectEqual(w.conflict, conflict, "\(work)")
                await held.end()
            }
        }
        w.rounds.queueConflicts(w.poll)
        #expect(w.rounds.queue.task(of: pr) != nil)
        await w.end()
    }

    // Bifrost couldn't read all it had written down about the PR, so the poll takes it that this
    // pair has been tried, and leaves the rest to you.
    @Test func aRecordInDoubtStartsNoRound() async throws {
        let w = try await CIWorld.conflicting(try await .merged()) { w in
            let pr = w.pr
            await w.store.update { state in
                state.prs[pr]?.conflict = nil
                state.prs[pr]?.markInDoubt = true
            }
        }
        #expect(await w.nextPollStarts() == nil)
        #expect(!w.prState.markInDoubt)
        expectEqual(w.conflict?.outcome, .failed(""))
        expectEqual(w.row?.mineState?.claude, .conflicts(nil))
        expectEqual(w.row?.resolvable, true)
        await w.end()
    }

    // MARK: - After a quit in the push

    // GitHub can't be read or the branch can't be fetched, so nobody knows whether the merge is
    // there. A click that can't look either sends nothing, and the next one finds it or sends it,
    // also while GitHub still works out the conflicts.
    @Test(arguments: [true, false], ["read", "fetch"])
    func aMergeNobodyCanLookForIsKept(landed: Bool, _ what: String) async throws {
        var hub = Hub.conflicting
        hub.isDown = what == "read"
        let w = try await CIWorld.conflicting(
            try await .pushing(landed: landed), hub: hub, later: hub,
            broken: what == "fetch" ? "fetch" : nil)
        await w.rest()
        nothingWent(w)
        expectEqual(w.conflict?.outcome, .failed(ConflictFailure.maybePushed.message))
        let kept = try #require(w.kept).commit
        await expectEqual(w.refs(), [kept])
        expectEqual(w.mark?.chain, [w.head, kept])
        let poll = Rows.answer(mine: [try w.pull(at: w.head)])
        w.rounds.answer = { poll }
        await w.push(kept)
        nothingWent(w)
        expectEqual(w.kept?.commit, kept)
        w.breakGit(nil)
        w.hub = .conflicting
        w.hub.mergeable = "UNKNOWN"
        w.later = .merged
        await w.push(kept)
        expectEqual(w.pushes, (landed ? 0 : 1))
        expectEqual(w.branch, kept)
        expectEqual(w.conflict?.outcome, .pushed(kept))
        #expect(w.kept == nil)
        expectEqual(w.mark?.chain, [w.head, kept])
        expectEqual(w.turns, 0)
        await w.end()
    }

    // You turned the setting off before Bifrost started again. A merge that got there still counts,
    // and one that didn't waits for your click like any other.
    @Test(arguments: [true, false])
    func aSettingThatsOffPushesNothing(landed: Bool) async throws {
        let w = try await CIWorld.conflicting(try await .pushing(landed: landed)) { w in
            w.resolves(false, pushes: true)
        }
        await w.rest()
        nothingWent(w)
        expectEqual(w.conflict?.outcome, (landed ? .pushed(w.branch) : .resolved("")))
        #expect((w.branch == w.head) != landed)
        #expect((w.kept == nil) == landed)
        await expectEqual(w.refs(), [w.kept?.commit].compactMap(\.self))
        await copyIsClean(w, at: w.branch)
        await w.end()
    }

    // You changed the file that the agent resolved before Bifrost started again. It isn't as the
    // merge has it any more, so it's yours and stays.
    @Test(arguments: [true, false])
    func anEditAfterTheQuitIsYours(landed: Bool) async throws {
        let w = try await CIWorld.conflicting(try await .pushing(landed: landed)) { w in
            try w.write(CIWorld.lines("mine"), to: Self.app)
        }
        await w.rest()
        nothingWent(w)
        expectEqual((w.branch == w.head), !landed)
        expectEqual((w.kept == nil), landed)
        expectEqual(w.read(Self.app), CIWorld.lines("mine"))
        await w.end()
    }

    // The push of your click went, its answer got lost, and so did the look after it. The merge may
    // be there, so it's in the chain.
    @Test func aPushNobodyKnowsTheEndOfJoinsTheChain() async throws {
        let plan = Steps.Plan(step: .first("git push"), cut: .lost(landed: true))
        let w = try await CIWorld.conflicting(try await .merged(), pushes: false, plan: plan) {
            $0.breakGit("fetch", after: "push")
        }
        await w.rest()
        let kept = try #require(w.kept).commit
        await w.push(kept)
        try #require(w.branch == kept)
        expectEqual(w.conflict?.outcome, .failed(ConflictFailure.push(.unknown("")).message))
        expectEqual(w.mark?.chain, [w.head, kept])
        expectEqual(w.pushes, 1)
        await w.end()
    }
}

extension CIWorld {
    // A round that goes on after a start reads the head only once it has its merge.
    fileprivate func beforeTheFirstRead(_ action: @escaping @MainActor (CIWorld) -> Void) {
        let reads = Recorder<String>()
        github.onRead = { [weak self] name in
            guard let self, name == HeadQueries.name else { return }
            reads.record(name)
            if reads.values.count == 1 { action(self) }
        }
    }

    // The PR as a poll showed it at an earlier commit.
    fileprivate func pull(at commit: CommitID) throws -> PullRequest {
        var pull = try Rows.pull(
            pr.text, author: Rows.viewer, mergeable: .conflicting, base: commits.base.hex)
        (pull.headSHA, pull.headRef) = (commit.hex, "feat")
        return pull
    }

    // A submission of your draft to this PR isn't finished.
    fileprivate func submits() async throws {
        var draft = ReviewDraft()
        draft.summary = "Two points."
        let list = try Submission.list(
            draft, .comment, on: PRNow(key: pr, head: head, target: "main", tip: commits.base),
            mergeBases: [commits.base], account: Rows.viewer, isOwn: true, known: [], at: Rows.now,
            shows: { _ in true }
        ).get()
        #expect(await store.files.save(pr) { _ = $0.start(list) })
    }
}
