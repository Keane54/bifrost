import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The rules of the For review tab (docs/behaviour/reviews.md, "The rows"): the states, the
// flash, the order, the marks that a poll leaves in the state, the team filter and Remove.

private typealias R = Rows

// The state of the row of one PR, or nil when the PR shows no row.
private func stateOf(
    _ pr: PullRequest, _ state: ReviewsState, _ config: ReviewsConfig = ReviewsConfig()
) -> ToReviewState? {
    R.toReview(R.answer(toReview: [pr]), state, config).first?.toReviewState
}

// A state that saw the request of the key, after the first turn-on.
private func seen(
    _ key: PRKey, at time: Date = R.at(-60), baseline: Bool = false
) -> ReviewsState {
    var state = R.turnedOn()
    state.requests[key] = RequestMark(firstSeen: time, baseline: baseline)
    return state
}

// A mark of Claude with a finding of each kind in the list, on the commit of the character.
private func findingsMark(
    _ kinds: [FindingKind], value: Recommendation = .approve, review: String? = nil,
    deleted: Bool = false, note: String = "", head: Character = "a"
) throws -> RecommendationMark {
    RecommendationMark(
        value: value, why: "", headSHA: try R.commit(head), reviewID: try review.map(R.node),
        at: R.at(-5), deleted: deleted, note: note,
        findings: kinds.map { Finding(kind: $0, place: nil, body: "A point.", onDiff: false) })
}

extension HeadChecks {
    // CI passed on the head.
    fileprivate static let passed = HeadChecks(
        rollup: .passed, onHead: true, testMerge: .made(.absent))
}

@Suite("the For review rows", .testTimeLimit)
struct ToReviewRulesTests {
    // gh is on another account. What was there already gives no notice and starts no work, and
    // Reviewed begins again. What came for the first account is still known when it's back.
    @Test func anotherAccountIsATurnOnOfItsOwn() throws {
        var state = Rows.turnedOn()
        state.consentToAutoFix(now: R.at(-900))
        let mine = try R.pull("owner-a/repo-a#1", requestedAt: R.at(-50))
        let theirs = try R.pull("owner-b/repo-b#2", requestedAt: R.at(-40))
        let talk = try R.pull(
            "owner-b/repo-b#3", threads: [try R.thread("PRRT_1", by: R.person("user-b"))])
        expectEqual(state.recordPoll(R.answer(toReview: [mine]), now: R.at(-30)), [mine.key])
        state.pauses[mine.key] = R.at(600)
        state.reviewed[mine.key] = ReviewedMark(
            title: "A change", author: "user-a", verdict: .approve, reviewedAt: R.at(-70),
            updatedAt: R.at(-70))
        let fixFrom = state.fixFrom

        let other = R.answer(toReview: [theirs], mine: [talk], viewer: "viewer-b")
        #expect(state.recordPoll(other, now: R.at(-20)).isEmpty)
        #expect(state.requests[theirs.key]?.baseline == true && state.reviewed.isEmpty)
        #expect(try state.baseline == [R.node("PRRT_1")] && state.fixFrom == R.at(-20))
        #expect(state.requests[mine.key]?.baseline == false && state.pauses[mine.key] != nil)
        // From then on it's like any other account.
        let later = try R.pull("owner-b/repo-b#4", requestedAt: R.at(-15))
        let next = R.answer(toReview: [theirs, later], mine: [talk], viewer: "Viewer-B")
        expectEqual(state.recordPoll(next, now: R.at(-10)), [later.key])
        expectEqual(state.fixFrom, R.at(-20))

        #expect(state.recordPoll(R.answer(toReview: [mine]), now: R.at(-5)).isEmpty)
        #expect(state.requests[mine.key]?.baseline == false && state.fixFrom != fixFrom)
        var dropped = DroppedFields()
        let read = ReviewsState(stored: state.stored, dropped: &dropped)
        #expect(read == state && dropped.names.isEmpty)
    }

    // The repository got another name. What Bifrost did on the PR counts there too, so nothing is
    // answered twice. Its copy stays under the old name, and so does the session that runs in it.
    @Test func aRenamedRepositoryKeepsTheRecordOfItsPRs() throws {
        var state = Rows.turnedOn()
        let before = try R.pull("owner-a/repo-a#1", id: "PR_1")
        var known = PRState()
        known.handled[try R.node("IC_1")] = Handled(at: R.at(-60), lastReplyAt: R.at(-60))
        known.hold([try R.node("PRRT_1")])
        known.requestSession = SessionRef(
            sessionID: "0b2c9a52-7a0e-4b57-9a0c-1d7f4a2f9f10", name: "a")
        state.prs[before.key] = known
        state.recordPoll(R.answer(mine: [before]), now: R.at(-30))
        expectEqual(state.prs[before.key]?.id, try R.node("PR_1"))
        var dropped = DroppedFields()
        state = ReviewsState(stored: state.stored, dropped: &dropped)
        #expect(dropped.names.isEmpty)

        let after = try R.pull("owner-a/new-name#1", id: "PR_1")
        let other = try R.pull("owner-a/repo-b#1", id: "PR_2")
        var busy = state
        state.recordPoll(R.answer(mine: [after, other]), now: R.now)
        let record = try #require(state.prs[after.key])
        #expect(record.handled == known.handled && record.held == known.held)
        #expect(record.requestSession == nil && state.prs[other.key] == nil)
        #expect(state.prs[before.key]?.requestSession == known.requestSession)
        #expect(state.prs[before.key]?.handled.isEmpty == true)
        // A round that runs ends first.
        busy.prs[before.key]?.round = ActiveRound(
            phase: .running, startedAt: R.at(-1), at: R.at(-1), kind: .request)
        busy.recordPoll(R.answer(mine: [after]), now: R.now)
        #expect(busy.prs[after.key] == nil && busy.prs[before.key]?.round != nil)
    }

    // A team request shows its text in the light cyan accent.
    @Test func aTeamRequestShowsItsTextInTheAccent() throws {
        let team = try R.pull("owner-a/repo-a#2", direct: false, requestedAt: R.at(-60))
        let rows = R.toReview(R.answer(toReview: [team]), ReviewsState())
        expectEqual(rows.map(\.status), [RowLabel(text: "Team request", tone: .accent, tip: nil)])
    }

    @Test func theRequestsOpenAtTheFirstTurnOnDoNotFlash() throws {
        var state = ReviewsState()
        let open = try R.pull("owner-a/repo-a#1", requestedAt: R.at(-90))
        let team = try R.pull("owner-a/repo-a#2", direct: false, requestedAt: R.at(-60))
        let first = R.answer(toReview: [open, team])
        #expect(!ReviewRows.isNewRequest(open, state))
        #expect(state.recordPoll(first, now: R.at(-30)).isEmpty)
        expectEqual(state.turnedOnAt, R.at(-30))
        expectEqual(state.requests[open.key], RequestMark(firstSeen: R.at(-30), baseline: true))
        let rows = R.toReview(first, state)
        expectEqual(rows.map(\.toReviewState), [.waitingForYou, .teamRequest])
        #expect(rows.allSatisfy { !$0.flash })

        // A request made after the turn-on flashes. A request from before the turn-on that shows
        // only now, because GitHub gave more than 50, does not.
        let later = try R.pull("owner-a/repo-b#3", requestedAt: R.at(-10))
        let beyond = try R.pull("owner-a/repo-b#4", requestedAt: R.at(-120))
        let next = R.answer(toReview: [open, team, later, beyond])
        #expect(ReviewRows.isNewRequest(later, state))
        #expect(!ReviewRows.isNewRequest(beyond, state))
        expectEqual(state.recordPoll(next, now: R.now), [later.key])
        expectEqual(state.requests[beyond.key], RequestMark(firstSeen: R.now, baseline: true))
        let rows2 = R.toReview(next, state)
        expectEqual(rows2.map(\.id), [later.key, beyond.key, open.key, team.key])
        expectEqual(rows2.map(\.flash), [true, false, false, false])
    }

    @Test func theFirstTurnOnStartsTheNewRequestWorkAndKeepsAnEarlierStart() throws {
        let answer = R.answer(toReview: [try R.pull("owner-a/repo-a#1")])
        var fresh = ReviewsState()
        fresh.recordPoll(answer, now: R.now)
        expectEqual(fresh.fixFrom, R.now)
        // A state with a start keeps it, and a later poll never moves it.
        var started = ReviewsState()
        started.fixFrom = R.at(-5)
        started.recordPoll(answer, now: R.now)
        started.recordPoll(answer, now: R.at(5))
        expectEqual(started.fixFrom, R.at(-5))
    }

    @Test func theFirstTurnOnMarksTheOpenItemsOfMyPRs() throws {
        var state = ReviewsState()
        let member = R.person("user-e")
        let mine = try R.pull(
            "owner-a/repo-c#9", direct: false,
            reviews: [
                R.review("PRR_c1", by: R.copilot, .commented),
                R.review("PRR_m1", by: member, .changesRequested, body: "Split this."),
            ],
            threads: [
                R.thread("PRRT_1", by: R.copilot, review: "PRR_c1"),
                R.thread("PRRT_2", by: member, resolved: true),
            ],
            comments: [R.comment("IC_1", by: member)])
        state.recordPoll(R.answer(mine: [mine]), now: R.now)
        try expectEqual(state.baseline, [R.node("PRRT_1"), R.node("PRR_m1"), R.node("IC_1")])

        // A later poll keeps the marks of the first turn-on.
        state.recordPoll(R.answer(), now: R.at(5))
        #expect(state.turnedOnAt == R.now && state.baseline.count == 3)
    }

    @Test func aRequestAgainFlashesAndLosesItsPause() throws {
        let key = try R.key("owner-a/repo-a#1")
        let teamKey = try R.key("owner-a/repo-a#2")
        var state = seen(key, at: R.at(-100), baseline: true)
        state.requests[teamKey] = RequestMark(firstSeen: R.at(-100), baseline: true)
        state.pauses = [key: R.at(30), teamKey: R.at(30)]
        var reviewed = PRState()
        reviewed.lastError = "The review failed."
        reviewed.recommendation = RecommendationMark(
            value: .comment, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-90))
        state.prs[key] = reviewed

        // The same request time changes nothing.
        let same = try R.pull(key.text, requestedAt: R.at(-100))
        var unchanged = state
        #expect(unchanged.recordPoll(R.answer(toReview: [same]), now: R.now).isEmpty)
        expectEqual(unchanged.pauses[key], R.at(30))

        // A direct request made again is new: it loses its pause, its mark and its error. A team
        // request made again keeps its pause.
        let again = try R.pull(key.text, requestedAt: R.at(-5))
        let teamAgain = try R.pull(teamKey.text, direct: false, requestedAt: R.at(-5))
        #expect(ReviewRows.isNewRequest(again, state))
        #expect(!ReviewRows.isNewRequest(teamAgain, state))
        let answer = R.answer(toReview: [again, teamAgain])
        expectEqual(state.recordPoll(answer, now: R.now), [key])
        expectEqual(state.requests[key], RequestMark(firstSeen: R.now, baseline: false))
        expectEqual(state.pauses, [teamKey: R.at(30)])
        #expect(state.prs[key]?.lastError == nil && state.prs[key]?.recommendation == nil)
        let rows = R.toReview(answer, state)
        expectEqual(rows.map(\.toReviewState), [.newRequest, .paused(until: R.at(30))])
        expectEqual(rows.map(\.flash), [true, false])
    }

    @Test func aLateClockNeverMakesARequestNewAgain() throws {
        var state = R.turnedOn()
        // GitHub's time of the request is after the clock of this computer.
        let ahead = try R.pull("owner-a/repo-a#1", requestedAt: R.at(3))
        expectEqual(state.recordPoll(R.answer(toReview: [ahead]), now: R.now), [ahead.key])
        expectEqual(state.requests[ahead.key]?.firstSeen, R.at(3))
        #expect(state.recordPoll(R.answer(toReview: [ahead]), now: R.at(1)).isEmpty)
    }

    @Test func anApprovedPRDoesNotFlash() throws {
        var state = R.turnedOn()
        let approved = try R.pull("owner-a/repo-a#1", requestedAt: R.at(-5), decision: .approved)
        // A PR with no required reviews has no decision, and it flashes.
        let open = try R.pull("owner-a/repo-a#2", requestedAt: R.at(-5))
        let answer = R.answer(toReview: [approved, open])
        state.recordPoll(answer, now: R.now)
        let rows = R.toReview(answer, state)
        expectEqual(rows.map(\.id), [open.key, approved.key])
        expectEqual(rows.map(\.toReviewState), [.newRequest, .approvedByOthers])
        expectEqual(rows.map(\.flash), [true, false])
    }

    // A new request that a failed check stops does not flash (user decision, 2026-11-19): the user
    // cannot review it yet. It keeps its state, the "Checks failed" text and no Review. Running or
    // passed CI, or no checks, flash as before.
    @Test func aNewRequestWithFailingCIDoesNotFlash() throws {
        let key = try R.key("owner-a/repo-a#1")
        func row(_ ci: CIState?) throws -> ReviewRow {
            let answer = R.answer(toReview: [try R.pull(key.text, ci: ci)])
            return try #require(R.toReview(answer, seen(key)).first)
        }
        let failing = try row(.failing)
        #expect(failing.toReviewState == .newRequest && !failing.flash)
        #expect(failing.status.text == "Checks failed" && failing.status.tone == .red)
        #expect(!failing.reviewable && failing.ci == .failing && failing.isStoppedByChecks)
        // An optional one still says that it failed, but a review can start, so it flashes.
        var pull = try R.pull(key.text, ci: .failing)
        pull.failsOnlyOptional = true
        let optional = try #require(R.toReview(R.answer(toReview: [pull]), seen(key)).first)
        #expect(optional.reviewable && !optional.isStoppedByChecks && optional.flash)
        #expect(optional.status.text == "Checks failed" && optional.status.tone == .red)
        #expect(optional.status.tip == RowText.optionalFailingTip && optional.approve == nil)
        for ci: CIState? in [.running, .passed, nil] {
            #expect(try row(ci).flash)
        }
    }

    // A new request notifies one time, at the first poll where its row flashes. While its CI
    // fails, its notice waits in its mark, also over more polls. The first poll where CI does not
    // fail gives the notice and ends the wait. A later fail and pass of CI gives no notice.
    @Test func theNoticeOfARequestWithFailingCIWaitsAndGoesOutOnce() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = R.turnedOn()
        func poll(_ ci: CIState?, at minutes: Double) throws -> [PRKey] {
            let pr = try R.pull(key.text, requestedAt: R.at(-5), ci: ci)
            let answer = R.answer(toReview: [pr])
            let arrived = state.recordPoll(answer, now: R.at(minutes))
            return state.recordNotices(R.toReview(answer, state), arrived: arrived)
        }
        for minutes in [0.0, 2] {
            #expect(try poll(.failing, at: minutes).isEmpty)
            expectEqual(state.requests[key]?.noticeWaitsForCI, true)
        }
        try expectEqual(poll(.passed, at: 4), [key])
        expectEqual(state.requests[key]?.noticeWaitsForCI, false)
        for (ci, minutes) in [(CIState.passed, 6.0), (.failing, 8), (.running, 10), (.passed, 12)] {
            #expect(try poll(ci, at: minutes).isEmpty)
        }
        expectEqual(state.requests[key]?.noticeWaitsForCI, false)

        // A request with running CI notifies at once, as before, and nothing waits.
        state = R.turnedOn()
        try expectEqual(poll(.running, at: 0), [key])
        expectEqual(state.requests[key]?.noticeWaitsForCI, false)
    }

    // What GitHub says about the failed checks of a request, poll by poll. nil: it isn't known.
    private enum Checks { case optional, required, unknown, running, passed }

    // The polls that notify, for a request with these checks at each of them.
    private func notices(
        _ polls: [Checks], from start: ReviewsState, draft: Int = 0
    ) throws -> [Int] {
        var state = start
        let key = try R.key("owner-a/repo-a#1")
        return try polls.indices.filter { at in
            let ci: CIState =
                switch polls[at] {
                case .optional, .required, .unknown: .failing
                case .running: .running
                case .passed: .passed
                }
            var pr = try R.pull(key.text, requestedAt: R.at(-5), ci: ci, draft: at < draft)
            pr.failsOnlyOptional =
                switch polls[at] {
                case .optional: true
                case .required: false
                case .unknown, .running, .passed: nil
                }
            let answer = R.answer(toReview: [pr])
            let arrived = state.recordPoll(answer, now: R.at(Double(at)))
            let due = state.recordNotices(R.toReview(answer, state), arrived: arrived)
            // A restart between two polls changes nothing.
            var dropped = DroppedFields()
            let mark = try #require(state.requests[key])
            expectEqual(RequestMark(stored: mark.stored, dropped: &dropped), mark)
            return due == [key]
        }
    }

    // A request that only optional checks failed on can be reviewed, so it notifies, and only one
    // time, whatever its checks do later. One that may be held back waits until that's settled.
    @Test func aRequestNotifiesOnceWhenNoRequiredCheckFails() throws {
        let start = R.turnedOn()
        try expectEqual(
            notices([.optional, .passed, .optional, .required, .optional], from: start), [0])
        try expectEqual(notices([.passed, .optional, .passed], from: start), [0])
        try expectEqual(notices([.required, .required, .optional, .passed], from: start), [2])
        try expectEqual(notices([.required, .passed, .optional], from: start), [1])
        try expectEqual(
            notices([.unknown, .unknown, .optional, .unknown, .optional], from: start), [2])
        try expectEqual(notices([.unknown, .required, .running], from: start), [2])
        try expectEqual(notices([.optional, .optional, .optional], from: start, draft: 1), [1])
    }

    // GitHub couldn't give the checks. That's no reason to say that a failed one is over, and it's
    // none to say nothing of a new request, as they may never come.
    @Test func unreadChecksKeepANoticeWaiting() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = R.turnedOn()
        func poll(_ ci: CIState?, _ rollup: Rollup) throws -> [PRKey] {
            let pr = try R.pull(
                key.text, requestedAt: R.at(-5), ci: ci, checks: HeadChecks(rollup: rollup))
            let answer = R.answer(toReview: [pr])
            let arrived = state.recordPoll(answer, now: R.now)
            return state.recordNotices(R.toReview(answer, state), arrived: arrived)
        }
        #expect(try poll(.failing, .failing).isEmpty && poll(nil, .unread).isEmpty)
        try expectEqual(poll(nil, .absent), [key])
        state = R.turnedOn()
        try expectEqual(poll(nil, .unread), [key])
    }

    // 2.0.0 kept quiet about a request with only optional failures. After an update that one stays
    // quiet until something changes, also when GitHub doesn't say at first what failed.
    @Test func anUpdateDoesNotNotifyOfOldRequests() throws {
        let key = try R.key("owner-a/repo-a#1")
        var old = R.turnedOn()
        old.requests[key] = RequestMark(
            firstSeen: R.at(-5), baseline: false, noticeWaitsForCI: true)
        #expect(try notices([.optional, .optional], from: old).isEmpty)
        #expect(try notices([.unknown, .optional, .unknown, .optional], from: old).isEmpty)
        try expectEqual(notices([.optional, .running, .optional], from: old), [1])
        try expectEqual(notices([.optional, .required, .optional, .passed], from: old), [2])
        try expectEqual(notices([.required, .optional, .passed], from: old), [1])
        // One that notified before has no wait, so nothing about it is new.
        old.requests[key]?.endWait()
        #expect(try notices([.optional, .required, .passed], from: old).isEmpty)
    }

    // A draft says nothing until it's ready for review, and then it's a new request, however long
    // it was there and also when it goes back in between.
    @Test(arguments: [true, false]) func aDraftNotifiesOnceItIsReady(_ isFirst: Bool) throws {
        var state = isFirst ? ReviewsState() : R.turnedOn()
        func poll(_ draft: Bool, at minutes: Double) throws -> [PRKey] {
            let pr = try R.pull("owner-a/repo-a#1", requestedAt: R.at(-5), draft: draft)
            let answer = R.answer(toReview: [pr])
            let arrived = state.recordPoll(answer, now: R.at(minutes))
            let rows = R.toReview(answer, state)
            expectEqual(rows.map(\.flash), [!draft])
            return state.recordNotices(rows, arrived: arrived)
        }
        let key = try R.key("owner-a/repo-a#1")
        #expect(try poll(true, at: 0).isEmpty && poll(true, at: 2).isEmpty)
        let before = state
        #expect(try poll(true, at: 4).isEmpty && state == before)
        #expect(try poll(false, at: 6) == [key] && poll(false, at: 8).isEmpty)
        #expect(try poll(true, at: 10).isEmpty && poll(false, at: 12) == [key])
        // One you've had the agent look at isn't new.
        state.prs[key, default: PRState()].actedAt = R.at(13)
        let acted = try R.pull(key.text, requestedAt: R.at(-5))
        let rows = R.toReview(R.answer(toReview: [acted]), state)
        expectEqual(rows.map(\.toReviewState), [.waitingForYou])
    }

    // You had the agent look at the draft, so the row isn't new once it's ready, but that it's
    // ready is. With a failed check it waits for that, also over a restart, and one you've put off
    // or reviewed says nothing.
    @Test func aDraftYouLookedAtStillNotifies() throws {
        let key = try R.key("owner-a/repo-a#1")
        func poll(
            _ state: inout ReviewsState, draft: Bool = false, _ ci: CIState? = nil,
            decision: ReviewDecision? = nil
        ) throws -> [PRKey] {
            let pr = try R.pull(
                key.text, requestedAt: R.at(-5), decision: decision, ci: ci, draft: draft)
            let answer = R.answer(toReview: [pr])
            let arrived = state.recordPoll(answer, now: R.now)
            let due = state.recordNotices(R.toReview(answer, state), arrived: arrived)
            var dropped = DroppedFields()
            let mark = try #require(state.requests[key])
            state.requests[key] = RequestMark(stored: mark.stored, dropped: &dropped)
            return due
        }
        var looked = R.turnedOn()
        #expect(try poll(&looked, draft: true).isEmpty)
        looked.prs[key, default: PRState()].actedAt = R.at(1)
        var state = looked
        #expect(try poll(&state, .failing).isEmpty && poll(&state, .failing).isEmpty)
        #expect(try poll(&state, .passed) == [key] && poll(&state, .passed).isEmpty)
        state = looked
        state.pauses[key] = R.at(30)
        #expect(try poll(&state).isEmpty)
        state = looked
        #expect(try poll(&state, decision: .approved).isEmpty)
    }

    // A waiting notice goes with no notification when the row is not a new request any more: the
    // user acted on it in Bifrost, paused it, started a review on GitHub or gave a review that
    // GitHub confirmed here, or others approved it. Then CI that passes gives no notice.
    @Test func aWaitingNoticeGoesWhenTheRowIsNoLongerANewRequest() throws {
        let key = try R.key("owner-a/repo-a#1")
        var waiting = seen(key, at: R.at(-5))
        waiting.requests[key]?.wait()
        let passed = try R.pull(key.text, requestedAt: R.at(-5), ci: .passed)
        func notices(
            _ start: ReviewsState, _ pr: PullRequest, here: [PRKey: ConfirmedReview] = [:]
        ) -> (state: ToReviewState?, due: [PRKey], waits: Bool?) {
            var state = start
            let rows = ReviewRows.toReview(
                R.answer(toReview: [pr]), state, ReviewsConfig(), reviewedHere: here, now: R.now)
            let due = state.recordNotices(rows, arrived: [])
            return (rows.first?.toReviewState, due, state.requests[key]?.noticeWaitsForCI)
        }
        // With no change, the notice goes out now.
        let plain = notices(waiting, passed)
        #expect(plain.state == .newRequest && plain.due == [key] && plain.waits == false)

        var acted = waiting
        acted.prs[key, default: PRState()].actedAt = R.at(-1)
        var paused = waiting
        paused.pauses[key] = R.at(30)
        let pending = try R.pull(key.text, requestedAt: R.at(-5), ci: .passed, pending: "PRR_p")
        let approved = try R.pull(
            key.text, requestedAt: R.at(-5), decision: .approved, ci: .passed)
        let reviewed = [key: ConfirmedReview(.comment, head: passed.headSHA)]
        let ended = [
            notices(acted, passed), notices(paused, passed), notices(waiting, pending),
            notices(waiting, approved), notices(waiting, passed, here: reviewed),
        ]
        expectEqual(
            ended.map(\.state),
            [
                .waitingForYou, .paused(until: R.at(30)), .draftReady, .approvedByOthers,
                .youCommented,
            ])
        #expect(ended.allSatisfy { $0.due.isEmpty && $0.waits == false })
    }

    // A review starts from what Huginn has read. Yours only count when it has read nothing.
    @Test func whatAReviewWouldStartFrom() {
        typealias Seen = ReviewRow.SeenBefore
        expectEqual(Seen(huginns: nil, yours: [], head: "b"), nil)
        expectEqual(Seen(huginns: "a", yours: ["b"], head: "b"), .older)
        expectEqual(Seen(huginns: "b", yours: ["a"], head: "b"), .newest)
        expectEqual(Seen(huginns: nil, yours: ["a"], head: "b"), .older)
        expectEqual(Seen(huginns: nil, yours: ["a", "b"], head: "b"), .newest)
    }

    // A review that the user submits on GitHub can show while the search still lists the PR, as a
    // team request. With team requests on, the row is a "You ..." state and the wait clears with
    // no notification. With team requests off, the PR has no row, the wait stays and no notice
    // goes out.
    @Test func aReviewOnGitHubEndsOrKeepsAWaitingNoticeByTheTeamSetting() throws {
        let key = try R.key("owner-a/repo-a#1")
        var waiting = seen(key, at: R.at(-5))
        waiting.requests[key]?.wait()
        let review = ViewerOpinion(state: .approved, commit: R.head, submittedAt: R.at(-1))
        let pr = try R.pull(
            key.text, direct: false, requestedAt: R.at(-5), ci: .passed, viewerReviews: [review])
        func notices(
            _ config: ReviewsConfig
        ) -> (state: ToReviewState?, due: [PRKey], waits: Bool?) {
            var state = waiting
            let rows = R.toReview(R.answer(toReview: [pr]), state, config)
            let due = state.recordNotices(rows, arrived: [])
            return (rows.first?.toReviewState, due, state.requests[key]?.noticeWaitsForCI)
        }
        let on = notices(ReviewsConfig())
        #expect(on.state == .youApproved && on.due.isEmpty && on.waits == false)
        var off = ReviewsConfig()
        off.teamRequests = false
        let hidden = notices(off)
        #expect(hidden.state == nil && hidden.due.isEmpty && hidden.waits == true)
    }

    // A cut answer can miss an open request, so a waiting notice stays while the PR has no row,
    // and goes out when the PR shows again with CI that passes. A request that a day of full
    // answers leaves out loses its mark, and its notice with it.
    @Test func aWaitingNoticeStaysOverACutAnswer() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key, at: R.at(-5))
        state.requests[key]?.wait()
        var kept = state
        let cut = R.answer(cut: true)
        let none = kept.recordPoll(cut, now: R.now)
        #expect(kept.recordNotices(R.toReview(cut, kept), arrived: none).isEmpty)
        expectEqual(kept.requests[key]?.noticeWaitsForCI, true)
        let back = R.answer(toReview: [try R.pull(key.text, requestedAt: R.at(-5), ci: .passed)])
        let arrived = kept.recordPoll(back, now: R.at(2))
        expectEqual(kept.recordNotices(R.toReview(back, kept), arrived: arrived), [key])

        var gone = state
        gone.recordPoll(R.answer(), now: R.now)
        #expect(gone.requests[key] != nil)
        gone.recordPoll(R.answer(), now: R.at(24 * 60))
        #expect(gone.requests[key] == nil)
    }

    @Test func aCutAnswerKeepsTheMissingEntryAndItsPause() throws {
        let shown = try R.pull("owner-a/repo-a#1")
        let missing = try R.key("owner-a/repo-a#2")
        var state = seen(shown.key, baseline: true)
        state.requests[missing] = RequestMark(firstSeen: R.at(-60), baseline: true)
        state.pauses[missing] = R.at(30)
        state.hidden[missing] = R.at(-20)

        for answer in [
            R.answer(toReview: [shown], cut: true),
            R.answer(toReview: [shown], errors: ["Something went wrong."]),
        ] {
            var kept = state
            kept.recordPoll(answer, now: R.now)
            #expect(kept.requests[missing] != nil)
            #expect(kept.pauses[missing] == R.at(30) && kept.hidden[missing] == R.at(-20))
        }

        // A full answer with no errors that says you've reviewed the PR drops the entry, the pause
        // and the remove, so the request is new when it comes back.
        var gone = state
        var answer = R.answer(toReview: [shown])
        answer.reviewed = [reviewed(missing, at: R.at(-1))]
        gone.recordPoll(answer, now: R.now)
        #expect(gone.requests[missing] == nil && gone.pauses.isEmpty && gone.hidden.isEmpty)
        let back = try R.pull(missing.text, requestedAt: R.at(-60))
        expectEqual(gone.recordPoll(R.answer(toReview: [shown, back]), now: R.at(5)), [missing])
    }

    // GitHub's search can leave out an open request, and gh can be on another account for a
    // moment. A full answer without the request and without a reason keeps everything for a day,
    // and the request isn't new when it's back. A review from before the request is no reason.
    @Test func aRequestLeftOutWithNoReasonStaysForADay() throws {
        let pull = try R.pull("owner-a/repo-a#1", requestedAt: R.at(-60))
        var state = seen(pull.key)
        state.pauses[pull.key] = R.at(3 * 24 * 60)
        state.hidden[pull.key] = R.at(-20)
        let kept = state
        var other = R.answer()
        other.viewer = "user-z"
        other.reviewed = [reviewed(pull.key, at: R.at(-90))]
        state.recordPoll(other, now: R.now)
        state.recordPoll(other, now: R.at(24 * 60 - 1))
        #expect(state.pauses == kept.pauses && state.hidden == kept.hidden)
        var back = state
        #expect(back.recordPoll(R.answer(toReview: [pull]), now: R.at(24 * 60)).isEmpty)
        expectEqual(back.requests, kept.requests)

        state.recordPoll(other, now: R.at(24 * 60))
        #expect(state.requests.isEmpty && state.pauses.isEmpty && state.hidden.isEmpty)

        var closed = R.answer()
        closed.closed = [reviewed(pull.key, at: R.at(-90))]
        var over = kept
        over.recordPoll(closed, now: R.now)
        #expect(over.requests.isEmpty)
    }

    private func reviewed(_ key: PRKey, at time: Date) -> ReviewedPR {
        ReviewedPR(
            key: key, title: "Fix the parser", author: "user-a", updatedAt: time,
            yours: YourReview(verdict: .approve, at: time), since: .none)
    }

    @Test func aRemovedRowComesBackOnANewRequest() throws {
        var state = R.turnedOn()
        let approved = try R.pull("owner-a/repo-a#1", requestedAt: R.at(-60), decision: .approved)
        state.recordPoll(R.answer(toReview: [approved]), now: R.now)
        let row = try #require(R.toReview(R.answer(toReview: [approved]), state).first)
        #expect(row.isRemovable)

        state.hide(approved, now: R.now)
        expectEqual(state.hidden[approved.key], R.now)
        #expect(R.toReview(R.answer(toReview: [approved]), state).isEmpty)
        // The same request at the next poll stays hidden.
        state.recordPoll(R.answer(toReview: [approved]), now: R.at(5))
        #expect(R.toReview(R.answer(toReview: [approved]), state).isEmpty)

        // A new request for the review shows the PR again.
        let again = try R.pull(approved.key.text, requestedAt: R.at(8), decision: .approved)
        state.recordPoll(R.answer(toReview: [again]), now: R.at(10))
        #expect(state.hidden.isEmpty)
        expectEqual(R.toReview(R.answer(toReview: [again]), state).map(\.id), [again.key])

        // With a request time after the clock, the remove keeps the later time, so the same
        // request never shows the PR again.
        let ahead = try R.pull("owner-a/repo-a#3", requestedAt: R.at(4), decision: .approved)
        state.hide(ahead, now: R.now)
        expectEqual(state.hidden[ahead.key], R.at(4))
    }

    @Test func onlyAnApprovedByOthersRowIsRemovable() throws {
        let key = try R.key("owner-a/repo-a#1")
        let rows = R.toReview(
            R.answer(toReview: [
                try R.pull(key.text, decision: .approved),
                try R.pull("owner-a/repo-a#2"),
            ]), seen(key))
        expectEqual(rows.map(\.isRemovable), [false, true])
    }

    // The Approve button: a row that suggests Approve or a Review ready one whose mark lets the
    // user approve, for the head commit, with no approval of the user on it. Failing CI gives none,
    // and running CI gives one that waits. The Review panel: a Review ready row with Claude's
    // Comment or Request changes draft. An approval that GitHub confirmed in Bifrost shows You
    // approved before a poll shows it, so the row never offers Approve again. Only the approved
    // head counts.
    @Test func anApprovalConfirmedHereShowsYouApprovedBeforeAPoll() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        state.prs[key, default: PRState()].recommendation = RecommendationMark(
            value: .approve, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-5))
        let pr = try R.pull(key.text, checks: .passed)
        func row(_ here: [PRKey: ConfirmedReview]) -> ReviewRow? {
            ReviewRows.toReview(
                R.answer(toReview: [pr]), state, ReviewsConfig(), reviewedHere: here, now: R.now
            ).first
        }
        #expect(row([:])?.toReviewState == .reviewed && row([:])?.approve == .ready)
        let approved = row([key: ConfirmedReview(.approve, head: pr.headSHA)])
        #expect(approved?.toReviewState == .youApproved && approved?.approve == nil)
        let older = ConfirmedReview(.approve, head: String(repeating: "b", count: 40))
        expectEqual(row([key: older])?.toReviewState, .reviewed)
    }

    // A review of the user that GitHub confirmed in Bifrost shows its state before a poll shows
    // it: You requested changes or You commented, also while the answer still has a pending review.
    // The row then offers neither the review nor Approve. Only the reviewed head counts.
    @Test func aSendConfirmedHereShowsItsStateBeforeAPoll() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        state.prs[key, default: PRState()].recommendation = RecommendationMark(
            value: .requestChanges, why: "", headSHA: try R.commit("a"),
            reviewID: try R.node("PRR_c"), at: R.at(-5))
        let pr = try R.pull(key.text, pending: "PRR_c")
        func row(_ here: ConfirmedReview?) -> ReviewRow? {
            ReviewRows.toReview(
                R.answer(toReview: [pr]), state, ReviewsConfig(),
                reviewedHere: here.map { [key: $0] } ?? [:], now: R.now
            ).first
        }
        #expect(row(nil)?.toReviewState == .draftReady && row(nil)?.draft == .requestChanges)
        let changes = try #require(row(ConfirmedReview(.requestChanges, head: pr.headSHA)))
        expectEqual(changes.toReviewState, .youRequestedChanges)
        #expect(changes.draft == nil && changes.approve == nil && changes.dot == nil)
        #expect(changes.status.text == "You requested changes" && changes.status.tone == .red)
        let comment = try #require(row(ConfirmedReview(.comment, head: pr.headSHA)))
        #expect(comment.toReviewState == .youCommented && comment.draft == nil)
        #expect(comment.status.text == "You commented" && comment.status.tone == .amber)
        let older = ConfirmedReview(.requestChanges, head: String(repeating: "b", count: 40))
        expectEqual(row(older)?.toReviewState, .draftReady)
    }

    // The newest opinion of the user on the head gives the state: an approval, or a change
    // request. With no opinion on the head, a comment on the head gives You commented. A comment
    // does not change an opinion. A new request on the same commit stays new, as for an approval.
    @Test func theReviewOfTheUserOnTheHeadShowsItsState() throws {
        let key = try R.key("owner-a/repo-a#1")
        let other = String(repeating: "b", count: 40)
        func opinion(_ state: ReviewState, on commit: String = R.head, at minutes: Double)
            -> ViewerOpinion
        {
            ViewerOpinion(state: state, commit: commit, submittedAt: R.at(minutes))
        }
        let waiting = seen(key, baseline: true)
        func stateWith(_ opinions: [ViewerOpinion]) throws -> ToReviewState? {
            stateOf(try R.pull(key.text, viewerReviews: opinions), waiting)
        }
        let changes = opinion(.changesRequested, at: -5)
        let comment = opinion(.commented, at: -2)
        try expectEqual(stateWith([changes]), .youRequestedChanges)
        try expectEqual(stateWith([comment]), .youCommented)
        try expectEqual(stateWith([changes, comment]), .youRequestedChanges)
        try expectEqual(stateWith([opinion(.approved, at: -5), comment]), .youApproved)
        // An opinion of an older commit, or a dismissal, leaves the comment on the head.
        try expectEqual(stateWith([opinion(.changesRequested, on: other, at: -9)]), .waitingForYou)
        try expectEqual(
            stateWith([opinion(.changesRequested, on: other, at: -9), comment]),
            .youCommented)
        try expectEqual(stateWith([opinion(.dismissed, at: -1)]), .waitingForYou)
        try expectEqual(stateWith([opinion(.commented, on: other, at: -1)]), .waitingForYou)
        // A new request on the same commit stays new, so it flashes as before.
        expectEqual(stateOf(try R.pull(key.text, viewerReviews: [changes]), seen(key)), .newRequest)
        expectEqual(stateOf(try R.pull(key.text, viewerReviews: [comment]), seen(key)), .newRequest)
        #expect(ToReviewRules.reviewOnHead([changes], head: "") == nil)
        // The row offers no Approve and no draft.
        let answer = R.answer(toReview: [try R.pull(key.text, viewerReviews: [changes])])
        let row = try #require(R.toReview(answer, waiting).first)
        #expect(row.approve == nil && row.draft == nil)
    }

    @Test func theApproveButtonAndTheReviewPanelFollowTheMark() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        func row(_ pr: PullRequest) -> ReviewRow? {
            R.toReview(R.answer(toReview: [pr]), state).first
        }
        state.prs[key, default: PRState()].recommendation = RecommendationMark(
            value: .approve, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-5))
        let plain = try R.pull(key.text, checks: .passed)
        #expect(row(plain)?.approve == .ready && row(plain)?.draft == nil)
        expectEqual(row(try R.pull(key.text, ci: .running))?.approve, .waitsForCI)
        // Only a pass of the head gives a button that acts, and the others say why it's off.
        let still = HeadCheck(name: "e2e", outcome: .running, source: .status)
        let offers: [(HeadChecks, ApproveOffer?)] = [
            (.passed, .ready),
            (HeadChecks(rollup: .passed, checks: [still], onHead: true), .waitsForCI),
            (HeadChecks(rollup: .running, onHead: true), .waitsForCI),
            (HeadChecks(rollup: .failing, onHead: true), nil),
            (HeadChecks(rollup: .absent, onHead: true), .noChecks),
            (HeadChecks(rollup: .unread, onHead: true), .checksUnread),
            (HeadChecks(rollup: .passed, onHead: false), .checksUnread),
        ]
        for (index, (checks, offer)) in offers.enumerated() {
            expectEqual(row(try R.pull(key.text, checks: checks))?.approve, offer, "\(index)")
        }
        // The test merge decides on the row as it does at the click.
        let merges: [(TestMerge, ApproveOffer?)] = [
            (.none, .ready), (.made(.absent), .ready), (.made(.passed), .ready),
            (.made(.failing), nil), (.made(.running), .waitsForCI), (.beingMade, .waitsForMerge),
            (.unread, .checksUnread),
        ]
        for (merge, offer) in merges {
            var checks = HeadChecks.passed
            checks.testMerge = merge
            let shown = row(try R.pull(key.text, checks: checks))?.approve
            expectEqual(shown, offer, "\(merge)")
            if let shown { expectEqual(shown.refusal, ApproveGuard.refusal(of: checks)) }
        }
        #expect(row(try R.pull(key.text, ci: .failing))?.approve == nil)
        let approval = ViewerOpinion(state: .approved, commit: R.head, submittedAt: R.at(-1))
        #expect(row(try R.pull(key.text, viewerReviews: [approval]))?.approve == nil)
        // A mark of an older commit has no Approve.
        state.prs[key]?.recommendation?.headSHA = try R.commit("b")
        #expect(row(plain)?.approve == nil)
        // Claude's old Approve draft: Approve opens it in the Review panel.
        state.prs[key]?.recommendation = RecommendationMark(
            value: .approve, why: "", headSHA: try R.commit("a"), reviewID: try R.node("PRR_c"),
            at: R.at(-5))
        let pending = try R.pull(key.text, pending: "PRR_c", checks: .passed)
        #expect(row(pending)?.approve == .ready && row(pending)?.draft == nil)
        // Claude's Request changes or Comment draft: the Review panel, and no Approve.
        state.prs[key]?.recommendation?.value = .requestChanges
        #expect(row(pending)?.approve == nil && row(pending)?.draft == .requestChanges)
        state.prs[key]?.recommendation?.value = .comment
        expectEqual(row(pending)?.draft, .comment)
        // The user's own pending review shows no mark of Claude, so neither.
        let own = try R.pull(key.text, pending: "PRR_mine", checks: .passed)
        #expect(row(own)?.approve == nil && row(own)?.draft == nil)
        // A result on this Mac has no Approve beside it, as no review can go while it's there.
        state.prs[key]?.recommendation = try findingsMark([.nit])
        #expect(row(own)?.approve == nil && row(own)?.findingsPanel == true)
        // A draft that the user deleted in an older Bifrost offers Approve.
        state.prs[key]?.recommendation = RecommendationMark(
            value: .comment, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-5),
            deleted: true)
        #expect(row(plain)?.approve == .ready && row(plain)?.draft == nil)
    }

    // Checks that began before the PR got its target show in the tip of the row and go to the
    // button and the dialog. They stop nothing.
    @Test func checksOfAnOlderTargetAreNamedAndStopNothing() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        state.prs[key, default: PRState()].recommendation = RecommendationMark(
            value: .approve, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-5))
        var checks = HeadChecks.passed
        checks.checks = [
            HeadCheck(name: "lint", outcome: .passed, source: .status, began: R.at(-9))
        ]
        checks.targetChanged = R.at(-5)
        let answer = R.answer(toReview: [try R.pull(key.text, base: "main", checks: checks)])
        let row = try #require(R.toReview(answer, state).first)
        let note =
            "The only check started before the target changed to main. It may not have tested "
            + "these changes against it."
        #expect(row.checksNote == note && row.status.tip?.hasSuffix(note) == true)
        expectEqual(row.approve, .ready)
    }

    // Approve opens the Review panel first only for a finding above a nit (Claude's findings), for
    // a text for the author or for Claude's old Approve draft. Nothing, only nits and a mark of a
    // deleted draft approve at once. The row has the check only while it offers Approve.
    @Test func approveOpensThePanelOnlyForAFindingAboveANitOrAText() throws {
        var withText = try findingsMark([.nit])
        withText.approvesWithText = true
        var both = try findingsMark([.minor])
        both.approvesWithText = true
        let table: [(RecommendationMark, ApproveCheck?)] = [
            (try findingsMark([]), nil),
            (try findingsMark([.nit, .nit]), nil),
            (try findingsMark([.minor]), .findings),
            (try findingsMark([.bug, .nit]), .findings), (withText, .summary), (both, .findings),
            (try findingsMark([.minor], value: .comment, deleted: true), nil),
            (try findingsMark([], review: "PRR_c"), .draft),
            (try findingsMark([], value: .comment, review: "PRR_c"), nil),
        ]
        for (index, (mark, check)) in table.enumerated() {
            expectEqual(ToReviewRules.approveCheck(mark), check, "row \(index)")
        }
        #expect(ToReviewRules.approveCheck(nil) == nil)
        // On the row.
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        func row(_ pr: PullRequest) -> ReviewRow? {
            R.toReview(R.answer(toReview: [pr]), state).first
        }
        state.prs[key, default: PRState()].recommendation = try findingsMark([.minor])
        let plain = try R.pull(key.text, checks: .passed)
        #expect(row(plain)?.approve == .ready && row(plain)?.approveCheck == .findings)
        expectEqual(row(try R.pull(key.text, ci: .running))?.approveCheck, .findings)
        let failing = row(try R.pull(key.text, ci: .failing))
        #expect(failing?.approve == nil && failing?.approveCheck == nil)
        state.prs[key]?.recommendation = try findingsMark([.nit, .nit])
        #expect(row(plain)?.approve == .ready && row(plain)?.approveCheck == nil)
        // Claude's Comment draft offers no Approve, so no check.
        state.prs[key]?.recommendation = try findingsMark([], value: .comment, review: "PRR_c")
        let comment = row(try R.pull(key.text, pending: "PRR_c"))
        #expect(comment?.approve == nil && comment?.approveCheck == nil)
        #expect(comment?.draft == .comment && comment?.offersDraft == true)
    }

    // A Comment or Request changes result is on this Mac, so its row opens the findings form and
    // counts the findings. It has no Approve button: that's in the form, beside what it found.
    @Test(arguments: [
        (Recommendation.comment, DraftEvent.comment, "Huginn suggests: Comment."),
        (.requestChanges, .requestChanges, "Huginn suggests: Request changes."),
    ])
    func aLocalResultOpensTheFindingsForm(
        _ value: Recommendation, _ event: DraftEvent, _ tip: String
    ) throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        func row(_ pr: PullRequest) throws -> ReviewRow {
            try #require(R.toReview(R.answer(toReview: [pr]), state).first)
        }
        state.prs[key, default: PRState()].recommendation =
            try findingsMark([.bug, .nit], value: value)
        let plain = try R.pull(key.text, checks: .passed)
        let shown = try row(plain)
        #expect(shown.toReviewState == .draftReady && shown.draft == event)
        #expect(shown.findingsPanel && !shown.offersDraft && !shown.pendingOnGitHub)
        #expect(shown.approve == nil && shown.reviewable)
        expectEqual(shown.notes, ["1 bug and 1 nit"])
        expectEqual(shown.status.tip?.hasPrefix(tip), true)
        // With no findings, only the summary is there.
        state.prs[key]?.recommendation = try findingsMark([], value: value)
        try expectEqual(row(plain).notes, ["Huginn drafted a summary."])
        #expect(try row(plain).findingsPanel)
        // After a push, or when the next round fails, the form is still in reach.
        state.prs[key]?.recommendation = try findingsMark([.bug], value: value, head: "b")
        let moved = try row(plain)
        #expect(moved.toReviewState == .newCommits && moved.findingsPanel && moved.draft == nil)
        state.prs[key]?.lastError = "Claude didn't finish the review."
        let failed = try row(plain)
        expectEqual(failed.toReviewState, .failed("Claude didn't finish the review."))
        #expect(failed.findingsPanel && failed.draft == nil)
    }

    // A pending review on GitHub, the user's own or one an older Bifrost made, shows on the row
    // whatever the row says, and it stops neither a new round nor the way to a result on this Mac.
    @Test func aPendingReviewOnGitHubShowsOnTheRow() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        func row() throws -> ReviewRow {
            let pr = try R.pull(key.text, pending: "PRR_mine", checks: .passed)
            return try #require(R.toReview(R.answer(toReview: [pr]), state).first)
        }
        var shown = try row()
        #expect(shown.toReviewState == .draftReady && shown.pendingOnGitHub && shown.reviewable)
        #expect(shown.notes.last == "Pending review on GitHub" && shown.draft == nil)
        #expect(shown.approve == nil && !shown.offersDraft && !shown.findingsPanel)
        // A result on this Mac shows beside it.
        state.prs[key, default: PRState()].recommendation =
            try findingsMark([.bug], value: .requestChanges)
        shown = try row()
        expectEqual(shown.notes, ["1 bug", "Pending review on GitHub"])
        #expect(shown.findingsPanel && shown.draft == .requestChanges && !shown.offersDraft)
        state.prs[key]?.recommendation = try findingsMark([.minor])
        shown = try row()
        #expect(shown.toReviewState == .reviewed && shown.pendingOnGitHub)
        #expect(shown.approve == nil && shown.findingsPanel)
        state.prs[key]?.recommendation = try findingsMark([.minor], head: "b")
        shown = try row()
        #expect(shown.toReviewState == .newCommits && shown.pendingOnGitHub)
    }

    // An Approve result opens the findings form when it has a note or a finding. An old mark has
    // neither. A result whose draft is on GitHub, or was deleted, has nothing on this Mac.
    @Test func theFindingsFormNeedsAResultOnThisMac() throws {
        for state in [ToReviewState.reviewed, .newCommits, .failed("No.")] {
            #expect(ToReviewRules.findingsPanel(state, try findingsMark([], note: "A note.")))
            #expect(ToReviewRules.findingsPanel(state, try findingsMark([.nit])))
            #expect(!ToReviewRules.findingsPanel(state, try findingsMark([])))
        }
        #expect(!ToReviewRules.findingsPanel(.reviewed, nil))
        #expect(!ToReviewRules.findingsPanel(.reviewing, try findingsMark([.bug])))
        #expect(!ToReviewRules.findingsPanel(.youCommented, try findingsMark([.bug])))
        let changes = try findingsMark([.bug], value: .requestChanges, review: "PRR_c")
        // On the row.
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        func row(_ pr: PullRequest) -> ReviewRow? {
            R.toReview(R.answer(toReview: [pr]), state).first
        }
        state.prs[key, default: PRState()].recommendation = try findingsMark([], note: "A note.")
        expectEqual(row(try R.pull(key.text))?.findingsPanel, true)
        state.prs[key]?.recommendation = try findingsMark([])
        expectEqual(row(try R.pull(key.text))?.findingsPanel, false)
        state.prs[key]?.recommendation = changes
        let draft = row(try R.pull(key.text, pending: "PRR_c"))
        #expect(draft?.toReviewState == .draftReady && draft?.findingsPanel == false)
        state.prs[key]?.recommendation = try findingsMark([.bug], value: .comment, deleted: true)
        let deleted = row(try R.pull(key.text))
        #expect(deleted?.toReviewState == .reviewed && deleted?.findingsPanel == false)
    }

    // Claude's draft on an older commit than the head: New commits, and the row opens the draft. A
    // failed round shows ahead of New commits with its reason, and still opens the draft. Without
    // the draft on GitHub, neither row offers it.
    @Test func aDraftOnAnOlderCommitCanBeOpened() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        func row(pending: String?) throws -> ReviewRow {
            let pr = try R.pull(key.text, pending: pending)
            return try #require(R.toReview(R.answer(toReview: [pr]), state).first)
        }
        for (value, event) in [
            (Recommendation.comment, DraftEvent.comment), (.requestChanges, .requestChanges),
        ] {
            state.prs[key, default: PRState()].recommendation = RecommendationMark(
                value: value, why: "", headSHA: try R.commit("b"), reviewID: try R.node("PRR_c"),
                at: R.at(-5))
            state.prs[key]?.lastError = nil
            let moved = try row(pending: "PRR_c")
            expectEqual(moved.toReviewState, .newCommits)
            #expect(moved.draft == event && moved.reviewable && moved.approve == nil)
            state.prs[key]?.lastError = "Claude didn't finish the review."
            let failed = try row(pending: "PRR_c")
            expectEqual(failed.toReviewState, .failed("Claude didn't finish the review."))
            #expect(failed.draft == event && failed.reviewable)
            #expect(try row(pending: nil).draft == nil)
            #expect(try row(pending: "PRR_other").draft == nil)
        }
    }

    // A round that failed says why, also while the user has a pending review, or a click on Review
    // would seem to do nothing.
    @Test func aFailedRoundShowsBesideAPendingReview() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key, baseline: true)
        expectEqual(stateOf(try R.pull(key.text, pending: "PRR_mine"), state), .draftReady)
        let reason = "Claude didn't finish the review."
        state.prs[key, default: PRState()].lastError = reason
        expectEqual(stateOf(try R.pull(key.text, pending: "PRR_mine"), state), .failed(reason))
        expectEqual(stateOf(try R.pull(key.text), state), .failed(reason))
    }

    // The second line of a row that suggests Approve counts Claude's findings, and the row knows
    // its nits.
    @Test func theLineCountsTheFindings() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        func row() throws -> ReviewRow {
            try #require(R.toReview(R.answer(toReview: [try R.pull(key.text)]), state).first)
        }
        let cases: [([FindingKind], String, Int)] = [
            ([], "No findings", 0),
            ([.nit, .nit], "2 nits", 2),
            ([.minor, .nit, .minor], "2 minor points and 1 nit", 1),
        ]
        for (kinds, line, nits) in cases {
            state.prs[key, default: PRState()].recommendation = try findingsMark(kinds)
            let shown = try row()
            expectEqual(shown.toReviewState, .reviewed)
            #expect(shown.notes == [line] && shown.nits == nits)
        }
    }

    // Claude's old Approve draft (from before the findings): Approve opens it in the draft form of
    // the Review panel, so the row offers the draft there, and its tip says so.
    @Test func anOldApproveDraftMakesApproveOpenTheDraft() throws {
        let key = try R.key("owner-a/repo-a#1")
        var state = seen(key)
        state.prs[key, default: PRState()].recommendation = RecommendationMark(
            value: .approve, why: "the change is small", headSHA: try R.commit("a"),
            reviewID: try R.node("PRR_c"), at: R.at(-5))
        state.drafts = [
            DraftRecord(
                reviewID: try R.node("PRR_c"), pr: key, path: "", line: 0, body: "Fine.",
                at: R.at(-5))
        ]
        let answer = R.answer(
            toReview: [try R.pull(key.text, pending: "PRR_c", checks: .passed)])
        let row = try #require(R.toReview(answer, state).first)
        expectEqual(row.toReviewState, .draftReady)
        #expect(row.approve == .ready && row.approveCheck == .draft)
        #expect(row.draft == nil && row.offersDraft && !row.findingsPanel && row.nits == 0)
        expectEqual(row.notes, ["Huginn drafted a summary.", "Pending review on GitHub"])
        expectEqual(
            row.status.tip,
            "Huginn suggests: Approve - the change is small. Click Approve to check "
                + "Huginn's draft.")
    }

    @Test func eachStateFollowsItsRule() throws {
        let key = try R.key("owner-a/repo-a#1")
        let pr = try R.pull(key.text)
        let fresh = seen(key)
        expectEqual(stateOf(pr, fresh), .newRequest)
        expectEqual(stateOf(pr, seen(key, baseline: true)), .waitingForYou)
        // The user acted on the request (a Review click or a round) after its first sight.
        var acted = fresh
        acted.prs[key, default: PRState()].actedAt = R.at(-50)
        expectEqual(stateOf(pr, acted), .waitingForYou)

        var reviewing = fresh
        reviewing.prs[key, default: PRState()].round = ActiveRound(
            phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
        expectEqual(stateOf(pr, reviewing), .reviewing)
        var queued = fresh
        queued.queue = [QueueEntry(pr: key, kind: .review, at: R.at(-5))]
        expectEqual(stateOf(pr, queued), .queued)

        expectEqual(stateOf(try R.pull(key.text, pending: "PRR_p1"), fresh), .draftReady)

        // An Approve with nothing to say leaves a mark with no draft for the head commit.
        var looksGood = fresh
        looksGood.prs[key, default: PRState()].recommendation = RecommendationMark(
            value: .approve, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-5))
        expectEqual(stateOf(pr, looksGood), .reviewed)
        // The same mark on an older commit than the head shows New commits.
        looksGood.prs[key]?.recommendation?.headSHA = try R.commit("b")
        expectEqual(stateOf(pr, looksGood), .newCommits)

        var failed = fresh
        failed.prs[key, default: PRState()].lastError = "Claude didn't finish the review."
        expectEqual(stateOf(pr, failed), .failed("Claude didn't finish the review."))

        var paused = fresh
        paused.pauses[key] = R.at(30)
        expectEqual(stateOf(pr, paused), .paused(until: R.at(30)))
        paused.pauses[key] = R.now
        expectEqual(stateOf(pr, paused), .newRequest)

        expectEqual(stateOf(try R.pull(key.text, decision: .approved), fresh), .approvedByOthers)
        expectEqual(stateOf(try R.pull(key.text, direct: false), fresh), .teamRequest)
    }

    @Test func anApprovalOfTheHeadByTheUserShowsYouApproved() throws {
        let key = try R.key("owner-a/repo-a#1")
        let approval = ViewerOpinion(state: .approved, commit: R.head, submittedAt: R.at(-2))
        let older = ViewerOpinion(
            state: .approved, commit: String(repeating: "b", count: 40), submittedAt: R.at(-2))
        let dismissed = ViewerOpinion(state: .dismissed, commit: R.head, submittedAt: R.at(-1))
        let approved = try R.pull(key.text, viewerReviews: [approval])
        expectEqual(stateOf(approved, seen(key, baseline: true)), .youApproved)
        // A new request on the same commit stays new, so it flashes as before.
        expectEqual(stateOf(approved, seen(key)), .newRequest)
        let waiting = seen(key, baseline: true)
        expectEqual(stateOf(try R.pull(key.text, viewerReviews: [older]), waiting), .waitingForYou)
        expectEqual(
            stateOf(try R.pull(key.text, viewerReviews: [approval, dismissed]), waiting),
            .waitingForYou)
        #expect(ToReviewRules.approvedOnHead([approval], head: R.head))
        #expect(!ToReviewRules.approvedOnHead([approval], head: ""))
    }

    // The ignore list hides a PR in both lists, one by its repository and one by its owner.
    @Test func anIgnoredRepoShowsNoRow() throws {
        var state = R.turnedOn()
        let toReview = [
            try R.pull("Owner-A/Repo-A#1"), try R.pull("owner-a/repo-b#2"),
            try R.pull("owner-b/repo-d#3"),
        ]
        let mine = [try R.pull("owner-b/Repo-C#4"), try R.pull("owner-c/repo-d#5")]
        let answer = R.answer(toReview: toReview, mine: mine)
        state.recordPoll(answer, now: R.now)
        var config = ReviewsConfig()
        config.ignore = try ["owner-a/*", "OWNER-B/repo-c"].map { try #require(IgnoreEntry($0)) }
        try expectEqual(R.toReview(answer, state, config).map(\.id), [R.key("owner-b/repo-d#3")])
        try expectEqual(R.mine(answer, state, config).map(\.id), [R.key("owner-c/repo-d#5")])
    }

    @Test func teamRequestsOffHidesATeamRowButKeepsItsSession() throws {
        let key = try R.key("owner-a/repo-a#1")
        var off = ReviewsConfig()
        off.teamRequests = false
        let team = try R.pull(key.text, direct: false)
        var paused = seen(key)
        paused.pauses[key] = R.at(30)
        #expect(stateOf(team, paused, off) == nil)
        expectEqual(stateOf(try R.pull(key.text), paused, off), .paused(until: R.at(30)))
        var reviewing = seen(key)
        reviewing.prs[key, default: PRState()].round = ActiveRound(
            phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
        expectEqual(stateOf(team, reviewing, off), .reviewing)
    }

    @Test func theTeamTagShowsInEachState() throws {
        let key = try R.key("owner-a/repo-a#1")
        var paused = seen(key)
        paused.pauses[key] = R.at(30)
        let row = try #require(
            R.toReview(R.answer(toReview: [try R.pull(key.text, direct: false)]), paused).first)
        expectEqual(row.toReviewState, .paused(until: R.at(30)))
        expectEqual(row.tag, RowLabel(text: "team", tone: .dim, tip: nil))
        let direct = try #require(
            R.toReview(R.answer(toReview: [try R.pull(key.text)]), paused).first)
        #expect(direct.tag == nil)
    }

    // A queued review of a repository whose clone needs the trust of the user waits for it. A
    // clone that runs, and another repository, keep the row queued.
    @Test func aQueuedReviewOfAnUntrustedRepositoryNeedsTrust() throws {
        let key = try R.key("owner-a/repo-a#1")
        let pr = try R.pull(key.text)
        let other = try #require(RepoName("owner-a/repo-b"))
        var state = seen(key)
        state.queue = [QueueEntry(pr: key, kind: .review, at: R.at(-5))]
        let stateWith = { (clones: CloneStates) in
            R.toReview(R.answer(toReview: [pr]), state, clones: clones).first?.toReviewState
        }
        expectEqual(stateWith(CloneStates(needsTrust: [key.repo])), .trustNeeded)
        expectEqual(stateWith(CloneStates(cloning: [key.repo])), .queued)
        expectEqual(stateWith(CloneStates(needsTrust: [other])), .queued)
        let row = try #require(
            R.toReview(
                R.answer(toReview: [pr]), state, clones: CloneStates(needsTrust: [key.repo])
            ).first)
        expectEqual(
            row.status,
            RowLabel(text: "Requires trust", tone: .plain, tip: RowText.trustTip))
        // A running round wins.
        state.prs[key, default: PRState()].round = ActiveRound(
            phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
        expectEqual(stateWith(CloneStates(needsTrust: [key.repo])), .reviewing)
    }

    @Test func theTabOrderIsTheGroupThenTheOldestRequest() throws {
        let keys = try (0...13).map { try R.key("owner-a/repo-a#\($0 + 1)") }
        let untrusted = try R.key("owner-a/repo-b#15")
        let (changed, commented) = (try R.key("owner-a/repo-c#16"), try R.key("owner-a/repo-c#17"))
        var state = R.turnedOn()
        for key in keys { state.requests[key] = RequestMark(firstSeen: R.at(-60), baseline: false) }
        for index in [3, 4, 12] { state.requests[keys[index]]?.baseline = true }
        for key in [changed, commented] {
            state.requests[key] = RequestMark(firstSeen: R.at(-60), baseline: true)
        }
        state.pauses[keys[5]] = R.at(50)
        state.pauses[keys[6]] = R.at(20)
        state.requests[untrusted] = RequestMark(firstSeen: R.at(-60), baseline: false)
        state.queue = [
            QueueEntry(pr: keys[7], kind: .review, at: R.at(-1)),
            QueueEntry(pr: untrusted, kind: .review, at: R.at(-2)),
        ]
        state.prs[keys[10], default: PRState()].recommendation = RecommendationMark(
            value: .approve, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-5))
        state.prs[keys[11], default: PRState()].lastError = "The review failed."
        state.prs[keys[13], default: PRState()].round = ActiveRound(
            phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
        let approval = ViewerOpinion(state: .approved, commit: R.head, submittedAt: R.at(-2))
        let changes = ViewerOpinion(
            state: .changesRequested, commit: R.head, submittedAt: R.at(-2))
        let comment = ViewerOpinion(state: .commented, commit: R.head, submittedAt: R.at(-2))
        let answer = R.answer(toReview: [
            try R.pull(commented.text, requestedAt: R.at(-400), viewerReviews: [comment]),
            try R.pull(changed.text, requestedAt: R.at(-400), viewerReviews: [changes]),
            try R.pull(keys[0].text, direct: false, requestedAt: R.at(-200)),
            try R.pull(keys[1].text, requestedAt: R.at(-10)),
            try R.pull(keys[2].text, requestedAt: R.at(-20)),
            try R.pull(keys[3].text, requestedAt: R.at(-30)),
            try R.pull(keys[4].text, requestedAt: R.at(-90)),
            // The first pause to end comes first, also when its request is newer.
            try R.pull(keys[5].text, requestedAt: R.at(-90)),
            try R.pull(keys[6].text, requestedAt: R.at(-10)),
            try R.pull(keys[7].text, requestedAt: R.at(-10)),
            try R.pull(keys[8].text, requestedAt: R.at(-300), decision: .approved),
            try R.pull(keys[9].text, requestedAt: R.at(-1), pending: "PRR_p1"),
            try R.pull(keys[10].text, requestedAt: R.at(-1)),
            try R.pull(keys[11].text, requestedAt: R.at(-1)),
            try R.pull(keys[12].text, requestedAt: R.at(-1), viewerReviews: [approval]),
            try R.pull(keys[13].text, requestedAt: R.at(-1)),
            try R.pull(untrusted.text, requestedAt: R.at(-1)),
        ])
        let rows = R.toReview(
            answer, state, clones: CloneStates(needsTrust: [untrusted.repo]))
        // Each group of the tab has a row, in the order of the groups.
        var order = [2, 1, 9, 10, 11, 4, 3].map { keys[$0] } + [untrusted]
        order += [13, 7, 6, 5, 12].map { keys[$0] } + [changed, commented]
        order += [8, 0].map { keys[$0] }
        expectEqual(rows.map(\.id), order)
        expectEqual(
            rows.map(\.toReviewState),
            [
                .newRequest, .newRequest, .draftReady, .reviewed, .failed("The review failed."),
                .waitingForYou, .waitingForYou, .trustNeeded, .reviewing, .queued,
                .paused(until: R.at(20)),
                .paused(until: R.at(50)), .youApproved, .youRequestedChanges, .youCommented,
                .approvedByOthers, .teamRequest,
            ])
    }

    // One PR with the input of each rule from the top rule down. The row has the state of the
    // top rule, so each rule wins over each rule below it.
    @Test(arguments: [StateRule?](StateRule.allCases) + [nil])
    func theFirstRuleThatHoldsWins(_ top: StateRule?) throws {
        let (pr, state) = try stacked(from: top)
        expectEqual(stateOf(pr, state), (top?.state ?? .newRequest))
    }

    // With Show team requests off, the team filter is below the sessions and above every other
    // rule.
    @Test(arguments: [StateRule.queue, .pending])
    func theTeamFilterIsBelowTheSessions(_ top: StateRule) throws {
        var off = ReviewsConfig()
        off.teamRequests = false
        let (pr, state) = try stacked(from: top)
        expectEqual(stateOf(pr, state, off), (top == .queue ? .queued : nil))
    }
}

// The rules of the For review state, in the order of ToReviewRules.state, each with the state that
// its input gives.
enum StateRule: Int, CaseIterable, Sendable {
    case round, queue, pending, approval, error, looksGood, pause, othersApproved, team, baseline

    var state: ToReviewState {
        switch self {
        case .round: .reviewing
        case .queue: .queued
        // With a pending review too, the reason of a failed round goes first.
        case .pending: .failed("The review failed.")
        case .approval: .youApproved
        case .error: .failed("The review failed.")
        case .looksGood: .reviewed
        case .pause: .paused(until: Rows.at(30))
        case .othersApproved: .approvedByOthers
        case .team: .teamRequest
        case .baseline: .waitingForYou
        }
    }
}

// The PR and the state with the input of each rule from top down. nil gives no input: a new
// request.
private func stacked(from top: StateRule?) throws -> (PullRequest, ReviewsState) {
    let level = top?.rawValue ?? StateRule.allCases.count
    let rules = Set(StateRule.allCases.filter { $0.rawValue >= level })
    let key = try R.key("owner-a/repo-a#1")
    var state = seen(key, baseline: rules.contains(.baseline))
    var prState = PRState()
    if rules.contains(.round) {
        prState.round = ActiveRound(
            phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
    }
    if rules.contains(.queue) { state.queue = [QueueEntry(pr: key, kind: .review, at: R.at(-5))] }
    if rules.contains(.error) { prState.lastError = "The review failed." }
    if rules.contains(.looksGood) {
        prState.recommendation = RecommendationMark(
            value: .approve, why: "", headSHA: try R.commit("a"), reviewID: nil, at: R.at(-5))
    }
    if rules.contains(.pause) { state.pauses[key] = R.at(30) }
    state.prs[key] = prState
    let approval = ViewerOpinion(state: .approved, commit: R.head, submittedAt: R.at(-2))
    let pr = try R.pull(
        key.text, direct: !rules.contains(.team),
        decision: rules.contains(.othersApproved) ? .approved : nil,
        pending: rules.contains(.pending) ? "PRR_p1" : nil,
        viewerReviews: rules.contains(.approval) ? [approval] : [])
    return (pr, state)
}
