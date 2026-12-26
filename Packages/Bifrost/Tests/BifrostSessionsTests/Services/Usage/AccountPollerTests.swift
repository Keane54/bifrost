// The poller of the account usage (docs/behaviour/usage.md, "The account values"). Safety: the
// token comes from a fake runner and goes to a fake fetcher, so no test runs security, reads the
// Keychain or reaches the network. Each token is fake, and the fakes record no token.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

private let fakeToken = "fake-access-token-for-tests"
private let now = Date(timeIntervalSince1970: 1_794_016_800)
private let nowMs = 1_794_016_800_000

private func keychainText(validFor seconds: Int = 3600) -> String {
    """
    {"claudeAiOauth":{"accessToken":"\(fakeToken)","refreshToken":"fake-refresh-token",\
    "expiresAt":\(nowMs + seconds * 1000)}}

    """
}

private let goodKeychain = ExecResult(.exited(0), stdout: keychainText())
private let noKeychain = ExecResult(.exited(44), stderr: "The item could not be found.")

private func answer(percent: Int) -> Data {
    Data(
        """
        {"five_hour":{"utilization":\(percent),"resets_at":"2026-11-07T05:00:00+00:00"},\
        "extra_usage":{"is_enabled":false}}
        """.utf8)
}

private func usage(percent: Int, after seconds: Int = 0) -> AccountUsage {
    AccountUsage(
        fetchedAt: nowMs + seconds * 1000,
        limits: RateLimits(
            fiveHour: RateWindow(usedPercent: Double(percent), resetsAt: utcMs(2026, 11, 7, 5))),
        extraUsage: false)
}

// An answer with this spend of extra usage credits.
private func spent(_ credits: Int) -> UsageResponse? {
    UsageResponse(
        status: 200,
        body: Data(
            """
            {"five_hour":{"utilization":37,"resets_at":"2026-11-07T05:00:00+00:00"},\
            "extra_usage":{"is_enabled":true,"used_credits":\(credits),"currency":"USD"}}
            """.utf8))
}

// What a session reported, for the choice between the two sources.
private let sessionUsage = UsageSnapshot(
    sessionId: "s", name: "api", updatedAt: nowMs,
    limits: RateLimits(fiveHour: RateWindow(usedPercent: 12, resetsAt: utcMs(2026, 11, 7, 5))))

private func ok(_ percent: Int) -> UsageResponse? {
    UsageResponse(status: 200, body: answer(percent: percent))
}

// A Keychain read that gives the result of now. With a gate, each read waits at it first.
private final class FakeKeychain: CommandRunner {
    private let result = Mutex(goodKeychain)
    private let reads = Mutex(0)
    let gate: TestGate?

    init(gate: TestGate? = nil) { self.gate = gate }

    var readCount: Int { reads.withLock { $0 } }

    func set(_ next: ExecResult) { result.withLock { $0 = next } }

    func run(_ command: Command) async -> ExecResult {
        reads.withLock { $0 += 1 }
        await gate?.pass()
        return result.withLock { $0 }
    }
}

// A fetcher that gives the answers in their order, then the last answer again. With a gate, each
// fetch waits at it first. It records no token: only whether the token was the one of the login.
private final class FakeFetcher: UsageFetcher {
    enum Call: Equatable {
        case fetch(loginToken: Bool, timeout: Duration)
    }

    private let answers: [UsageResponse?]
    private let recorded = Mutex<[Call]>([])
    let gate: TestGate?

    init(_ answers: [UsageResponse?], gate: TestGate? = nil) {
        self.answers = answers
        self.gate = gate
    }

    var calls: [Call] { recorded.withLock { $0 } }

    func fetch(token: String, timeout: Duration) async -> UsageResponse? {
        let index = recorded.withLock { calls in
            calls.append(.fetch(loginToken: token == fakeToken, timeout: timeout))
            return calls.count - 1
        }
        await gate?.pass()
        return answers[min(index, answers.count - 1)]
    }
}

// The poller of a test with its fakes and a manual clock. timeRuns: the time of day follows the
// clock, else it stands still.
@MainActor
private final class PollerFixture {
    let clock = ManualClock()
    let keychain: FakeKeychain
    let fetcher: FakeFetcher
    let log = Recorder<AccountUsageEvent>()
    let poller: AccountPoller

    init(
        _ answers: [UsageResponse?], keychainGate: TestGate? = nil, fetchGate: TestGate? = nil,
        health: HealthReporter = .none, timeRuns: Bool = false
    ) {
        let clock = clock
        keychain = FakeKeychain(gate: keychainGate)
        fetcher = FakeFetcher(answers, gate: fetchGate)
        poller = AccountPoller(
            runner: keychain, fetcher: fetcher, clock: clock,
            now: { timeRuns ? now + clock.now.offset / .seconds(1) : now }, log: log,
            health: health)
    }

    var fetches: Int { fetcher.calls.count }

    // The source that the HUD and the usage notification take now, next to a session's values.
    var source: UsageSource? {
        let time = nowMs + Int(clock.now.offset / .milliseconds(1))
        return UsageSource.pick(sessionUsage, now: time, poller.value)
    }

    // Start and wait for the end of the first poll.
    func start() async {
        poller.start()
        await poller.pollTask?.value
    }

    // Move the clock to the next timer and wait for the end of its poll.
    func nextPoll(after duration: Duration) async {
        let timer = poller.timerTask
        clock.advance(by: duration)
        await timer?.value
        await poller.pollTask?.value
    }

    // The time of the next timer since the start of the clock, when it waits.
    func nextTimer() async -> Duration? {
        await clock.waitForSleepers(exactly: 1)
        return clock.nextDeadline?.offset
    }
}

@MainActor
@Suite("account poller")
struct AccountPollerTests {
    @Test func theTimesAreFiveMinutesOneMinuteAndFifteenMinutes() {
        expectEqual(AccountPoller.interval, .seconds(300))
        expectEqual(AccountPoller.hudGap, .seconds(60))
        expectEqual(AccountPoller.rateLimitWait, .seconds(900))
        expectEqual(AccountPoller.requestTimeout, .seconds(10))
        expectEqual(AccountPoller.deadline, .seconds(145))
    }

    @Test func aStartPollsAtOnceAndSetsTheValues() async {
        let fixture = PollerFixture([ok(37)])
        #expect(fixture.poller.value == nil)
        #expect(fixture.poller.lastResult == nil)
        await fixture.start()
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .ok)
        expectEqual(fixture.fetcher.calls, [.fetch(loginToken: true, timeout: .seconds(10))])
        #expect(fixture.log.values.isEmpty)
    }

    @Test func theNextPollComesAfterFiveMinutesAndReadsTheTokenAgain() async {
        let fixture = PollerFixture([ok(37), ok(41)])
        await fixture.start()
        await expectEqual(fixture.nextTimer(), .seconds(300))
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.keychain.readCount, 2)
        expectEqual(fixture.fetches, 2)
        expectEqual(fixture.poller.value, usage(percent: 41))
        await expectEqual(fixture.nextTimer(), .seconds(600))
    }

    // Each poll tells the health log its result (lastResult). A stop tells it that the poll
    // stopped, so its failures in a row end. A second stop tells it nothing.
    @Test func eachPollTellsTheHealthLogItsResultAndAStopEndsTheStreak() async {
        let (health, events) = HealthReporter.make()
        let told = Recorder<HealthEvent>()
        let reader = Task { for await event in events { told.record(event) } }
        defer { reader.cancel() }
        // The events in their order, after a wait of at most 5 s for the count.
        func toldEvents(_ count: Int) async -> [HealthEvent] {
            await waitUntil { told.values.count >= count }
            return told.values
        }
        let fixture = PollerFixture([ok(37), nil], health: health)
        await fixture.start()
        await expectEqual(toldEvents(1), [.poll(.accountUsage, .ok)])
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.lastResult, .failed)
        fixture.keychain.set(noKeychain)
        await fixture.nextPoll(after: .seconds(300))
        fixture.poller.stop()
        fixture.poller.stop()
        fixture.keychain.set(goodKeychain)
        await fixture.start()
        fixture.poller.stop()
        await expectEqual(
            toldEvents(6),
            [
                .poll(.accountUsage, .ok), .poll(.accountUsage, .failed),
                .poll(.accountUsage, .noData), .stopped(.accountUsage),
                .poll(.accountUsage, .failed), .stopped(.accountUsage),
            ])
    }

    // Each good answer is compared with the one before. Failed polls keep the rise until it's more
    // than 15 minutes old, and then the end of a poll takes it away, so nothing needs a timer.
    @Test func aRiseOfTheSpendStaysThroughFailedPollsUntilItIsOld() async {
        let fixture = PollerFixture([spent(100), spent(150), nil], timeRuns: true)
        await fixture.start()
        expectEqual(fixture.poller.value?.credits?.used, 100)
        #expect(fixture.poller.value?.rise == nil)
        await fixture.nextPoll(after: .seconds(300))
        let rise = CreditsRise(from: nowMs, to: nowMs + 300_000, amount: 50)
        expectEqual(fixture.poller.value?.rise, rise)
        for _ in 0..<3 {
            await fixture.nextPoll(after: .seconds(300))
            expectEqual(fixture.poller.lastResult, .failed)
            expectEqual(fixture.poller.value?.rise, rise)
        }
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value?.rise == nil)
        expectEqual(fixture.poller.value?.credits?.used, 150)
    }

    // Three rate limits in a row leave 50 minutes between two answers. The spend of that time still
    // counts, or the fresh values would read as if nothing was spent.
    @Test func theSpendDuringRateLimitsCountsAtTheNextAnswer() async {
        let limited = UsageResponse(status: 429, body: nil)
        let fixture = PollerFixture(
            [spent(100), limited, limited, limited, spent(150)], timeRuns: true)
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        for _ in 0..<3 { await fixture.nextPoll(after: .seconds(900)) }
        expectEqual(
            fixture.poller.value?.rise,
            CreditsRise(from: nowMs, to: nowMs + 3_000_000, amount: 50))
    }

    // An expired login clears the values, as the next one can be of another account. So the next
    // answer is only a starting point, however much it says was spent.
    @Test func theFirstAnswerAfterAnExpiredLoginShowsNoRise() async {
        let expired = UsageResponse(status: 401, body: nil)
        let fixture = PollerFixture([spent(100), expired, spent(900)], timeRuns: true)
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value == nil)
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.value?.credits?.used, 900)
        #expect(fixture.poller.value?.rise == nil)
    }

    // No answer to the Keychain question keeps the values and stops the polls. No later poll could
    // take the rise away, so it goes at once.
    @Test func aStopOfThePollsTakesTheRiseAway() async {
        let fixture = PollerFixture([spent(100), spent(150)], timeRuns: true)
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value?.rise != nil)
        fixture.keychain.set(ExecResult(.timedOut))
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.problem, .notAllowed)
        expectEqual(fixture.poller.value?.credits?.used, 150)
        #expect(fixture.poller.value?.rise == nil)
    }

    // The status outlives the values after an expired login, and shows with its time. A no to the
    // Keychain question and a stop forget it, and so does an answer that doesn't say.
    @Test func theLastKnownStatusOutlivesTheValues() async {
        let expired = UsageResponse(status: 401, body: nil)
        let silent = UsageResponse(
            status: 200,
            body: Data(
                #"{"five_hour":{"utilization":3,"resets_at":"2026-11-07T05:00:00+00:00"}}"#.utf8))
        let fixture = PollerFixture(
            [spent(0), expired, nil, ok(37), silent, ok(37)], timeRuns: true)
        let on = ExtraUsageStatus(on: true, at: nowMs)
        #expect(fixture.poller.extraUsage == nil)
        await fixture.start()
        expectEqual(fixture.poller.extraUsage, on)
        for _ in 0..<2 {
            await fixture.nextPoll(after: .seconds(300))
            #expect(fixture.poller.value == nil)
            expectEqual(fixture.poller.extraUsage, on)
        }
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.extraUsage, ExtraUsageStatus(on: false, at: nowMs + 900_000))
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.extraUsage == nil)
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.extraUsage != nil)
        fixture.keychain.set(ExecResult(.exited(128)))
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.extraUsage == nil)
    }

    // A full limit brings the next poll forward to a minute later, one time in each period, and
    // the polls then go back to every 5 minutes.
    @Test func aFullLimitBringsOnePollForward() async {
        let fixture = PollerFixture([spent(100), spent(150)], timeRuns: true)
        let reset = nowMs + 3_600_000
        // Nothing is known about extra usage yet.
        fixture.poller.limitReached(resetsAt: reset)
        await fixture.start()
        await expectEqual(fixture.nextTimer(), .seconds(300))
        fixture.clock.advance(by: .seconds(100))
        for _ in 0..<3 { fixture.poller.limitReached(resetsAt: reset) }
        await expectEqual(fixture.nextTimer(), .seconds(160))
        await fixture.nextPoll(after: .seconds(60))
        expectEqual(fixture.fetches, 2)
        expectEqual(fixture.poller.value?.rise?.amount, 50)
        // The same period again, and a reset time that moved a little.
        fixture.poller.limitReached(resetsAt: reset + 60_000)
        await expectEqual(fixture.nextTimer(), .seconds(460))
        // The next period.
        fixture.poller.limitReached(resetsAt: reset + 18_000_000)
        await expectEqual(fixture.nextTimer(), .seconds(220))
    }

    // A limit that fills up while a poll runs gets its own poll a minute after it.
    @Test func aFullLimitDuringAPollWaitsForItsEnd() async {
        let fixture = PollerFixture([spent(100)])
        await fixture.start()
        fixture.clock.advance(by: .seconds(61))
        fixture.poller.hudOpened()
        fixture.poller.limitReached(resetsAt: nowMs + 3_600_000)
        await fixture.poller.pollTask?.value
        await expectEqual(fixture.nextTimer(), .seconds(121))
    }

    // The wait after a 429 comes first, and with extra usage off there's nothing to look for.
    @Test func aFullLimitNeverShortensTheWaitAfterARateLimit() async {
        let limited = UsageResponse(status: 429, body: nil)
        let fixture = PollerFixture([spent(100), limited], timeRuns: true)
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        fixture.poller.limitReached(resetsAt: nowMs + 3_600_000)
        await expectEqual(fixture.nextTimer(), .seconds(1200))
        let off = PollerFixture([ok(100)])
        await off.start()
        off.poller.limitReached(resetsAt: nowMs + 3_600_000)
        await expectEqual(off.nextTimer(), .seconds(300))
    }

    @Test func aSecondStartDoesNothing() async {
        let fixture = PollerFixture([ok(37)])
        await fixture.start()
        await fixture.start()
        expectEqual(fixture.fetches, 1)
    }

    @Test func noTokenGivesNoDataAndKeepsTheValues() async {
        let fixture = PollerFixture([ok(37)])
        await fixture.start()
        fixture.keychain.set(ExecResult(.exited(0), stdout: keychainText(validFor: 0)))
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.fetches, 1)
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .noData)
        expectEqual(fixture.log.values, [.noToken])
        // Claude Code renews an expired login, so there's nothing to tell the user.
        #expect(fixture.poller.problem == nil)
    }

    // The login can go away after good polls, when the user signs out of Claude Code. The polls go
    // on, so a new login works with no more than that.
    @Test func aMissingLoginIsAProblemUntilTheNextGoodPoll() async {
        let fixture = PollerFixture([ok(37), ok(41)])
        await fixture.start()
        fixture.keychain.set(noKeychain)
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.problem, .noLogin)
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .noData)
        expectEqual(fixture.log.values, [.noLogin])
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.problem, .noLogin)
        fixture.keychain.set(goodKeychain)
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.problem == nil)
        expectEqual(fixture.poller.value, usage(percent: 41))
        fixture.keychain.set(noKeychain)
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.problem, .noLogin)
        fixture.poller.stop()
        #expect(fixture.poller.problem == nil)
    }

    // A refusal says the same at the first question as after good reads, when the access was
    // taken away in Keychain Access and macOS asks again. The other test has the good reads first.
    @Test func aRefusalOfTheFirstReadIsAProblemToo() async {
        let fixture = PollerFixture([ok(37)])
        fixture.keychain.set(ExecResult(.exited(128)))
        await fixture.start()
        expectEqual(fixture.poller.problem, .notAllowed)
        #expect(fixture.poller.value == nil)
        expectEqual(fixture.fetches, 0)
        fixture.poller.stop()
        fixture.keychain.set(goodKeychain)
        await fixture.start()
        #expect(fixture.poller.problem == nil)
        expectEqual(fixture.poller.value, usage(percent: 37))
    }

    @Test func eachProblemSaysWhatHappenedAndWhatToDo() {
        expectEqual(
            AccountUsageProblem.notAllowed.message,
            "Bifrost didn't get permission to read your Claude Code login, so updates have "
                + "stopped until you turn this off and on again.")
        expectEqual(
            AccountUsageProblem.noLogin.message,
            "Bifrost can't find a Claude Code login, so there are no updates until you sign "
                + "in to Claude Code with your Claude plan.")
    }

    // A no after an hour of good polls, for example when the access was taken away in Keychain
    // Access and macOS asks again. The values of the last poll are 5 minutes old, but the HUD
    // shows the session values at once.
    @Test(arguments: [ExecEnd.exited(51), .exited(128)])
    func aDenialAfterGoodPollsShowsTheSessionValuesAtOnce(end: ExecEnd) async {
        let fixture = PollerFixture([ok(37)], timeRuns: true)
        fixture.keychain.set(ExecResult(.exited(0), stdout: keychainText(validFor: 7200)))
        await fixture.start()
        for _ in 1...12 { await fixture.nextPoll(after: .seconds(300)) }
        expectEqual(fixture.source, .account(usage(percent: 37, after: 3600)))
        fixture.keychain.set(ExecResult(end))
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value == nil)
        expectEqual(fixture.source, .session(sessionUsage))
        expectEqual(fixture.poller.problem, .notAllowed)
        expectEqual(fixture.keychain.readCount, 14)
        await fixture.clock.waitUntilNoSleepers()
    }

    // Nobody at the Mac isn't a no, so the values stay until they're too old, as after a failed
    // request. The polls stop all the same.
    @Test func aQuestionWithNoAnswerKeepsTheValuesUntilTheyAreTooOld() async {
        let fixture = PollerFixture([ok(37)], timeRuns: true)
        await fixture.start()
        fixture.keychain.set(ExecResult(.timedOut))
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.problem, .notAllowed)
        expectEqual(fixture.source, .account(usage(percent: 37)))
        await fixture.clock.waitUntilNoSleepers()
        fixture.clock.advance(by: .seconds(600))
        expectEqual(fixture.source, .account(usage(percent: 37)))
        fixture.clock.advance(by: .seconds(1))
        expectEqual(fixture.source, .session(sessionUsage))
        expectEqual(fixture.keychain.readCount, 2)
    }

    // A refused Keychain read, or a question that nobody answered, ends the polling, so macOS
    // doesn't ask again every 5 minutes or when the HUD opens. A stop and a start read again.
    @Test(arguments: [ExecEnd.exited(51), .exited(128), .timedOut])
    func aReadThatIsNotAllowedStopsTheReadsUntilTheNextStart(end: ExecEnd) async {
        let fixture = PollerFixture([ok(37), ok(41)])
        await fixture.start()
        #expect(fixture.poller.problem == nil)
        // Settings and the Setup dialog follow the problem.
        let changes = Recorder<Bool>()
        withObservationTracking {
            _ = fixture.poller.problem
        } onChange: {
            changes.record(true)
        }
        fixture.keychain.set(ExecResult(end))
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.lastResult, .noData)
        expectEqual(fixture.log.values, [end == .timedOut ? .unanswered : .denied])
        expectEqual(fixture.poller.problem, .notAllowed)
        #expect(!changes.values.isEmpty)
        await fixture.clock.waitUntilNoSleepers()
        fixture.clock.advance(by: .seconds(3600))
        fixture.poller.hudOpened()
        fixture.poller.start()
        #expect(fixture.poller.pollTask == nil)
        expectEqual(fixture.keychain.readCount, 2)
        expectEqual(fixture.poller.problem, .notAllowed)
        fixture.poller.stop()
        #expect(fixture.poller.problem == nil)
        #expect(fixture.poller.value == nil)
        fixture.keychain.set(goodKeychain)
        await fixture.start()
        expectEqual(fixture.keychain.readCount, 3)
        expectEqual(fixture.poller.value, usage(percent: 41))
        #expect(fixture.poller.problem == nil)
        await expectEqual(fixture.nextTimer(), .seconds(4200))
    }

    // The question of macOS can wait for two minutes. A token that ends meanwhile sends no
    // request.
    @Test func aTokenThatExpiresDuringTheQuestionSendsNoRequest() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fixture = PollerFixture([ok(37)], keychainGate: gate, timeRuns: true)
        fixture.keychain.set(ExecResult(.exited(0), stdout: keychainText(validFor: 120)))
        fixture.poller.start()
        let poll = fixture.poller.pollTask
        await gate.waitUntilHolding(1)
        fixture.clock.advance(by: .seconds(90))
        gate.open()
        await poll?.value
        expectEqual(fixture.fetches, 0)
        expectEqual(fixture.poller.lastResult, .noData)
        expectEqual(fixture.log.values, [.noToken])
    }

    @Test(arguments: [401, 403])
    func anExpiredLoginGivesNoDataAndClearsTheValues(status: Int) async {
        let fixture = PollerFixture([ok(37), UsageResponse(status: status, body: Data())])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value == nil)
        expectEqual(fixture.poller.lastResult, .noData)
        expectEqual(fixture.log.values, [.loginRefused(status: status)])
        // The next poll reads the token again, because Claude Code refreshes it.
        await expectEqual(fixture.nextTimer(), .seconds(600))
    }

    // The status decides when the read of the body failed (UsageResponse.body is nil): a 401 or a
    // 403 is a refused login, and a 429 is a rate limit with the wait of 15 minutes.
    @Test(arguments: [401, 403])
    func aRefusedLoginWithAFailedReadIsStillRefused(status: Int) async {
        let fixture = PollerFixture([ok(37), UsageResponse(status: status, body: nil)])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value == nil)
        expectEqual(fixture.log.values, [.loginRefused(status: status)])
    }

    @Test func aRateLimitWithAFailedReadStillWaitsFifteenMinutes() async {
        let fixture = PollerFixture([ok(37), UsageResponse(status: 429, body: nil), ok(41)])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.log.values, [.rateLimited])
        await expectEqual(fixture.nextTimer(), .seconds(1200))
    }

    @Test func theRateLimitWaitsFifteenMinutesAndKeepsTheValues() async {
        let fixture = PollerFixture([ok(37), UsageResponse(status: 429, body: nil), ok(41)])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .noData)
        expectEqual(fixture.log.values, [.rateLimited])
        await expectEqual(fixture.nextTimer(), .seconds(1200))
        // The HUD does not poll during the wait.
        fixture.clock.advance(by: .seconds(120))
        fixture.poller.hudOpened()
        #expect(fixture.poller.pollTask == nil)
        // A stop and a start do not end the wait.
        fixture.poller.stop()
        fixture.poller.start()
        #expect(fixture.poller.pollTask == nil)
        await expectEqual(fixture.nextTimer(), .seconds(1200))
        await fixture.nextPoll(after: .seconds(780))
        expectEqual(fixture.fetches, 3)
        expectEqual(fixture.poller.value, usage(percent: 41))
        await expectEqual(fixture.nextTimer(), .seconds(1500))
    }

    @Test(arguments: [500, 404, 302, 100])
    func aBadStatusFailsAndKeepsTheValues(status: Int) async {
        let bad = UsageResponse(status: status, body: answer(percent: 41))
        let fixture = PollerFixture([ok(37), bad])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .failed)
        expectEqual(fixture.log.values, [.badStatus(status)])
    }

    @Test func aFetchErrorFailsAndKeepsTheValues() async {
        let fixture = PollerFixture([ok(37), nil])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .failed)
        expectEqual(fixture.log.values, [.fetchFailed])
    }

    @Test func aReadErrorFailsAndKeepsTheValues() async {
        let fixture = PollerFixture([ok(37), UsageResponse(status: 200, body: nil)])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .failed)
        expectEqual(fixture.log.values, [.readFailed])
    }

    @Test func aBadAnswerFailsAndClearsTheValues() async {
        let large = Data(repeating: UInt8(ascii: " "), count: AccountAnswer.maxBytes + 1)
        let fixture = PollerFixture([
            ok(37), UsageResponse(status: 200, body: Data("{}".utf8)), ok(41),
            UsageResponse(status: 200, body: large),
        ])
        await fixture.start()
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value == nil)
        expectEqual(fixture.poller.lastResult, .failed)
        await fixture.nextPoll(after: .seconds(300))
        expectEqual(fixture.poller.value, usage(percent: 41))
        await fixture.nextPoll(after: .seconds(300))
        #expect(fixture.poller.value == nil)
        expectEqual(fixture.log.values, [.badAnswer, .badAnswer])
    }

    @Test func aPollNeverLastsPastItsDeadline() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fixture = PollerFixture([ok(37), ok(41)], fetchGate: gate)
        gate.open()
        await fixture.start()
        let timer = fixture.poller.timerTask
        fixture.clock.advance(by: .seconds(300))
        await timer?.value
        let poll = fixture.poller.pollTask
        // The second fetch hangs and does not see the cancel. The poll ends at its deadline.
        await gate.waitUntilHolding(1)
        let request = fixture.poller.requestTask
        await fixture.clock.waitForSleepers(exactly: 1)
        expectEqual(fixture.clock.nextDeadline?.offset, .seconds(445))
        fixture.clock.advance(by: .seconds(145))
        await poll?.value
        expectEqual(fixture.poller.lastResult, .failed)
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.log.values, [.pastDeadline])
        await expectEqual(fixture.nextTimer(), .seconds(745))
        // The answer after the deadline changes nothing.
        gate.open()
        _ = await request?.value
        expectEqual(fixture.poller.value, usage(percent: 37))
        expectEqual(fixture.poller.lastResult, .failed)
    }

    @Test func aStopClearsTheValuesAndEndsThePolling() async {
        let fixture = PollerFixture([ok(37)])
        await fixture.start()
        fixture.poller.stop()
        #expect(fixture.poller.value == nil)
        #expect(fixture.poller.lastResult == nil)
        await fixture.clock.waitUntilNoSleepers()
        fixture.clock.advance(by: .seconds(3600))
        fixture.poller.hudOpened()
        #expect(fixture.poller.pollTask == nil)
        expectEqual(fixture.fetches, 1)
    }

    @Test func aStopDuringAPollChangesNothing() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fixture = PollerFixture([ok(37), ok(41)], fetchGate: gate)
        gate.open()
        await fixture.start()
        let timer = fixture.poller.timerTask
        fixture.clock.advance(by: .seconds(300))
        await timer?.value
        let poll = fixture.poller.pollTask
        await gate.waitUntilHolding(1)
        let request = fixture.poller.requestTask
        fixture.poller.stop()
        #expect(fixture.poller.value == nil)
        await poll?.value
        gate.open()
        _ = await request?.value
        #expect(fixture.poller.value == nil)
        #expect(fixture.poller.lastResult == nil)
        #expect(fixture.log.values.isEmpty)
        await fixture.clock.waitUntilNoSleepers()
    }

    @Test func aStopDuringTheTokenReadSendsNoRequest() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fixture = PollerFixture([ok(37)], keychainGate: gate)
        fixture.poller.start()
        await gate.waitUntilHolding(1)
        let request = fixture.poller.requestTask
        fixture.poller.stop()
        gate.open()
        _ = await request?.value
        expectEqual(fixture.fetches, 0)
        #expect(fixture.poller.value == nil)
    }

    @Test func aStartAfterAStopPollsAgain() async {
        let fixture = PollerFixture([ok(37), ok(41)])
        await fixture.start()
        fixture.poller.stop()
        await fixture.start()
        expectEqual(fixture.fetches, 2)
        expectEqual(fixture.poller.value, usage(percent: 41))
    }

    // A start after a stop polls again while the request of the old poll still waits. The old
    // request then ends, and its answer changes nothing: the values come from the new poll.
    @Test func aStartAfterAStopIgnoresTheOldRequest() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fixture = PollerFixture([ok(37), ok(41)], fetchGate: gate)
        fixture.poller.start()
        await gate.waitUntilHolding(1)
        let old = fixture.poller.requestTask
        fixture.poller.stop()
        fixture.poller.start()
        await gate.waitUntilHolding(2)
        let poll = fixture.poller.pollTask
        // The gate lets the callers through in the order of arrival: the old request first.
        gate.open()
        _ = await old?.value
        #expect(fixture.poller.value == nil)
        #expect(fixture.poller.lastResult == nil)
        gate.open()
        await poll?.value
        expectEqual(fixture.fetches, 2)
        expectEqual(fixture.poller.value, usage(percent: 41))
        #expect(fixture.log.values.isEmpty)
    }

    @Test func openingTheHUDPollsAtMostOnceAMinute() async {
        let fixture = PollerFixture([ok(37), ok(41)])
        await fixture.start()
        fixture.poller.hudOpened()
        #expect(fixture.poller.pollTask == nil)
        fixture.clock.advance(by: .seconds(59))
        fixture.poller.hudOpened()
        #expect(fixture.poller.pollTask == nil)
        fixture.clock.advance(by: .seconds(1))
        fixture.poller.hudOpened()
        await fixture.poller.pollTask?.value
        expectEqual(fixture.fetches, 2)
        expectEqual(fixture.poller.value, usage(percent: 41))
        // The poll of the HUD moves the next timer.
        await expectEqual(fixture.nextTimer(), .seconds(360))
    }

    @Test func openingTheHUDWhileStoppedOrDuringAPollDoesNothing() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fixture = PollerFixture([ok(37)], fetchGate: gate)
        fixture.poller.hudOpened()
        #expect(fixture.poller.pollTask == nil)
        fixture.poller.start()
        await gate.waitUntilHolding(1)
        let poll = fixture.poller.pollTask
        fixture.poller.hudOpened()
        expectEqual(fixture.poller.pollTask, poll)
        gate.open()
        await poll?.value
        expectEqual(fixture.fetches, 1)
    }

    @Test func noLogLineHoldsTheToken() async {
        let fixture = PollerFixture(
            [
                UsageResponse(status: 401, body: Data(fakeToken.utf8)),
                UsageResponse(status: 429, body: Data(fakeToken.utf8)),
                UsageResponse(status: 500, body: Data(fakeToken.utf8)),
                nil,
                UsageResponse(status: 200, body: nil),
                UsageResponse(status: 200, body: Data("{\"t\":\"\(fakeToken)\"}".utf8)),
            ])
        await fixture.start()
        for wait in [300, 900, 300, 300, 300] {
            await fixture.nextPoll(after: .seconds(wait))
        }
        fixture.keychain.set(noKeychain)
        await fixture.nextPoll(after: .seconds(300))
        let events = fixture.log.values
        expectEqual(
            events,
            [
                .loginRefused(status: 401), .rateLimited, .badStatus(500), .fetchFailed,
                .readFailed, .badAnswer, .noLogin,
            ])
        for event in events {
            #expect(!String(reflecting: event).contains(fakeToken))
            #expect(!event.message.contains(fakeToken))
            #expect(!event.message.isEmpty)
        }
        #expect(!AccountUsageEvent.pastDeadline.message.contains(fakeToken))
    }

    @Test func theStatusOfThePollerHoldsNoToken() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fixture = PollerFixture([ok(37), ok(41)], fetchGate: gate)
        gate.open()
        await fixture.start()
        let timer = fixture.poller.timerTask
        fixture.clock.advance(by: .seconds(300))
        await timer?.value
        // During a request and after it, no value of the poller holds the token.
        await gate.waitUntilHolding(1)
        #expect(!fields(of: fixture.poller).contains(fakeToken))
        gate.open()
        await fixture.poller.pollTask?.value
        #expect(!fields(of: fixture.poller).contains(fakeToken))
        #expect(!String(reflecting: fixture.poller.value).contains(fakeToken))
        #expect(!String(reflecting: fixture.poller.lastResult).contains(fakeToken))
    }
}

// The text of each stored value of the poller. A value that is an object shows only its type.
private func fields(of poller: AccountPoller) -> String {
    Mirror(reflecting: poller).children
        .map { "\($0.label ?? "?") = \(String(reflecting: $0.value))" }
        .joined(separator: "\n")
}
