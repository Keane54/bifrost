// What a request round changes in the state of its PR (RequestRoundEnd), with no git, no GitHub
// and no session. Each test starts from a round on head a that took PRRT_1 and PRRT_2, and says all
// that's left of it afterwards.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

let requestItems = (one: NodeID("PRRT_1")!, two: NodeID("PRRT_2")!, three: NodeID("PRRT_3")!)
private let (one, two, three) = requestItems
private let head = ciCommit("a"), base = ciCommit("b"), workflow = ".github/workflows/ci.yml"

func requestChange(
    _ commit: CommitID = ciCommit("c"), owner: NodeID = requestItems.one,
    paths: [String] = [".github/workflows/ci.yml"]
) -> HeldChange {
    HeldChange(
        owner: owner, commit: commit, base: ciCommit("a"), message: "ci: read-only", paths: paths,
        stat: DiffStat(files: 1, added: 1, removed: 0))
}

func requestQuestion(
    _ ask: Ask = .question(.offLimits), answer: String? = nil, sentFrom: Date? = nil,
    outOfDate: Bool = false, thread: ThreadMark? = nil
) -> Question {
    Question(
        text: "Is it fine?", ask: ask, place: "src/a.swift line 4", at: Rows.at(-9),
        answer: answer, seenUntil: Rows.at(-90), outOfDate: outOfDate, sentFrom: sentFrom,
        thread: thread)
}

func requestRound(
    _ phase: RoundPhase, items: [NodeID] = [requestItems.one, requestItems.two]
) -> ActiveRound {
    ActiveRound(
        phase: phase, startedAt: Rows.at(-5), at: Rows.at(-6), headSHA: ciCommit("a"),
        baseSHA: ciCommit("b"), kind: .request,
        items: Dictionary(uniqueKeysWithValues: items.map { ($0, Rows.at(-90)) }))
}

private func read(
    resolved: Bool? = false, truncated: Bool = false, title: String = "OPS-1 Add the cache",
    _ change: (inout FullPR) throws -> Void = { _ in }
) throws -> FullPR {
    var full = FullPR(
        key: try Rows.key("Owner-A/Repo-A#7"), title: title, author: Rows.viewer, headSHA: head,
        updatedAt: Rows.at(-3),
        threads: try ["PRRT_1", "PRRT_2", "PRRT_3"].map {
            FullThread(
                thread: try Rows.thread($0, by: Rows.person("user-b"), resolved: resolved),
                isOutdated: false, diffHunk: "", viewerCanReply: true)
        }, truncated: truncated)
    try change(&full)
    return full
}

private let fix = CommitPlan(message: "fix: line eleven\n\nWhy.", paths: ["src/a.swift"])

private func proposal(_ kind: ProposalKind) -> ItemOutcome {
    .proposal(ProposalPlan(summary: "It wants less.", line: "It never writes.", kind: kind))
}

private func outcome(
    _ items: [(NodeID, ItemOutcome)], commit: CommitPlan? = nil, checks: ChecksState = .passed
) -> RequestOutcome {
    RequestOutcome(
        items: items.map { ItemResult(id: $0.0, outcome: $0.1) }, commit: commit, checks: checks)
}

@Suite("what a request round leaves", .testTimeLimit)
struct RequestRoundEndTests {
    private func running(_ change: (inout PRState) -> Void = { _ in }) -> PRState {
        var state = PRState()
        state.round = requestRound(.running)
        change(&state)
        return state
    }

    // The state after the result, and why a held change couldn't be kept.
    private func taken(
        _ outcome: RequestOutcome, full: FullPR? = nil, from state: PRState? = nil,
        held: [NodeID: Result<HeldChange, HeldFailure>] = [:],
        found: [NodeID: OutgoingCheck.Hit] = [:], signed: Bool = false,
        stamps: [String: PathStamp]? = nil
    ) throws -> (state: PRState, failure: HeldFailure?) {
        var state = state ?? running()
        let failure = state.takeRequestResult(
            RequestTaking(
                outcome: outcome, full: try full ?? read(), held: held, found: found,
                order: [one, two], signed: signed, stamps: stamps), at: Rows.now)
        expectEqual(state.round?.phase, .posting)
        #expect(state.outbox != nil)
        return (state, failure)
    }

    // MARK: - The start

    @Test func aTurnThatStartedSpendsItsClickAndTakesItsItems() throws {
        for (answered, stays) in [(one, false), (three, true)] {
            var state = PRState()
            state.round = requestRound(.preparing, items: [])
            (state.handleOlder, state.handleCopilot, state.reworkOnly) = (true, true, true)
            state.held = [three, one, two]
            state.questions[answered] = requestQuestion(answer: "Yes.")
            let row = SessionRow(
                sessionId: "22222222-3333-4444-5555-666666666666", shortId: ShortID("abcdef12"),
                name: "a", claudeName: "a", kind: .owned, cwd: "/a", status: .busy, state: .working,
                lastActivity: 1, startedAt: 1)
            state.beginRequestTurn(
                row, head: head, mergeBase: base, token: "t-1", seen: [one: Rows.at(-90)],
                taken: [one, two], at: Rows.now)
            expectEqual(state.round?.phase, .running)
            expectEqual(state.round?.headSHA, head)
            expectEqual(state.round?.baseSHA, base)
            expectEqual(state.round?.token, "t-1")
            expectEqual(state.round?.sessionID?.text, row.sessionId)
            expectEqual(state.round?.shortID, row.shortId)
            expectEqual(state.round?.items, [one: Rows.at(-90)])
            expectEqual(state.round?.startedAt, Rows.now)
            expectEqual(state.round?.at, Rows.at(-6))
            #expect(!state.handleOlder)
            #expect(!state.handleCopilot)
            // An answer that this round didn't take still waits for its own.
            expectEqual(state.reworkOnly, stays)
            expectEqual(state.held, [three])
        }
    }

    // A closed PR spends no click, and an older error stays with both.
    @Test func aRoundWithNoTurnSpendsOnlyWhatItLookedFor() throws {
        let copilot = try Rows.node("PRR_1")
        for trigger in [RoundTrigger.handleNow, .rework] {
            for spent in [true, false] {
                var state = running { $0.lastError = "It broke." }
                (state.handleOlder, state.handleCopilot, state.reworkOnly) = (true, true, true)
                state.questions[three] = requestQuestion(answer: "Yes.")
                state.firstCopilotReview = copilot
                state.endRequestWithNoTurn(try read(), trigger: trigger, spent: spent)
                #expect(state.round == nil)
                expectEqual(state.handleOlder, !spent)
                expectEqual(state.handleCopilot, !spent)
                expectEqual(state.reworkOnly, !(spent && trigger == .rework))
                expectEqual(state.checkedAt, Rows.at(-3))
                expectEqual(state.firstCopilotReview, copilot)
                expectEqual(state.lastError, "It broke.")
            }
        }
    }

    // MARK: - The result

    @Test func eachItemEndsWhereItsOutcomePutsIt() throws {
        let result = outcome(
            [
                (one, .fixed(by: nil)), (two, .noAction),
                (three, .needsYou(question: "Shall I read the folder outside?")),
            ], commit: fix)
        let stamps = ["src/a.swift": PathStamp("/dev/null")]
        let state = try taken(
            result,
            from: running {
                $0.lastError = "It broke."
                $0.questions = [one: requestQuestion(answer: "Yes."), two: requestQuestion()]
            }, signed: true, stamps: stamps
        ).state
        #expect(state.questions[one] == nil)
        #expect(state.questions[two] == nil)
        expectEqual(state.handled, [two: Handled(at: Rows.now, lastReplyAt: Rows.at(-90))])
        #expect(state.held.isEmpty)
        #expect(state.lastError == nil)
        let outbox = try #require(state.outbox)
        expectEqual(
            outbox.posts.map(\.id),
            ["commit", "push", "reply:PRRT_1", "resolve:PRRT_1", "rerequest"])
        expectEqual(outbox.posts[1].write, .push(commit: nil, signed: true))
        expectEqual(outbox.stamps, stamps)
        expectEqual(outbox.checks, .passed)
        expectEqual(outbox.headSHA, head)
        expectEqual(outbox.seen, state.round?.items)
        // The question carries all the card shows.
        let asked = try #require(state.questions[three])
        expectEqual(asked.text, "Shall I read the folder outside?")
        expectEqual(asked.ask, .question(.offLimits))
        expectEqual(asked.place, "src/a.swift line 4")
        expectEqual(asked.author, "user-b")
        expectEqual(asked.body, "A note.")
        expectEqual(asked.kind, .thread)
        expectEqual(asked.at, Rows.now)
        #expect(!asked.isQuiet)
    }

    // A round with nothing to push keeps no record of files or of checks for a fix.
    @Test func aRoundWithNoFixHasNoneInItsOutbox() throws {
        let state = try taken(outcome([(one, .noFix(reply: "It's fine.")), (two, .noAction)])).state
        expectEqual(state.outbox?.posts.map(\.id), ["reply:PRRT_1", "resolve:PRRT_1", "rerequest"])
        #expect(state.outbox?.stamps == nil)
        #expect(state.outbox?.checks == nil)
    }

    @Test(arguments: [ChecksState.passed, .failed, .blocked, .none])
    func aHeldChangeKeepsWhatTheAgentSaidOfItsChecks(_ checks: ChecksState) throws {
        let change = requestChange()
        let state = try taken(
            outcome(
                [
                    (one, proposal(.change(fix))), (two, proposal(.sameChange(as: one))),
                    (three, proposal(.reply("No."))),
                ], checks: checks), held: [one: .success(change)], found: [one: .token]
        ).state
        for item in [one, two] {
            expectEqual(state.questions[item]?.ask, .change(change))
            expectEqual(state.questions[item]?.checks, checks)
            // Both cards hold what the check found, so Apply all takes neither.
            expectEqual(state.questions[item]?.mayHold, .token)
        }
        expectEqual(state.questions[one]?.text, "It wants less.")
        expectEqual(state.questions[one]?.line, "It never writes.")
        #expect(state.questions[three]?.checks == nil)
        #expect(state.questions[three]?.mayHold == nil)
        expectEqual(ProposalRules.applicable(state, canEdit: { _ in true }), [three])
        expectEqual(state.heldCommits, [change.commit])
        // Nothing of a proposal goes to GitHub.
        expectEqual(state.outbox?.posts.map(\.id), ["rerequest"])
    }

    // What the check found in a reply that waits says so on its card, whatever its change.
    @Test func aReplyThatMayHoldATokenIsNotInApplyAll() throws {
        let plan = ProposalPlan(
            summary: "It asks.", line: "Look.", kind: .reply("x"), mayHold: .token)
        let state = try taken(outcome([(one, .proposal(plan)), (two, .noAction)])).state
        expectEqual(state.questions[one]?.mayHold, .token)
        #expect(ProposalRules.applicable(state, canEdit: { _ in true }).isEmpty)
    }

    @Test func aChangeThatCouldNotBeKeptHoldsEachItemOfIt() throws {
        let refused = HeldFailure.git("A file changed.")
        let ended = try taken(
            outcome([
                (one, proposal(.change(fix))), (two, proposal(.sameChange(as: one))),
                (three, .noFix(reply: "It's fine.")),
            ]),
            from: running {
                $0.questions[one] = requestQuestion(answer: "Less.", sentFrom: Rows.at(-40))
                $0.held = [three]
            }, held: [one: .failure(refused)])
        expectEqual(ended.failure, refused)
        #expect(ended.state.questions.isEmpty)
        expectEqual(ended.state.held, [three, one, two])
        #expect(ended.state.heldCommits.isEmpty)
        // The rest of the round goes on, and the look for an old reply isn't lost.
        expectEqual(ended.state.outbox?.posts.first?.id, "reply:PRRT_3")
        expectEqual(
            ended.state.keptSentFrom, [one: KeptSentFrom(from: Rows.at(-40), at: Rows.now)])
        let missing = try taken(outcome([(one, proposal(.change(fix)))]))
        #expect(missing.failure != nil)
        expectEqual(missing.state.held, [one])
    }

    // An earlier Apply may have posted a reply, so whatever the item's next question is, its Apply
    // has to look first.
    @Test func theMarkOfAReplyThatMayHaveGoneStaysWithItsItem() throws {
        let from = Rows.at(-40)
        let onTheCard = running { $0.questions[one] = requestQuestion(sentFrom: from) }
        let aside = running { $0.keptSentFrom[one] = KeptSentFrom(from: from, at: Rows.at(-30)) }
        let tooOld = running {
            $0.keptSentFrom[one] = KeptSentFrom(from: from, at: Rows.at(-25 * 60))
        }
        for state in [onTheCard, aside] {
            for next in [proposal(.reply("No.")), .needsYou(question: "Shall I?")] {
                let state = try taken(outcome([(one, next)]), from: state).state
                expectEqual(state.questions[one]?.sentFrom, from)
                #expect(state.keptSentFrom.isEmpty)
            }
            let quiet = try taken(outcome([(one, .noAction)]), from: state).state
            expectEqual(quiet.keptSentFrom, [one: KeptSentFrom(from: from, at: Rows.now)])
        }
        let late = try taken(outcome([(one, .needsYou(question: "Shall I?"))]), from: tooOld).state
        #expect(late.questions[one]?.sentFrom == nil)
    }

    // Nobody waits for an answer in a conversation that somebody finished during the turn.
    @Test func aQuestionInAFinishedConversationStartsQuiet() throws {
        let asks = outcome([(one, .needsYou(question: "Shall I?"))])
        expectEqual(try taken(asks, full: read(resolved: true)).state.questions[one]?.isQuiet, true)
        expectEqual(try taken(asks, full: read(resolved: nil)).state.questions[one]?.isQuiet, false)
        let deleted = try taken(asks, full: read { $0.threads.removeFirst() }).state.questions[one]
        expectEqual(deleted?.isQuiet, true)
        #expect(deleted?.body == nil)
        // The rest of a cut list may still have it.
        let cut = try read(truncated: true) { $0.threads.removeFirst() }
        expectEqual(try taken(asks, full: cut).state.questions[one]?.isQuiet, false)
    }

    @Test func aTicketOfAnotherPROnlyAsks() throws {
        let ticket = ProposalKind.ticket(
            TicketPlan(key: "OPS-2", field: .criteria, change: "add it", reply: "Added."))
        let state = try taken(
            outcome([(one, proposal(ticket)), (two, .fixed(by: nil))], commit: fix)
        ).state
        expectEqual(state.questions[one]?.ask, .question(.unrelatedTicket))
        expectEqual(state.outbox?.posts.first?.id, "commit")
    }

    // A long quote is cut, and a comment outside a conversation has its author for its place.
    @Test func aQuestionQuotesTheRequest() throws {
        let item = try Rows.node("IC_1")
        let body = String(repeating: "a", count: Question.maxQuote + 1)
        let full = try read {
            $0.comments = [try Rows.comment("IC_1", by: Rows.person("user-c"), body: body)]
        }
        let made = Question.of("Why?", item: item, full: full, at: Rows.now, seenUntil: Rows.now)
        expectEqual(made.place, "Comment from user-c")
        expectEqual(made.kind, .comment)
        expectEqual(made.body, String(body.dropLast(2)) + "\u{2026}")
    }

    // MARK: - Why a fix waits

    @Test func aFixGoesByItselfOnlyWhileSomebodyWaitsForIt() throws {
        let fixes = outcome([(one, .fixed(by: nil)), (two, .fixed(by: nil))], commit: fix)
        func why(_ outcome: RequestOutcome, _ full: FullPR) -> String? {
            outcome.fixWaits(
                full, viewer: Rows.viewer, posted: [], seen: [one: Rows.at(-90), two: Rows.at(-90)])
        }
        func threads(_ change: (inout [FullThread]) throws -> Void) throws -> FullPR {
            try read { try change(&$0.threads) }
        }
        #expect(why(fixes, try read()) == nil)
        expectEqual(why(fixes, try read(resolved: true)), ProposalTexts.finishedMeanwhile)
        expectEqual(why(fixes, try read { $0.threads = [] }), ProposalTexts.finishedMeanwhile)
        expectEqual(why(fixes, try read(resolved: nil)), ProposalTexts.uncheckedMeanwhile)
        // One of the two is enough to want it.
        #expect(why(fixes, try threads { $0[0].thread.resolved = true }) == nil)
        #expect(why(fixes, try threads { $0.removeFirst() }) == nil)
        let answer = try Rows.comment("PRRC_9", by: Rows.person(Rows.viewer), at: Rows.at(-1))
        let answered = try threads {
            for index in $0.indices { $0[index].thread.comments.append(answer) }
        }
        expectEqual(why(fixes, answered), ProposalTexts.finishedMeanwhile)
        // A workflow never goes by itself, and no fix waits for nothing.
        let ci = CommitPlan(message: "ci: it", paths: ["src/a.swift", workflow])
        expectEqual(
            why(outcome([(one, .fixed(by: nil))], commit: ci), try read()),
            ProposalTexts.workflowFix)
        #expect(why(outcome([(one, .noAction)]), try read(resolved: true)) == nil)
    }

    // MARK: - The ends

    private func failed(
        _ failure: RoundFailure, hold items: [NodeID] = [one], files: [String] = [],
        _ change: (inout PRState) -> Void = { _ in }
    ) -> PRState {
        var state = running {
            ($0.handleOlder, $0.handleCopilot) = (true, true)
            change(&$0)
        }
        state.failRequest(failure, hold: items, files: files)
        #expect(state.round == nil)
        #expect(!state.handleOlder)
        #expect(!state.handleCopilot)
        return state
    }

    @Test func aFailedRoundHoldsItsItemsForAClick() {
        let state = failed(.timeout, hold: [one, two]) { $0.held = [three, one] }
        expectEqual(state.held, [three, one, two])
        #expect(state.lastError != nil)
        expectEqual(state.next, .again)
        #expect(state.waiting == nil)
    }

    // A failure that only the user can clear shows the files it's about, and says what's there
    // already first: that's why their own change didn't go.
    @Test func aFailureOnlyTheUserCanClearWaitsForThem() {
        let files = ["a", "b", "c", "d", "e", "f"]
        for (failure, kind) in [
            (RoundFailure.changesNotOnGitHub, WaitsForYou.Kind.unpushedRequest),
            (.fixHadEdits, .other), (.fixNotCommitted(nil), .other),
        ] {
            let state = failed(failure, files: files) { $0.lastError = "It broke." }
            #expect(state.lastError == nil)
            expectEqual(state.waiting?.kind, kind)
            expectEqual(state.waiting?.fileCount, 6)
            expectEqual(state.waiting?.files, Array(files.prefix(5)))
            expectEqual(state.held, [one])
        }
        let kept = failed(.changesNotOnGitHub, files: ["b"]) {
            $0.waiting = WaitsForYou(reason: "Your change didn't go.", files: ["a"])
        }
        expectEqual(kept.waiting, WaitsForYou(reason: "Your change didn't go.", files: ["b"]))
    }

    // What the agent left in the copy stops the next round before its turn, so the row says that
    // and offers to discard it, and not Try again, which could only fail.
    @Test func filesThatTheTurnLeftComeBeforeTheFailure() {
        for failure in [RoundFailure.timeout, .stopped, .sessionEnded] {
            let state = failed(failure, files: ["a"]) { $0.lastError = "It broke." }
            #expect(state.lastError == nil)
            expectEqual(state.waiting?.kind, .unpushedRequest)
            expectEqual(state.waiting?.files, ["a"])
            expectEqual(state.held, [one])
        }
    }

    // A second reason goes after the one on the row, wherever that is, and what helps stays.
    @Test func theRowTakesASecondReason() {
        func adds(to state: PRState) -> PRState? {
            var state = state
            return state.addToReason("And this.") ? state : nil
        }
        #expect(adds(to: PRState()) == nil)
        var failed = PRState()
        failed.fail(.timeout, .request)
        let both = adds(to: failed)
        expectEqual(both?.lastError, (failed.lastError ?? "") + " And this.")
        expectEqual(both?.next, failed.next)
        var waits = PRState()
        waits.waiting = WaitsForYou(reason: "Your files.", files: ["a"])
        expectEqual(
            adds(to: waits)?.waiting, WaitsForYou(reason: "Your files. And this.", files: ["a"]))
    }

    // A click on Revise that came during a round is only spent by a round that took it.
    // One that's posting had saved its outcome by then.
    @Test func onlyTheRoundThatTookAReworkSpendsIt() {
        for (phase, item, stays) in [
            (RoundPhase.running, two, false), (.running, three, true), (.posting, one, true),
        ] {
            let state = failed(.timeout) {
                $0.round = requestRound(phase)
                $0.reworkOnly = true
                $0.questions[item] = requestQuestion(answer: "Less.")
            }
            expectEqual(state.reworkOnly, stays, "\(phase)")
        }
    }

    @Test func aGoodRoundClearsTheRow() {
        var state = running {
            $0.round = requestRound(.posting)
            ($0.reworkOnly, $0.lastError) = (true, "It broke.")
            $0.waiting = WaitsForYou(reason: "An old reason.")
            $0.questions[one] = requestQuestion(answer: "Less.")
        }
        state.endRequest()
        #expect(state.round == nil)
        #expect(state.lastError == nil)
        #expect(state.waiting == nil)
        #expect(state.held.isEmpty)
        // The click came after the round had its answers.
        #expect(state.reworkOnly)
        // A round of another kind isn't its business.
        var other = running { $0.round?.kind = .conflict }
        other.endRequest()
        #expect(other.round != nil)
    }
}
