// When something may start on a PR of the user (RequestGate), and what Bifrost cleans up of one
// that the poll no longer lists (AwayRule). Each table starts from a PR where nothing goes on,
// and changes one thing in each row.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias Change = (inout RequestGate) -> Void

private let outbox = Outbox(
    headSHA: ciCommit("a"), mergeBase: ciCommit("a"), startedAt: Rows.now, seen: [:], posts: [])

@MainActor @Suite("when something may start on a PR", .testTimeLimit)
struct RequestGateTests {
    // Whatever runs on the PR now.
    private let running: [(String, Change)] = [
        ("a round", { $0.state.round = requestRound(.posting) }), ("a job", { $0.hasJob = true }),
        ("your own request", { $0.sideWork = [.ownRequest] }),
        ("an Apply", { $0.sideWork = [.apply] }), ("a clean-up", { $0.sideWork = [.cleanUp] }),
        ("a discard", { $0.sideWork = [.discard] }),
        ("Remove all clones", { $0.isRemoving = true }),
    ]

    // The rows where the question gets another answer than for a PR where nothing goes on.
    private func stoppedBy(
        _ rows: [(String, Change)], _ start: RequestGate = RequestGate(),
        _ asks: (RequestGate) -> Bool
    ) -> [String] {
        #expect(asks(start))
        return rows.filter {
            var gate = start
            $0.1(&gate)
            return !asks(gate)
        }.map(\.0)
    }

    @Test func aClickQueuesOneRound() throws {
        let pull = try Rows.pull("Owner-A/Repo-A#7", author: Rows.viewer)
        let rows = running + [
            ("a queued round", { $0.hasQueuedRequest = true }),
            ("another kind waits", { $0.hasQueued = true }),
            ("an outbox", { $0.state.outbox = outbox }),
        ]
        expectEqual(
            stoppedBy(rows) { $0.canQueue(pull) },
            ["a round", "a job", "Remove all clones", "a queued round"])
        #expect(!RequestGate().canQueue(nil))
        let fork = try Rows.pull("Owner-A/Repo-A#7", author: Rows.viewer, fork: true)
        #expect(!RequestGate().canQueue(fork))
        #expect(!RequestGate().canTakeOwnRequest(fork))
        #expect(!RequestGate().canTakeOwnRequest(nil))
    }

    // Writes that stopped wait for a click, so a poll never sends them again by itself.
    @Test func aPollStartsNothingWhereSomethingWaits() {
        let rows = running + [
            ("a queued round", { $0.hasQueued = true }),
            ("an outbox", { $0.state.outbox = outbox }),
            ("a session in use", { $0.holdsUpRounds = true }),
        ]
        expectEqual(
            stoppedBy(rows) { $0.isFreeForNewWork },
            ["a round", "a job", "a queued round", "an outbox", "a session in use"])
    }

    // Two at a time would commit or reset each other's files.
    @Test func yourOwnRequestHasTheCopyToItself() throws {
        let pull = try Rows.pull("Owner-A/Repo-A#7", author: Rows.viewer)
        let rows = running + [
            ("somebody types", { $0.isInUse = true }), ("a quit", { $0.isStopped = true }),
        ]
        expectEqual(stoppedBy(rows) { $0.canTakeOwnRequest(pull) }, rows.map(\.0))
    }

    @Test func aDiscardHasTheCopyToItself() {
        var waits = RequestGate()
        waits.state.waiting = WaitsForYou(reason: "Files.")
        let rows = running + [
            ("somebody types", { $0.isInUse = true }), ("an outbox", { $0.state.outbox = outbox }),
            ("nothing to discard", { $0.state.waiting = nil }),
        ]
        expectEqual(stoppedBy(rows, waits) { $0.canDiscard() }, rows.map(\.0))
        // A discard asks once more after its own reads.
        expectEqual(
            stoppedBy(rows, waits) { $0.canDiscard(discarding: true) },
            rows.map(\.0).filter { $0 != "a discard" })
    }

    @Test func theRestIsOnlyDroppedWhileNothingSendsIt() {
        var kept = RequestGate()
        kept.state.outbox = outbox
        let rows = running + [("nothing to drop", { $0.state.outbox = nil })]
        expectEqual(
            stoppedBy(rows, kept) { $0.canDropOutbox },
            [
                "a round", "a job", "your own request", "an Apply", "Remove all clones",
                "nothing to drop",
            ])
    }

    // The click that a round waits with lasts over a restart, and an answer waits as new work.
    @Test func aClickInTheFileStartsItsOwnKindOfRound() {
        func trigger(_ change: (inout PRState) -> Void) -> RoundTrigger {
            var state = PRState()
            change(&state)
            return ReviewRounds.requestTrigger(state)
        }
        expectEqual(trigger { $0.handleOlder = true }, .handleNow)
        expectEqual(trigger { $0.handleCopilot = true }, .copilot)
        expectEqual(trigger { $0.reworkOnly = true }, .rework)
        expectEqual(trigger { ($0.handleOlder, $0.reworkOnly) = (true, true) }, .handleNow)
        expectEqual(trigger { _ in }, .newWork)
        expectEqual(ReviewRounds.requestTrigger(nil), .newWork)
    }

    // The row has room for five, and the question before a discard lists them all.
    @Test func aBigChangeKeepsFiveNamesAndItsCount() {
        let files = (1...42).map { String(format: "file-%02d", $0) }
        let waiting = WaitsForYou(reason: "Files.", files: files)
        expectEqual(waiting.files, Array(files.prefix(5)))
        expectEqual(waiting.fileCount, 42)
        var state = PRState()
        state.waiting = waiting
        var dropped = DroppedFields()
        expectEqual(PRState(stored: state.stored, dropped: &dropped).waiting, waiting)
    }
}

@MainActor @Suite("what goes of a PR that went away", .testTimeLimit)
struct AwayRuleTests {
    private let minute = 60.0, day = 24 * 60 * 60.0

    @Test func onlyAMergeEndsTheWorkAtOnce() {
        for state in [PRLifecycle.open, .closed, nil] {
            for (away, step) in [
                (0, AwayRule.Step.wait), (day - 1, .wait), (day, .copy), (90 * day, .copy),
            ] {
                let made = AwayRule.step(state, away: away, keptOnlyCards: false)
                expectEqual(made, step, "\(String(describing: state)) after \(away)")
            }
            // The copy has gone, and its cards go much later.
            for (away, step) in [
                (day, AwayRule.Step.wait), (30 * day - 1, .wait), (30 * day, .oldCards),
            ] {
                expectEqual(AwayRule.step(state, away: away, keptOnlyCards: true), step)
            }
        }
        for kept in [false, true] {
            expectEqual(AwayRule.step(.merged, away: 0, keptOnlyCards: kept), .merged)
        }
    }

    // The search leaves an open PR out now and then, and a missing one may only be out of sight.
    @Test func onlyAMergeOrACloseStopsTheRound() {
        expectEqual(AwayRule.stops(.merged), .requestGone)
        expectEqual(AwayRule.stops(.closed), .prClosed)
        #expect(AwayRule.stops(.open) == nil)
        #expect(AwayRule.stops(nil) == nil)
    }

    @Test func gitHubIsAskedNowAndThen() {
        for (last, cards, reads) in [
            (nil, false, true), (nil, true, true), (.seconds(899), false, false),
            (.seconds(900), false, true), (.seconds(900), true, false),
            (.seconds(86_399), true, false), (.seconds(86_400), true, true),
        ] as [(Duration?, Bool, Bool)] {
            expectEqual(AwayRule.reads(since: last, keptOnlyCards: cards), reads, "\(last as Any)")
        }
    }

    // A copy that has to stay doesn't keep the cards of a PR that isn't open for good.
    @Test func cardsGoAfterAMonthUnlessThePRIsOpen() {
        var cards = PRState(), unsent = PRState(), own = PRState()
        cards.held = [requestItems.one]
        unsent.outbox = outbox
        own.outbox = outbox
        own.outbox?.own = true
        for state in [cards, unsent] {
            #expect(AwayRule.losesCards(state, .closed, away: 30 * day))
            #expect(AwayRule.losesCards(state, nil, away: 30 * day))
            #expect(!AwayRule.losesCards(state, .open, away: 90 * day))
            #expect(!AwayRule.losesCards(state, .closed, away: 30 * day - 1))
        }
        for state in [own, PRState(), nil] {
            #expect(!AwayRule.losesCards(state, .closed, away: 90 * day))
        }
        #expect(AwayRule.hasUnsentReplies(unsent))
        #expect(!AwayRule.hasUnsentReplies(own))
        #expect(!AwayRule.hasUnsentReplies(nil))
    }

    @Test func theCardsOutliveTheCopy() {
        var state = PRState()
        state.questions[requestItems.one] = requestQuestion(.change(requestChange()))
        state.waiting = WaitsForYou(reason: "Files.", files: ["a"])
        state.requestSession = SessionRef(sessionID: SessionID(CIWorld.session)!, name: "a")
        (state.handleOlder, state.reworkOnly, state.leftOutNoted) = (true, true, true)
        state.leftOutSince = Rows.at(-60)
        state.outbox = outbox
        state.outbox?.own = true
        var bare = state
        state.loseCopy()
        expectEqual(state.keptSince, Rows.at(-60))
        #expect(state.leftOutSince == nil)
        #expect(!state.leftOutNoted)
        #expect(state.waiting == nil)
        #expect(state.requestSession == nil)
        #expect(!state.handleOlder)
        #expect(!state.reworkOnly)
        // The change of your own request went with the copy, saved if it was still there.
        #expect(state.outbox == nil)
        expectEqual(state.questions.count, 1)
        bare.questions = [:]
        bare.outbox?.own = false
        bare.loseCopy()
        #expect(bare.keptSince == nil)
        #expect(bare.outbox != nil)
        state.lastError = "It broke."
        state.handled[requestItems.two] = Handled(at: Rows.now, lastReplyAt: nil)
        state.loseMerged()
        #expect(state.keptSince == nil)
        #expect(state.lastError == nil)
        expectEqual(state.handled.count, 1)
        bare.loseMerged()
        #expect(bare.outbox == nil)
    }
}
