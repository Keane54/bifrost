import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// The reader on a fake Slack that stamps each request with the manual clock's time, and a fake
// account that hands out a token and the budget. Nothing here reaches Slack.

// The account's side: the token it hands out, the next one after a failed token, and the budget,
// which a test can hold at a gate, as the real account's hop to the main actor can take a while.
final class FakeTokens: SlackTokenSource {
    private struct State {
        var tokens = Array(SlackFixtures.access.prefix(3))
        var current = 0
        var failed: [String] = []
        var budget = SlackBudget.unlisted
        var budgetGate: TestGate?
        var problems: [SlackProblem] = []
        var asks = 0
    }

    private let state = Mutex(State())

    init(budget: SlackBudget = .unlisted) {
        state.withLock { $0.budget = budget }
    }

    var failed: [String] { state.withLock { $0.failed } }

    // Every ask for the budget from now on waits at the gate, or at none.
    func holdBudget(at gate: TestGate?) {
        state.withLock { $0.budgetGate = gate }
    }

    // How many times a token was asked for.
    var asks: Int { state.withLock { $0.asks } }

    // The next asks for a token fail with these, in order.
    func fail(_ problems: SlackProblem...) {
        state.withLock { $0.problems += problems }
    }

    func token() async -> Result<String, SlackProblem> {
        state.withLock { s in
            s.asks += 1
            if !s.problems.isEmpty { return .failure(s.problems.removeFirst()) }
            return .success(s.tokens[s.current])
        }
    }

    func tokenFailed(_ token: String) async {
        state.withLock { s in
            s.failed.append(token)
            if s.tokens[s.current] == token, s.current + 1 < s.tokens.count { s.current += 1 }
        }
    }

    func budget() async -> SlackBudget {
        let (budget, gate) = state.withLock { ($0.budget, $0.budgetGate) }
        await gate?.pass()
        return budget
    }
}

private let channel = SlackFixtures.channel
private let other = SlackFixtures.otherChannel
private let module = "example-owner.demo-module"
private let now = Date(timeIntervalSince1970: 1_800_000_000)

// The reader's asks need the mark the slack service took as it checked them. Every ask here
// that doesn't name one carries the mark of a module that hasn't stopped or left a channel yet,
// which is what the service would hand over for it, and the tests of the mark name theirs.
private let fresh = ReaderMark(stops: 0, leaves: 0, connections: 0)

extension SlackReader {
    fileprivate func history(_ channel: String, limit: Int, for module: String) async
        -> Result<SlackPage, SlackProblem>
    {
        await history(channel, limit: limit, for: module, seen: fresh)
    }

    fileprivate func thread(_ channel: String, ts: String, for module: String) async
        -> Result<SlackPage, SlackProblem>
    {
        await thread(channel, ts: ts, for: module, seen: fresh)
    }

    fileprivate func user(_ id: String, for module: String) async
        -> Result<String?, SlackProblem>
    {
        await user(id, for: module, seen: fresh)
    }

    fileprivate func names(_ ids: [String], for module: String) async
        -> Result<[SlackChannel], SlackProblem>
    {
        await names(ids, for: module, seen: fresh)
    }

    fileprivate func publicChannels() async -> Result<[SlackChannel], SlackProblem> {
        await publicChannels(seen: fresh)
    }
}

@MainActor
private struct Bed {
    let clock = ManualClock()
    let web: FakeSlackWeb
    let tokens: FakeTokens
    let lines = Recorder<String>()
    let updates = Recorder<[String]>()
    let reader: SlackReader

    init(
        budget: SlackBudget = .unlisted, threadsKept: Int = SlackReader.threadsKept,
        usersKept: Int = SlackReader.usersKept
    ) async {
        web = FakeSlackWeb(clock: clock)
        tokens = FakeTokens(budget: budget)
        let (lines, updates) = (lines, updates)
        reader = SlackReader(
            tokens: tokens, web: web, clock: clock, now: { now }, log: { lines.record($0) },
            records: .reasons(lines), threadsKept: threadsKept, usersKept: usersKept)
        await reader.setOnUpdate { updates.record($0) }
    }

    // Waits until the reader has no worker and runs no fetch, so whatever a clock move woke has
    // made its call by then.
    func settled() async {
        await eventually("the reader's rest") { await reader.isIdle }
    }

    func history(
        _ asked: String = SlackFixtures.channel, limit: Int = 30, for asker: String = module
    ) async -> Result<SlackPage, SlackProblem> {
        await reader.history(asked, limit: limit, for: asker)
    }

    // Starts an ask that may wait, in its own task.
    func ask(_ asked: String = SlackFixtures.channel, for asker: String = module)
        -> Task<Result<SlackPage, SlackProblem>, Never>
    {
        Task { await reader.history(asked, limit: 30, for: asker) }
    }

    func calls(_ method: SlackMethod = .conversationsHistory) -> [SlackWebCall] {
        web.calls(method)
    }

    // The channel each of the method's calls asked about, in order.
    func asked(_ method: SlackMethod = .conversationsHistory) -> [String] {
        calls(method).map { $0.args["channel"] ?? "" }
    }

    // When each of the method's calls came, in whole seconds on the clock.
    func times(_ method: SlackMethod = .conversationsHistory) -> [Int64] {
        calls(method).map { ($0.at ?? .zero).components.seconds }
    }

    // Moves the clock on by seconds once the method has had count calls, so a queue's worker has
    // taken its fetch before its next one is due.
    func after(_ count: Int, _ method: SlackMethod = .conversationsHistory, advance seconds: Int)
        async
    {
        await eventually("call \(count) of \(method.rawValue)") { calls(method).count >= count }
        clock.advance(by: .seconds(seconds))
    }
}

// Waits on the real clock, up to the tests' limit, until the condition holds.
@MainActor
@discardableResult
private func eventually(
    _ what: String, sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async -> Bool {
    let end = ContinuousClock.now + testWaitLimit
    while ContinuousClock.now < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("No \(what) after \(testWaitLimit).", sourceLocation: sourceLocation)
    return false
}

// A page of the newest count messages, from ts(newest) down, with Slack's cursor when it has
// more.
private func newest(_ count: Int, from newest: Int, more cursor: String? = nil) -> SlackReply {
    SlackFixtures.page(SlackFixtures.messages(count, from: newest), more: cursor)
}

private func page(_ result: Result<SlackPage, SlackProblem>) -> SlackPage? {
    try? result.get()
}

private func numbers(_ page: SlackPage?) -> [Int] {
    (page?.messages ?? []).compactMap { Int($0.ts.dropFirst(7).prefix(3)) }
}

@Suite("Slack reader", .serialized, .testTimeLimit)
@MainActor
struct SlackReaderTests {
    // MARK: The queue and the budget

    // A cold channel whose queue is free waits for its one fetch, the newest 15 messages, and
    // answers with them.
    @Test func aColdChannelThatCanFetchNowWaitsForIt() async {
        let bed = await Bed()
        bed.web.answer(.conversationsHistory, newest(3, from: 9))
        let answer = page(await bed.history(limit: 2))
        expectEqual(numbers(answer), [9, 8])
        expectEqual(answer?.pending, false)
        expectEqual(answer?.fetchedAt, 1_800_000_000_000)
        let call = bed.calls().first
        expectEqual(bed.calls().count, 1)
        expectEqual(call?.names, ["channel", "limit"])
        expectEqual(call?.args, ["channel": channel, "limit": "15"])
        expectEqual(call?.token, SlackFixtures.access[0])
        expectEqual(bed.updates.values, [[channel]])
        await expectEqual(bed.reader.cachedCount(channel), 3)
    }

    // Behind the budget, a cold channel answers at once with nothing and pending, and the update
    // names it once its fetch lands, a minute later.
    @Test func aColdChannelBehindTheBudgetAnswersPendingAtOnce() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, newest(2, from: 5))
        _ = await bed.history()
        let answer = page(await bed.history(other))
        expectEqual(answer, SlackPage(messages: [], fetchedAt: nil, pending: true))
        expectEqual(bed.calls().count, 1)
        bed.clock.advance(by: .seconds(60))
        await eventually("the update") { bed.updates.values == [[channel], [other]] }
        expectEqual(numbers(page(await bed.history(other))), [5, 4])
        expectEqual(bed.asked(), [channel, other])
    }

    // A second ask for a channel whose fetch is waiting joins it, from the same module or
    // another, so Slack is asked once.
    @Test func aSecondAskForAQueuedChannelJoinsIt() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, newest(1, from: 1))
        _ = await bed.history()
        expectEqual(page(await bed.history(other))?.pending, true)
        expectEqual(page(await bed.history(other))?.pending, true)
        expectEqual(page(await bed.history(other, for: "example-owner.other"))?.pending, true)
        bed.clock.advance(by: .seconds(60))
        await eventually("the fetch") { bed.updates.values.count == 2 }
        bed.clock.advance(by: .seconds(600))
        await bed.settled()
        expectEqual(bed.asked(), [channel, other])
    }

    // Every channel shares the workspace's one history call a minute.
    @Test func historyIsOneCallAMinutePerWorkspace() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, newest(1, from: 1))
        let third = "C0EXAMPLE03"
        _ = await bed.history()
        _ = await bed.history(other)
        _ = await bed.history(third)
        await bed.after(1, advance: 60)
        await bed.after(2, advance: 60)
        await eventually("the third call") { bed.calls().count == 3 }
        expectEqual(bed.times(), [0, 60, 120])
        expectEqual(bed.asked(), [channel, other, third])
    }

    // A 429 holds the method's queue for the whole Retry-After, with one line, and the fetch then
    // goes again.
    @Test func aRateLimitWaitsForRetryAfter() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory, .rateLimited(.seconds(90)),
            newest(1, from: 1))
        let cold = bed.ask()
        await bed.after(1, advance: 0)
        // The ask waits up to 10 s for its fetch, and the worker waits for Retry-After.
        #expect(await bed.clock.waitForSleepers(2))
        bed.clock.advance(by: .seconds(10))
        expectEqual(page(await ended(cold)), SlackPage(messages: [], fetchedAt: nil, pending: true))
        bed.clock.advance(by: .seconds(79))
        #expect(await bed.clock.waitForSleepers(1))
        expectEqual(bed.calls().count, 1)
        bed.clock.advance(by: .seconds(1))
        await eventually("the second call") { bed.calls().count == 2 }
        expectEqual(bed.times(), [0, 90])
        expectEqual(
            bed.lines.values,
            [
                "Slack: conversations.history is waiting 90 s, as Slack asked Bifrost to slow "
                    + "down."
            ])
        await eventually("the messages") { await bed.reader.cachedCount(channel) == 1 }
    }

    // Retry-After is taken from 1 s to 15 minutes, and Slack's ratelimited code with no
    // Retry-After waits a minute.
    @Test func retryAfterIsKeptWithinItsRange() async {
        let bed = await Bed(budget: .ownApp)
        bed.web.answer(
            .usersInfo, .rateLimited(.seconds(3_600)), .rateLimited(.zero),
            SlackFixtures.failure("ratelimited"),
            SlackFixtures.user(SlackFixtures.author, display: "user-c"))
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await bed.history()
        let lookup = Task { await bed.reader.user(SlackFixtures.author, for: module) }
        // The web notes a call before the reader has its answer, so the clock only moves once the
        // queue sleeps on what Slack asked for, or the wait would be counted from the later time.
        // The reader's sweep sleeps as well, and so does the lookup until its 10 s are up.
        for (call, sleepers, seconds) in [(1, 3, 900), (2, 2, 1), (3, 2, 60)] {
            await bed.after(call, .usersInfo, advance: 0)
            #expect(await bed.clock.waitForSleepers(exactly: sleepers))
            bed.clock.advance(by: .seconds(seconds))
        }
        await eventually("the fourth call") { bed.calls(.usersInfo).count == 4 }
        _ = await ended(lookup)
        expectEqual(bed.times(.usersInfo), [0, 900, 901, 961])
        // The third wait came a second after the second, so its line is held back, as the line
        // goes out once a minute at most for each method (Task 5 review, Minor 5).
        let waits = bed.lines.values.map {
            $0.split(separator: " ").prefix(5).joined(separator: " ")
        }
        expectEqual(waits, [900, 1].map { "Slack: users.info is waiting \($0)" })
    }

    // MARK: Merging

    // A later read replaces an edited message and drops a deleted one.
    @Test func aNewerPageReplacesEditsAndDropsDeletions() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory,
            SlackFixtures.page([1, 2, 3].reversed().map { SlackFixtures.message($0) }),
            SlackFixtures.page([
                SlackFixtures.message(3, text: "Changed.", edited: true), SlackFixtures.message(1),
            ]))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(60))
        let answer = page(await bed.history())
        expectEqual(numbers(answer), [3, 1])
        expectEqual(answer?.messages.first?.text, "Changed.")
        expectEqual(answer?.messages.first?.edited, true)
        expectEqual(bed.updates.values, [[channel], [channel]])
    }

    // When the newest page is all newer than what's held, up to three older pages fill the gap,
    // each with the last one's cursor, a minute apart, and the ask the last page's update wakes
    // is answered from memory.
    @Test func aGapIsFilledWithTheNextPages() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory,
            newest(15, from: 15, more: "Y3Vyc29yMQ=="),
            newest(15, from: 200, more: "Y3Vyc29yMg=="),
            newest(15, from: 185, more: "Y3Vyc29yMw=="),
            newest(15, from: 170, more: "Y3Vyc29yNA=="),
            newest(15, from: 155, more: "Y3Vyc29yNQ=="))
        _ = await bed.history(limit: 15)
        bed.clock.advance(by: .seconds(60))
        expectEqual(page(await bed.history())?.pending, true)
        await bed.after(2, advance: 60)
        await bed.after(3, advance: 60)
        await bed.after(4, advance: 60)
        await eventually("the fifth call") { bed.calls().count == 5 }
        // I3: the read counts from its last page, so the ask its update wakes reads memory.
        await eventually("the update the read ends with") { bed.updates.values.count == 5 }
        expectEqual(page(await bed.history())?.pending, false)
        bed.clock.advance(by: .seconds(600))
        await bed.settled()
        let cursors = bed.calls().map { $0.args["cursor"] ?? "" }
        expectEqual(cursors, ["", "", "Y3Vyc29yMg==", "Y3Vyc29yMw==", "Y3Vyc29yNA=="])
        expectEqual(bed.times(), [0, 60, 120, 180, 240])
        await eventually("the pages") { await bed.reader.cachedCount(channel) == 75 }
    }

    // A gap whose older page failed is still there at the next read, which starts at its top
    // rather than with the new page's cursor, and goes on until it's filled.
    @Test func aGapThatDidntFillIsFilledAtTheNextRead() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory,
            newest(3, from: 3),
            newest(15, from: 50, more: "Y3Vyc29yMQ=="),
            SlackFixtures.failure("internal_error"),
            newest(15, from: 51, more: "Y3Vyc29yMg=="),
            newest(15, from: 35, more: "Y3Vyc29yMw=="),
            newest(15, from: 20, more: "Y3Vyc29yNA=="),
            newest(5, from: 5))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(60))
        expectEqual(page(await bed.history())?.pending, true)
        await bed.after(2, advance: 60)
        await bed.after(3, advance: 60)
        expectEqual(page(await bed.history())?.pending, true)
        for count in 4...6 { await bed.after(count, advance: 60) }
        await eventually("the whole channel") { await bed.reader.cachedCount(channel) == 51 }
        let from = bed.calls().map { $0.args["latest"] ?? $0.args["cursor"] ?? "" }
        expectEqual(
            from,
            ["", "", "Y3Vyc29yMQ==", "", SlackFixtures.ts(36), "Y3Vyc29yMw==", "Y3Vyc29yNA=="])
        expectEqual(numbers(page(await bed.history(limit: 100))), Array((1...51).reversed()))
    }

    // A first page shorter than what was asked for is an answer already, and older pages bring the
    // rest in the background, with an update for each, until there's enough.
    @Test func aShortFirstPageIsMadeUpInTheBackground() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory, newest(15, from: 60, more: "Y3Vyc29yMQ=="),
            newest(15, from: 45, more: "Y3Vyc29yMg=="))
        let first = page(await bed.history())
        #expect(numbers(first).count == 15 && first?.pending == false)
        bed.clock.advance(by: .seconds(60))
        await eventually("the update") { bed.updates.values == [[channel], [channel]] }
        let more = page(await bed.history())
        #expect(numbers(more) == Array((31...60).reversed()) && more?.pending == false)
        await bed.settled()
        bed.clock.advance(by: .seconds(600))
        await bed.settled()
        expectEqual(bed.calls().map { $0.args["cursor"] ?? "" }, ["", "Y3Vyc29yMQ=="])
    }

    // An ask that's due takes the place of a page further back that still waits.
    @Test func theNewestPageComesBeforeOnesFurtherBack() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory, newest(15, from: 60, more: "Y3Vyc29yMQ=="),
            .rateLimited(.seconds(120)), newest(2, from: 61))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(60))
        await eventually("the refusal") { bed.calls().count == 2 }
        await eventually("the wait") { !bed.lines.values.isEmpty }
        bed.clock.advance(by: .seconds(60))
        expectEqual(page(await bed.history())?.pending, true)
        bed.clock.advance(by: .seconds(60))
        await eventually("the third call") { bed.calls().count == 3 }
        expectEqual(bed.calls().last?.names, ["channel", "limit"])
    }

    // A thread longer than four pages is read on to its end, the first four pages as the answer
    // that's pending and the rest in the background, and the next read starts near its end.
    @Test func aLongThreadIsReadToItsEnd() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(1, replies: 89)
        let replies = { (numbers: ClosedRange<Int>) in
            numbers.map { SlackFixtures.message($0, thread: SlackFixtures.ts(1)) }
        }
        bed.web.answer(.conversationsHistory, SlackFixtures.page([parent]))
        bed.web.answer(
            .conversationsReplies,
            SlackFixtures.page([parent] + replies(2...15), more: "dGhyZWFkMQ=="),
            SlackFixtures.page(replies(16...30), more: "dGhyZWFkMg=="),
            SlackFixtures.page(replies(31...45), more: "dGhyZWFkMw=="),
            SlackFixtures.page(replies(46...60), more: "dGhyZWFkNA=="),
            SlackFixtures.page(replies(61...75), more: "dGhyZWFkNQ=="),
            SlackFixtures.page(replies(76...90)),
            // Reply 88 has been deleted and 91 is new.
            SlackFixtures.page([parent] + replies(84...87) + replies(89...91)))
        func readThread() async -> SlackPage? {
            page(await bed.reader.thread(channel, ts: SlackFixtures.ts(1), for: module))
        }
        _ = await bed.history()
        expectEqual(await readThread()?.pending, true)
        for count in 1...3 { await bed.after(count, .conversationsReplies, advance: 60) }
        await eventually("four pages") { numbers(await readThread()).count == 60 }
        expectEqual(await readThread()?.pending, false)
        for count in 4...5 { await bed.after(count, .conversationsReplies, advance: 60) }
        await eventually("the last page") { numbers(await readThread()).last == 90 }
        await bed.settled()
        bed.clock.advance(by: .seconds(60))
        let again = await readThread()
        expectEqual(numbers(again), Array(1...87) + [89, 90, 91])
        expectEqual(again?.pending, false)
        let last = bed.calls(.conversationsReplies).last
        expectEqual(last?.args["oldest"], SlackFixtures.ts(83))
        expectEqual(bed.calls(.conversationsReplies).count, 7)
    }

    // I3: a read of several pages counts as read from when its last page lands, as on
    // Bifrost's app the later pages come a minute apart, so the ask that its last update wakes
    // is answered from memory and starts no new read. A thread of 45 messages takes three
    // replies calls, and a module that asks again on each update reads it once.
    @Test func aThreadOfSeveralPagesIsReadOnceForAModuleThatAsksOnEachUpdate() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(1, replies: 44)
        let replies = { (numbers: ClosedRange<Int>) in
            numbers.map { SlackFixtures.message($0, thread: SlackFixtures.ts(1)) }
        }
        let pages = [
            SlackFixtures.page([parent] + replies(2...15), more: "dGhyZWFkMQ=="),
            SlackFixtures.page(replies(16...30), more: "dGhyZWFkMg=="),
            SlackFixtures.page(replies(31...45)),
        ]
        for _ in 0..<3 { bed.web.answer(.conversationsReplies, pages[0], pages[1], pages[2]) }
        bed.web.answer(.conversationsHistory, SlackFixtures.page([parent]))
        func readThread() async -> SlackPage? {
            page(await bed.reader.thread(channel, ts: SlackFixtures.ts(1), for: module))
        }
        _ = await bed.history()
        expectEqual(numbers(await readThread()).count, 15)
        let first = bed.updates.values.count
        bed.clock.advance(by: .seconds(60))
        await eventually("the second page's update") { bed.updates.values.count == first + 1 }
        await expectEqual(readThread()?.pending, true)
        bed.clock.advance(by: .seconds(60))
        await eventually("the last page's update") { bed.updates.values.count == first + 2 }
        let whole = await readThread()
        expectEqual(numbers(whole).count, 45)
        expectEqual(whole?.pending, false)
        await bed.settled()
        bed.clock.advance(by: .seconds(480))
        await bed.settled()
        expectEqual(bed.times(.conversationsReplies), [0, 60, 120])
        expectEqual(bed.updates.values.count, first + 2)
    }

    // A few seconds without a network don't end the read: it's tried again after 2, 5 and 10
    // seconds, and only then fails, with the messages the reader holds still there.
    @Test func aReadWithoutANetworkIsTriedAgain() async {
        let bed = await Bed()
        bed.web.answer(.conversationsHistory, .offline, .offline, newest(2, from: 2))
        let read = bed.ask()
        await bed.after(1, advance: 2)
        await bed.after(2, advance: 5)
        expectEqual(numbers(page(await ended(read))), [2, 1])
        expectEqual(bed.times(), [0, 2, 7])
        #expect(bed.lines.values.isEmpty)

        let down = await Bed()
        down.web.answer(.conversationsHistory, newest(2, from: 2))
        down.web.always(.conversationsHistory, .offline)
        _ = await down.history()
        down.clock.advance(by: .seconds(60))
        let failing = down.ask()
        for (count, wait) in [(2, 2), (3, 5), (4, 10)] { await down.after(count, advance: wait) }
        _ = await ended(failing)
        await eventually("the failure") { await down.history() == .failure(.offline) }
        expectEqual(down.times(), [0, 60, 62, 67, 77])
        await expectEqual(down.reader.cachedCount(channel), 2)
    }

    // Slack can ask to slow down when Bifrost refreshes its token too, before any call goes out,
    // and the queue waits for that as it does for a call's own answer.
    @Test func aRateLimitOnTheTokenHoldsTheQueueBack() async {
        let bed = await Bed()
        bed.tokens.fail(.rateLimited(.seconds(5)))
        bed.web.answer(.conversationsHistory, newest(1, from: 1))
        let read = bed.ask()
        await eventually("the wait") {
            bed.lines.values == [SlackReader.waitingLine(.conversationsHistory, .seconds(5))]
        }
        bed.clock.advance(by: .seconds(4))
        #expect(bed.calls().isEmpty)
        expectEqual(bed.tokens.asks, 1)
        bed.clock.advance(by: .seconds(1))
        expectEqual(numbers(page(await ended(read))), [1])
        expectEqual(bed.tokens.asks, 2)
    }

    // With the screen locked the keychain can be too, and a read that needs a new token then waits
    // for it as it waits for Slack, with no line about Slack slowing Bifrost down.
    @Test func aLockedKeychainHoldsTheQueueBack() async {
        let bed = await Bed()
        bed.tokens.fail(.keychain(.locked))
        bed.web.answer(.conversationsHistory, newest(1, from: 1))
        let read = bed.ask()
        await eventually("the first ask") { bed.tokens.asks == 1 }
        bed.clock.advance(by: .seconds(10))
        expectEqual(page(await ended(read))?.pending, true)
        bed.clock.advance(by: .seconds(50))
        await eventually("the update") { bed.updates.values == [[channel]] }
        expectEqual(numbers(page(await bed.history())), [1])
        #expect(bed.lines.values.isEmpty)
    }

    // A module's run can only end once its calls have, so a cancel ends the wait straight away,
    // while the read goes on for whoever else asked.
    @Test func aCancelledAskDoesntWaitForSlack() async {
        let bed = await Bed()
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsHistory, at: gate)
        bed.web.answer(.conversationsHistory, newest(1, from: 1))
        let cancelled = bed.ask()
        #expect(await gate.waitUntilHolding(1))
        let waiting = bed.ask(for: "example-owner.other")
        cancelled.cancel()
        _ = await ended(cancelled)
        gate.openAll()
        expectEqual(numbers(page(await ended(waiting))), [1])
        expectEqual(bed.calls().count, 1)
    }

    // With no module answered pending, the update names the channel only when a read changed
    // what's held.
    @Test func anUpdateNamesTheChannelOnlyWhenSomethingChanged() async {
        let bed = await Bed()
        let same = newest(2, from: 2)
        bed.web.answer(
            .conversationsHistory, same, same, newest(2, from: 3))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(60))
        _ = await bed.history()
        expectEqual(bed.updates.values, [[channel]])
        bed.clock.advance(by: .seconds(60))
        _ = await bed.history()
        expectEqual(bed.updates.values, [[channel], [channel]])
        expectEqual(bed.calls().count, 3)
    }

    // I1: a module answered pending hears the update when the read ends, even one that brought
    // nothing new, so its page can't stay pending for good. The channel waits behind another's
    // read for the history budget, so its ask is answered pending.
    @Test func aReadThatBringsNothingNewStillSendsTheUpdate() async {
        let bed = await Bed()
        let same = newest(2, from: 2)
        bed.web.answer(.conversationsHistory, same, newest(1, from: 1), same)
        _ = await bed.history()
        bed.clock.advance(by: .seconds(60))
        _ = await bed.history(other)
        expectEqual(page(await bed.history())?.pending, true)
        expectEqual(bed.updates.values, [[channel], [other]])
        bed.clock.advance(by: .seconds(60))
        await eventually("the update") { bed.updates.values == [[channel], [other], [channel]] }
        expectEqual(bed.asked(), [channel, other, channel])
        let answer = page(await bed.history())
        #expect(numbers(answer) == [2, 1] && answer?.pending == false)
        expectEqual(bed.calls().count, 3)
    }

    // I1: a read that fails sends the update too, and until the channel is due again an ask gets
    // the failure from memory rather than a fetch of its own, as it would get a fresh read, so
    // the update can't start another read straight away.
    @Test func aReadThatFailsSendsTheUpdate() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory, newest(2, from: 2), newest(1, from: 1),
            SlackFixtures.failure("internal_error"), newest(3, from: 3))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(60))
        _ = await bed.history(other)
        expectEqual(page(await bed.history())?.pending, true)
        bed.clock.advance(by: .seconds(60))
        await eventually("the update") { bed.updates.values == [[channel], [other], [channel]] }
        let failed = SlackProblem.slack("internal_error")
        await expectEqual(bed.history(), .failure(failed))
        bed.clock.advance(by: .seconds(59))
        await expectEqual(bed.history(), .failure(failed))
        expectEqual(bed.calls().count, 3)
        bed.clock.advance(by: .seconds(1))
        expectEqual(numbers(page(await bed.history())), [3, 2, 1])
        expectEqual(bed.times(), [0, 60, 120, 180])
        await eventually("the record") {
            bed.lines.values == ["Slack's answer was internal_error."]
        }
    }

    // I1 for threads: a thread asked for behind another thread's replies call is answered
    // pending and hears the update when its read fails, then gets the failure from memory until
    // it's due again, a minute on, when it's read again.
    @Test func aThreadReadThatFailsSendsTheUpdate() async {
        let bed = await Bed()
        let parents = [SlackFixtures.message(2, replies: 1), SlackFixtures.message(1, replies: 1)]
        bed.web.answer(.conversationsHistory, SlackFixtures.page(parents))
        bed.web.answer(
            .conversationsReplies, SlackFixtures.page([parents[0]]),
            SlackFixtures.failure("internal_error"),
            SlackFixtures.page([parents[1], SlackFixtures.message(3, thread: SlackFixtures.ts(1))]))
        func thread(_ n: Int) async -> Result<SlackPage, SlackProblem> {
            await bed.reader.thread(channel, ts: SlackFixtures.ts(n), for: module)
        }
        _ = await bed.history()
        expectEqual(numbers(page(await thread(2))), [2])
        expectEqual(page(await thread(1))?.pending, true)
        expectEqual(bed.updates.values, [[channel], [channel]])
        bed.clock.advance(by: .seconds(60))
        await eventually("the update") {
            bed.updates.values == [[channel], [channel], [channel]]
        }
        let failed = SlackProblem.slack("internal_error")
        await expectEqual(thread(1), .failure(failed))
        bed.clock.advance(by: .seconds(59))
        await expectEqual(thread(1), .failure(failed))
        expectEqual(bed.calls(.conversationsReplies).count, 2)
        bed.clock.advance(by: .seconds(1))
        expectEqual(numbers(page(await thread(1))), [1, 3])
        expectEqual(bed.times(.conversationsReplies), [0, 60, 120])
        await eventually("the record") {
            bed.lines.values == ["Slack's answer was internal_error."]
        }
    }

    // I1: a module that asks every second, and again on every update, can't make a failing
    // Slack be read more often than a working one would be: once a read fails, asks get its
    // failure until the channel is due again, every 10 s with the user's own app, and no ask is
    // answered pending, so no update comes to start another.
    @Test func aSlackThatKeepsFailingIsReadNoFasterThanItsSchedule() async {
        let bed = await Bed(budget: .ownApp)
        bed.web.always(.conversationsHistory, SlackFixtures.failure("internal_error"))
        var answers: [Result<SlackPage, SlackProblem>] = []
        var heard = 0
        for _ in 0..<60 {
            answers.append(await bed.history())
            await bed.settled()
            if bed.updates.values.count > heard {
                heard = bed.updates.values.count
                answers.append(await bed.history())
                await bed.settled()
            }
            bed.clock.advance(by: .seconds(1))
        }
        expectEqual(bed.times(), [0, 10, 20, 30, 40, 50])
        expectEqual(answers.count, 60)
        #expect(answers.allSatisfy { $0 == .failure(.slack("internal_error")) })
        #expect(bed.updates.values.isEmpty)
    }

    // A fresh channel is answered from memory with no call.
    @Test func aFreshChannelIsAnsweredFromMemory() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, newest(2, from: 2))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(59))
        expectEqual(numbers(page(await bed.history())), [2, 1])
        expectEqual(bed.calls().count, 1)
    }

    // A token Slack says has expired gets one refresh and one more try with the new token, and a
    // second refusal fails the ask without a third call.
    @Test func anExpiredTokenRefreshesOnceAndRetries() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory, SlackFixtures.failure("token_expired"),
            newest(1, from: 1))
        expectEqual(numbers(page(await bed.history())), [1])
        expectEqual(bed.tokens.failed, [SlackFixtures.access[0]])
        expectEqual(bed.calls().map { $0.token ?? "" }, Array(SlackFixtures.access.prefix(2)))

        bed.web.answer(
            .conversationsHistory, SlackFixtures.failure("invalid_auth"),
            SlackFixtures.failure("invalid_auth"))
        bed.clock.advance(by: .seconds(60))
        await expectEqual(bed.history(other), .failure(.slack("invalid_auth")))
        expectEqual(bed.tokens.failed, Array(SlackFixtures.access.prefix(2)))
        expectEqual(
            bed.calls().map { $0.token ?? "" }, [0, 1, 1, 2].map { SlackFixtures.access[$0] })
        await eventually("the record") {
            bed.lines.values == ["Slack's answer was invalid_auth."]
        }
    }

    // MARK: Caps and drops

    // A text, a channel's messages and an idle channel each have their caps. A channel nobody has
    // asked about for 30 minutes goes at the next sweep, which runs every 5 minutes.
    @Test func messagesGoAfterThirtyIdleMinutes() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, newest(3, from: 3))
        _ = await bed.history()
        #expect(await bed.clock.waitForSleepers(exactly: 1))
        bed.clock.advance(by: .seconds(29 * 60))
        #expect(await bed.clock.waitForSleepers(exactly: 1))
        await expectEqual(bed.reader.cachedCount(channel), 3)
        bed.clock.advance(by: .seconds(6 * 60))
        await eventually("the sweep") { await bed.reader.cachedCount(channel) == 0 }
        #expect(await bed.clock.waitUntilNoSleepers())
    }

    // A channel's messages hold the newest 200, however many pages bring.
    @Test func theNewest200AreKept() async {
        let bed = await Bed()
        bed.web.answer(.conversationsHistory, newest(250, from: 250))
        let answer = page(await bed.history(limit: 50))
        await expectEqual(bed.reader.cachedCount(channel), 200)
        #expect(numbers(answer).first == 250 && numbers(answer).count == 50)
    }

    // forgetAll drops every message, thread, name and waiting fetch, and an ask waiting for a
    // fetch hears Slack isn't connected.
    @Test func forgetAllDropsEverything() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory,
            SlackFixtures.page([SlackFixtures.message(2, text: "<@U0EXAMPLE3>", replies: 1)]))
        bed.web.always(.conversationsReplies, SlackFixtures.page([SlackFixtures.message(2)]))
        bed.web.always(.usersInfo, SlackFixtures.user("U0EXAMPLE3", display: "user-a"))
        _ = await bed.history()
        _ = await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
        await expectEqual(bed.reader.user("U0EXAMPLE3", for: module), .success("user-a"))
        expectEqual(page(await bed.history(other))?.pending, true)
        await bed.reader.forgetAll()
        await expectEqual(bed.reader.cachedCount(channel), 0)
        let thread = await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
        expectEqual(thread, .failure(.notSeen))
        await expectEqual(bed.reader.user("U0EXAMPLE3", for: module), .success(nil))
        bed.clock.advance(by: .seconds(600))
        #expect(await bed.clock.waitUntilNoSleepers())
        expectEqual(bed.asked(), [channel])
        expectEqual(bed.calls(.usersInfo).count, 1)
    }

    // A direct message's or a group's id never reaches Slack, from any ask.
    @Test func aDirectMessageIDNeverReachesSlack() async {
        let bed = await Bed()
        for id in ["D0EXAMPLE01", "G0EXAMPLE01", "C0EXAMPLE01 ", "c0example01"] {
            await expectEqual(bed.history(id), .failure(.slack("bad_channel")))
            await expectEqual(
                bed.reader.thread(id, ts: SlackFixtures.ts(1), for: module),
                .failure(.slack("bad_channel")))
            let names = await bed.reader.names([channel, id], for: module)
            expectEqual(names, .failure(.slack("bad_channel")))
        }
        #expect(bed.web.calls.isEmpty)
    }

    // The channel list asks only for public channels that aren't archived, and leaves out any
    // that's private or isn't a C id. A name lookup that finds one private leaves it out too.
    @Test func aPrivateChannelInTheListIsLeftOut() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsList,
            SlackFixtures.list([
                SlackFixtures.channelObject(channel, name: "general"),
                SlackFixtures.channelObject("C0EXAMPLE03", name: "secret", isPrivate: true),
                SlackFixtures.channelObject("D0EXAMPLE01", name: "direct"),
                SlackFixtures.channelObject("G0EXAMPLE01", name: "group", flag: "is_group"),
            ]))
        let list = await bed.reader.publicChannels()
        expectEqual(list, .success([SlackChannel(id: channel, name: "general")]))
        let call = bed.calls(.conversationsList).first
        expectEqual(call?.names, ["types", "exclude_archived", "limit"])
        expectEqual(
            call?.args, ["types": "public_channel", "exclude_archived": "true", "limit": "999"])
        bed.web.answer(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(other, name: "hidden", isPrivate: true)))
        let names = await bed.reader.names([other, channel], for: module)
        expectEqual(names, .success([SlackChannel(id: channel, name: "general")]))
        expectEqual(bed.calls(.conversationsInfo).map(\.args), [["channel": other]])
    }

    // The list reads at most 10 pages of 999, 3 s apart, and is kept 10 minutes.
    @Test func theChannelListStopsAtTenPages() async {
        let bed = await Bed()
        bed.web.always(
            .conversationsList,
            SlackFixtures.list(
                [SlackFixtures.channelObject(channel, name: "general")], next: "bmV4dA=="))
        let list = Task { await bed.reader.publicChannels() }
        for count in 1..<10 { await bed.after(count, .conversationsList, advance: 3) }
        await expectEqual(ended(list), .success([SlackChannel(id: channel, name: "general")]))
        expectEqual(bed.calls(.conversationsList).count, 10)
        expectEqual(bed.times(.conversationsList), (0..<10).map { $0 * 3 })
        let later = bed.calls(.conversationsList).dropFirst()
        #expect(later.allSatisfy { $0.args["cursor"] == "bmV4dA==" })
        bed.clock.advance(by: .seconds(599))
        _ = await bed.reader.publicChannels()
        expectEqual(bed.calls(.conversationsList).count, 10)
    }

    // Channel names come from the list while it's fresh, else one lookup an hour, and a channel
    // Slack no longer has is left out.
    @Test func namesComeFromTheListOrALookup() async {
        let bed = await Bed(budget: .ownApp)
        let general = SlackChannel(id: channel, name: "general")
        bed.web.answer(
            .conversationsList,
            SlackFixtures.list([SlackFixtures.channelObject(channel, name: "general")]))
        bed.web.answer(.conversationsInfo, SlackFixtures.failure("channel_not_found"))
        _ = await bed.reader.publicChannels()
        let names = await bed.reader.names([other, channel, channel], for: module)
        expectEqual(names, .success([general]))
        await expectEqual(bed.reader.names([other], for: module), .success([]))
        expectEqual(bed.calls(.conversationsInfo).count, 1)
        expectEqual(bed.lines.values, [SlackReader.goneLine])
    }

    // A channel whose lookup Slack refuses is left out and the rest keep their names, while a
    // failure that passes fails the ask, so it's asked again.
    @Test func aRefusedNameIsLeftOut() async {
        let bed = await Bed()
        let info = SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general"))
        bed.web.answer(
            .conversationsInfo, SlackFixtures.failure("a_code_nobody_knows"), info,
            SlackFixtures.failure("internal_error"))
        let names = Task { await bed.reader.names([other, channel], for: module) }
        await bed.after(1, .conversationsInfo, advance: 2)
        await expectEqual(
            ended(names), .success([SlackChannel(id: channel, name: "general")]))
        bed.clock.advance(by: .seconds(2))
        await expectEqual(
            bed.reader.names([other], for: module), .failure(.slack("internal_error")))
    }

    // The picker's list of both channels, as Slack gives it each time it's asked.
    private func listed(_ bed: Bed) -> [SlackChannel] {
        bed.web.always(
            .conversationsList,
            SlackFixtures.list([
                SlackFixtures.channelObject(channel, name: "general"),
                SlackFixtures.channelObject(other, name: "random"),
            ]))
        return [
            SlackChannel(id: channel, name: "general"), SlackChannel(id: other, name: "random"),
        ]
    }

    // A channel Slack refuses a read of as gone leaves the list that's held, and nothing else in
    // it changes. It costs no request, not even for the channel's name, and the list is asked for
    // again when it would have been.
    @Test func aRefusedChannelLeavesTheList() async {
        let bed = await Bed()
        let all = listed(bed)
        bed.web.answer(.conversationsHistory, SlackFixtures.failure("channel_not_found"))
        await expectEqual(bed.reader.publicChannels(), .success(all))
        bed.clock.advance(by: .seconds(300))
        await expectEqual(bed.history(), .failure(.slack("channel_not_found")))
        await expectEqual(bed.reader.publicChannels(), .success([all[1]]))
        bed.clock.advance(by: .seconds(299))
        await expectEqual(bed.reader.publicChannels(), .success([all[1]]))
        expectEqual(bed.calls(.conversationsList).count, 1)
        bed.clock.advance(by: .seconds(1))
        await expectEqual(bed.reader.publicChannels(), .success(all))
        expectEqual(bed.calls(.conversationsList).count, 2)
        #expect(bed.calls(.conversationsInfo).isEmpty)
    }

    // Nor does it come back in slack.channels, which names channels from the same list. Once the
    // list is too old to go by, a lookup says it's gone.
    @Test func aRefusedChannelLeavesTheModulesChannels() async {
        let bed = await Bed()
        let all = listed(bed)
        bed.web.answer(.conversationsHistory, SlackFixtures.failure("channel_not_found"))
        await expectEqual(bed.reader.publicChannels(), .success(all))
        await expectEqual(bed.reader.names([channel, other], for: module), .success(all))
        await expectEqual(bed.history(), .failure(.slack("channel_not_found")))
        await expectEqual(bed.reader.names([channel, other], for: module), .success([all[1]]))
        #expect(bed.calls(.conversationsInfo).isEmpty)
        bed.clock.advance(by: .seconds(600))
        bed.web.answer(.conversationsInfo, SlackFixtures.failure("channel_not_found"))
        await expectEqual(bed.reader.names([channel], for: module), .success([]))
        expectEqual(bed.calls(.conversationsInfo).count, 1)
    }

    // A lookup that was on its way as the list came in, and says the channel is private or gone,
    // takes it out too. One that leaves out whether it's public hasn't said no, so it stays.
    @Test(arguments: Gone.allCases)
    func aLookupThatSaysNoTakesTheChannelOut(gone: Gone) async {
        let bed = await Bed()
        let all = listed(bed)
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsInfo, at: gate)
        bed.web.answer(.conversationsInfo, gone.reply)
        let naming = Task { await bed.reader.names([channel], for: module) }
        #expect(await gate.waitUntilHolding(1))
        await expectEqual(bed.reader.publicChannels(), .success(all))
        gate.openAll()
        await expectEqual(ended(naming), .success([]))
        await expectEqual(bed.reader.publicChannels(), .success(gone == .unsaid ? all : [all[1]]))
        expectEqual(bed.calls(.conversationsList).count, 1)
    }

    // Slack being down or slow, a sign-in or a scope it won't take, or a code Bifrost doesn't know
    // doesn't say this channel has gone, so the list keeps it.
    @Test func anyOtherFailureLeavesTheListAlone() async {
        let replies: [SlackReply] = [
            SlackFixtures.failure("internal_error"), SlackFixtures.failure("ratelimited"),
            SlackFixtures.failure("invalid_auth"), SlackFixtures.failure("missing_scope"),
            SlackFixtures.failure("a_later_code"), .failed(503), .offline, .tooLarge,
        ]
        for reply in replies {
            let bed = await Bed()
            let all = listed(bed)
            await expectEqual(bed.reader.publicChannels(), .success(all))
            bed.web.always(.conversationsHistory, reply)
            let reading = bed.ask()
            #expect(await waitUntil { !bed.calls().isEmpty })
            bed.clock.advance(by: .seconds(10))
            _ = await ended(reading)
            await expectEqual(bed.reader.publicChannels(), .success(all), "\(reply)")
            expectEqual(bed.calls(.conversationsList).count, 1)
        }
    }

    // A list that was on its way when Slack refused a channel leaves it out as well, and the next
    // one Slack is asked for has it again.
    @Test func aLateListDoesntBringARefusedChannelBack() async {
        let bed = await Bed()
        let all = listed(bed)
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsList, at: gate)
        bed.web.answer(.conversationsHistory, SlackFixtures.failure("channel_not_found"))
        let listing = Task { await bed.reader.publicChannels() }
        #expect(await gate.waitUntilHolding(1))
        await expectEqual(bed.history(), .failure(.slack("channel_not_found")))
        gate.openAll()
        await expectEqual(ended(listing), .success([all[1]]))
        await expectEqual(bed.reader.names([channel], for: module), .success([]))
        bed.clock.advance(by: .seconds(600))
        await expectEqual(bed.reader.publicChannels(), .success(all))
        #expect(bed.calls(.conversationsInfo).isEmpty)
    }

    // A read that works again puts the channel back in the list, with no new one.
    @Test func aChannelThatCanBeReadAgainIsBackInTheList() async {
        let bed = await Bed()
        let all = listed(bed)
        bed.web.answer(
            .conversationsHistory, SlackFixtures.failure("channel_not_found"), newest(2, from: 2))
        await expectEqual(bed.reader.publicChannels(), .success(all))
        _ = await bed.history()
        await expectEqual(bed.reader.publicChannels(), .success([all[1]]))
        bed.clock.advance(by: .seconds(60))
        expectEqual(numbers(page(await bed.history())), [2, 1])
        await expectEqual(bed.reader.publicChannels(), .success(all))
        expectEqual(bed.calls(.conversationsList).count, 1)
    }

    // A refusal belongs to the workspace it came from. One from before a Disconnect, or that lands
    // after it, takes nothing out of the next workspace's list.
    @Test(arguments: [false, true])
    func aRefusalStaysWithItsWorkspace(late: Bool) async {
        let bed = await Bed()
        let all = listed(bed)
        let gate = TestGate()
        defer { gate.openAll() }
        if late { bed.web.hold(.conversationsHistory, at: gate) }
        bed.web.answer(.conversationsHistory, SlackFixtures.failure("channel_not_found"))
        let reading = bed.ask()
        if late {
            #expect(await gate.waitUntilHolding(1))
        } else {
            _ = await ended(reading)
        }
        await bed.reader.disconnected()
        let next = ReaderMark(stops: 0, leaves: 0, connections: 1, workspace: "T0EXAMPLE2")
        await expectEqual(bed.reader.publicChannels(seen: next), .success(all))
        gate.openAll()
        _ = await ended(reading)
        #expect(await readerSettles(bed.reader))
        await expectEqual(bed.reader.publicChannels(seen: next), .success(all))
    }

    // A user named by a message held is looked up once an hour, and anyone else isn't looked up.
    @Test func aUserIsLookedUpOnceAnHour() async {
        let bed = await Bed()
        bed.web.always(
            .conversationsHistory,
            SlackFixtures.page([SlackFixtures.message(1, text: "For <@U0EXAMPLE3|user-a>.")]))
        bed.web.answer(
            .usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-c"),
            SlackFixtures.user("U0EXAMPLE3", display: "user-a"),
            SlackFixtures.user(SlackFixtures.author, display: "user-c again"))
        _ = await bed.history()
        await expectEqual(bed.reader.user(SlackFixtures.author, for: module), .success("user-c"))
        await expectEqual(bed.reader.user(SlackFixtures.author, for: module), .success("user-c"))
        bed.clock.advance(by: .seconds(1))
        await expectEqual(bed.reader.user("U0EXAMPLE3", for: module), .success("user-a"))
        await expectEqual(bed.reader.user("U0EXAMPLE9", for: module), .success(nil))
        expectEqual(
            bed.calls(.usersInfo).map(\.args),
            [["user": SlackFixtures.author], ["user": "U0EXAMPLE3"]])
        // Asked again every 20 minutes so the channel stays, the name is looked up again after
        // an hour.
        for _ in 0..<3 {
            bed.clock.advance(by: .seconds(20 * 60))
            _ = await bed.history()
        }
        await expectEqual(
            bed.reader.user(SlackFixtures.author, for: module), .success("user-c again"))
        expectEqual(bed.calls(.usersInfo).count, 3)
    }

    // A name that comes after its ask has given up sends the update for the channels that name
    // the user, so the module asks again and has it.
    @Test func aLateNameSendsTheUpdate() async {
        let bed = await Bed()
        bed.web.answer(.conversationsHistory, newest(1, from: 1))
        bed.web.answer(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-c"))
        _ = await bed.history()
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.usersInfo, at: gate)
        let name = Task { await bed.reader.user(SlackFixtures.author, for: module) }
        #expect(await gate.waitUntilHolding(1))
        bed.clock.advance(by: .seconds(10))
        await expectEqual(ended(name), .success(nil))
        expectEqual(bed.updates.values, [[channel]])
        gate.openAll()
        await eventually("the update") { bed.updates.values == [[channel], [channel]] }
        await expectEqual(bed.reader.user(SlackFixtures.author, for: module), .success("user-c"))
    }

    // A thread is read only for a parent the reader holds in that channel with replies, as the
    // parent and then its replies, oldest first.
    @Test func aThreadIsReadOnlyForAParentItHolds() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(5, replies: 2)
        bed.web.answer(
            .conversationsHistory, SlackFixtures.page([SlackFixtures.message(6), parent]))
        bed.web.answer(
            .conversationsReplies,
            SlackFixtures.page([
                parent, SlackFixtures.message(7, thread: SlackFixtures.ts(5)),
                SlackFixtures.message(8, thread: SlackFixtures.ts(5)),
            ]))
        let early = await bed.reader.thread(channel, ts: SlackFixtures.ts(5), for: module)
        expectEqual(early, .failure(.notSeen))
        _ = await bed.history()
        for ts in [SlackFixtures.ts(6), SlackFixtures.ts(9), "../C0"] {
            await expectEqual(bed.reader.thread(channel, ts: ts, for: module), .failure(.notSeen))
            await expectEqual(bed.reader.thread(other, ts: ts, for: module), .failure(.notSeen))
        }
        #expect(bed.calls(.conversationsReplies).isEmpty)
        let thread = page(await bed.reader.thread(channel, ts: SlackFixtures.ts(5), for: module))
        expectEqual(numbers(thread), [5, 7, 8])
        expectEqual(thread?.pending, false)
        expectEqual(
            bed.calls(.conversationsReplies).first?.args,
            ["channel": channel, "ts": SlackFixtures.ts(5), "limit": "15"])
        expectEqual(bed.updates.values, [[channel], [channel]])
    }

    // A module that asks for 1,000 threads or users it hasn't seen gets nothing from Slack, and
    // one that asks for more channels than its share of a queue gets pending for the rest, with
    // no fetch queued for them.
    @Test func aModuleCantQueueMoreThanItsCap() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await bed.history()
        for n in 0..<1_000 {
            let ts = String(format: "1700%06d.000000", n)
            await expectEqual(bed.reader.thread(channel, ts: ts, for: module), .failure(.notSeen))
            let id = String(format: "U%09d", n)
            await expectEqual(bed.reader.user(id, for: module), .success(nil))
        }
        #expect(bed.calls(.conversationsReplies).isEmpty && bed.calls(.usersInfo).isEmpty)
        let more = (1...25).map { String(format: "C%010d", $0) }
        for id in more { expectEqual(page(await bed.history(id))?.pending, true) }
        // Another module has a share of its own.
        expectEqual(page(await bed.history(more[24], for: "example-owner.other"))?.pending, true)
        for count in 1...21 { await bed.after(count, advance: 60) }
        await eventually("the last call") { bed.calls().count == 22 }
        bed.clock.advance(by: .seconds(600))
        await bed.settled()
        expectEqual(bed.asked(), [channel] + more.prefix(20) + [more[24]])
    }

    // MARK: Task 5 review fixes

    // Important 1: a page's span reaches down to a join at its bottom, so a message deleted just
    // above it goes.
    @Test func aDeletionAboveAJoinAtAPagesBottomGoes() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory,
            SlackFixtures.page([5, 4, 2, 1].map { SlackFixtures.message($0) }),
            SlackFixtures.page(
                [
                    SlackFixtures.message(6), SlackFixtures.message(5),
                    SlackFixtures.message(3, subtype: "channel_join"),
                ], more: "Y3Vyc29yMQ=="))
        expectEqual(numbers(page(await bed.history())), [5, 4, 2, 1])
        bed.clock.advance(by: .seconds(60))
        expectEqual(numbers(page(await bed.history())), [6, 5, 2, 1])
    }

    // Minor 3: the reader holds at most its cap of threads, and the one asked about longest ago
    // makes room, along with any fetch of its that waits. An ask still waiting on it hears
    // pending, so the module asks again rather than reading that the thread has no replies.
    @Test func theThreadsKeptAreCapped() async {
        let bed = await Bed(threadsKept: 2)
        let parents = (1...3).reversed().map { SlackFixtures.message($0, replies: 1) }
        bed.web.always(.conversationsHistory, SlackFixtures.page(parents))
        bed.web.always(.conversationsReplies, SlackFixtures.page([parents[2]]))
        _ = await bed.history()
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsReplies, at: gate)
        func thread(_ n: Int) async -> SlackPage? {
            page(await bed.reader.thread(channel, ts: SlackFixtures.ts(n), for: module))
        }
        let first = Task { await thread(1) }
        #expect(await gate.waitUntilHolding(1))
        bed.clock.advance(by: .seconds(1))
        await expectEqual(thread(2)?.pending, true)
        bed.clock.advance(by: .seconds(1))
        await expectEqual(thread(3)?.pending, true)
        gate.openAll()
        await expectEqual(ended(first), SlackPage(messages: [], fetchedAt: nil, pending: true))
        // The two threads kept still have their fetches, a minute apart.
        bed.clock.advance(by: .seconds(60))
        await bed.after(2, .conversationsReplies, advance: 60)
        await eventually("the third call") { bed.calls(.conversationsReplies).count == 3 }
        await bed.settled()
        let asked = bed.calls(.conversationsReplies).map { $0.args["ts"] ?? "" }
        expectEqual(asked, (1...3).map(SlackFixtures.ts))
    }

    // Minor 3: the reader holds at most its cap of users, and the oldest lookup makes room, so
    // that user is looked up again and the newest isn't.
    @Test func theUsersKeptAreCapped() async {
        let bed = await Bed(usersKept: 2)
        let ids = ["U0EXAMPLE3", "U0EXAMPLE4", "U0EXAMPLE5"]
        let messages = ids.enumerated().map {
            SlackFixtures.message($0.offset + 1, user: $0.element)
        }
        bed.web.always(.conversationsHistory, SlackFixtures.page(messages))
        bed.web.always(.usersInfo, SlackFixtures.user(ids[0], display: "user-a"))
        _ = await bed.history()
        for id in ids {
            await expectEqual(bed.reader.user(id, for: module), .success("user-a"))
            bed.clock.advance(by: .seconds(1))
        }
        await expectEqual(bed.reader.user(ids[2], for: module), .success("user-a"))
        await expectEqual(bed.reader.user(ids[0], for: module), .success("user-a"))
        expectEqual(bed.calls(.usersInfo).map { $0.args["user"] ?? "" }, ids + [ids[0]])
    }

    // Minor 4 (R4b): a module can only look up a user that a message it read itself names, not
    // one from another module's channel.
    @Test func aUserIsLookedUpOnlyFromTheModulesOwnReads() async {
        let bed = await Bed()
        let otherModule = "example-owner.other"
        bed.web.answer(
            .conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]),
            SlackFixtures.page([SlackFixtures.message(2, user: "U0EXAMPLE3")]))
        bed.web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-c"))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(60))
        _ = await bed.history(other, for: otherModule)
        await expectEqual(bed.reader.user(SlackFixtures.author, for: otherModule), .success(nil))
        #expect(bed.calls(.usersInfo).isEmpty)
        await expectEqual(bed.reader.user(SlackFixtures.author, for: module), .success("user-c"))
        expectEqual(bed.calls(.usersInfo).count, 1)
    }

    // Minor 6: the channel list fails as rate limited once it has waited 30 s, and its fetch
    // stops at Slack's next ask to slow down, as nobody waits for it any more. Minor 5: the
    // waiting line went out once in that minute.
    @Test func theChannelListGivesUpAfterThirtySeconds() async {
        let bed = await Bed()
        bed.web.always(.conversationsList, .rateLimited(.seconds(20)))
        let list = Task { await bed.reader.publicChannels() }
        await bed.after(1, .conversationsList, advance: 20)
        await eventually("the second call") { bed.calls(.conversationsList).count == 2 }
        bed.clock.advance(by: .seconds(10))
        await expectEqual(ended(list), .failure(.rateLimited(.seconds(30))))
        bed.clock.advance(by: .seconds(10))
        await eventually("the third call") { bed.calls(.conversationsList).count == 3 }
        await bed.settled()
        bed.clock.advance(by: .seconds(600))
        expectEqual(bed.calls(.conversationsList).count, 3)
        expectEqual(
            bed.lines.values,
            [
                "Slack: conversations.list is waiting 20 s, as Slack asked Bifrost to slow down."
            ])
    }

    // MARK: A channel Slack won't give Bifrost any more

    // When Slack refuses a channel that was public, its messages, its threads and the people who
    // wrote there go at once. An ask that's then answered pending gives none of them, a thread
    // of it isn't one the reader has seen, and nobody in it can be looked up. A code Bifrost
    // doesn't know counts as a refusal.
    @Test(arguments: ["channel_not_found", "a_code_nobody_knows"])
    func aRefusedChannelsMessagesGo(_ code: String) async {
        let bed = await Bed()
        let parent = SlackFixtures.message(2, replies: 1)
        bed.web.answer(
            .conversationsHistory, SlackFixtures.page([parent, SlackFixtures.message(1)]),
            SlackFixtures.failure(code), SlackFixtures.page([]))
        bed.web.answer(
            .conversationsReplies,
            SlackFixtures.page([parent, SlackFixtures.message(3, thread: SlackFixtures.ts(2))]))
        bed.web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
        expectEqual(numbers(page(await bed.history())), [2, 1])
        let thread = await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
        expectEqual(numbers(page(thread)), [2, 3])
        await expectEqual(bed.reader.user(SlackFixtures.author, for: module), .success("user-a"))
        bed.clock.advance(by: .seconds(60))
        await expectEqual(bed.history(), .failure(.slack(code)))
        await expectEqual(bed.reader.cachedCount(channel), 0)
        // What was held has changed, so the modules that read it hear to ask again.
        expectEqual(bed.updates.values, [[channel], [channel], [channel]])
        // Until it's due again the ask gets the refusal, with no read.
        bed.clock.advance(by: .seconds(59))
        await expectEqual(bed.history(), .failure(.slack(code)))
        expectEqual(bed.calls().count, 2)
        bed.clock.advance(by: .seconds(1))
        // Another channel takes the minute's read, so this one has to wait its turn.
        _ = await bed.history(other)
        await expectEqual(
            bed.history(),
            .success(SlackPage(messages: [], fetchedAt: nil, pending: true)))
        let again = await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
        // A thread of a channel that's gone says so as well, until the channel has been read.
        let gone = code == "channel_not_found"
        expectEqual(again, .failure(gone ? .slack(code) : .notSeen))
        await expectEqual(bed.reader.user(SlackFixtures.author, for: module), .success(nil))
        expectEqual(bed.calls(.conversationsReplies).count, 1)
    }

    // Slack being down, slow or asking for a new sign-in says nothing about the channel, so what
    // the reader holds stays. The same with no network is in aReadWithoutANetworkIsTriedAgain, as
    // that fails only after its tries.
    @Test func aPassingFailureKeepsTheMessages() async {
        let replies: [SlackReply] = [
            SlackFixtures.failure("internal_error"), SlackFixtures.failure("fatal_error"),
            SlackFixtures.failure("service_unavailable"),
            SlackFixtures.failure("request_timeout"), SlackFixtures.failure("invalid_auth"),
            .failed(503), .tooLarge,
        ]
        for reply in replies {
            let bed = await Bed()
            bed.web.answer(.conversationsHistory, newest(2, from: 2), reply)
            // The one more try an invalid_auth gets fails the same way.
            bed.web.always(.conversationsHistory, reply)
            _ = await bed.history()
            bed.clock.advance(by: .seconds(60))
            guard case .failure = await bed.history() else {
                Issue.record("\(reply) didn't fail the read.")
                continue
            }
            await expectEqual(bed.reader.cachedCount(channel), 2, "\(reply)")
        }
    }

    // A thread's read that Slack refuses takes the whole channel with it, and the channel's next
    // ask gets the refusal until it's due again. A thread Slack no longer has only takes itself.
    @Test func aRefusedThreadTakesItsChannel() async {
        for (code, left) in [("channel_not_found", 0), ("thread_not_found", 2)] {
            let bed = await Bed()
            let parent = SlackFixtures.message(2, replies: 1)
            bed.web.answer(
                .conversationsHistory, SlackFixtures.page([parent, SlackFixtures.message(1)]))
            bed.web.answer(
                .conversationsReplies,
                SlackFixtures.page([
                    parent,
                    SlackFixtures.message(3, user: "U0EXAMPLE3", thread: SlackFixtures.ts(2)),
                ]), SlackFixtures.failure(code))
            bed.web.always(.usersInfo, SlackFixtures.user("U0EXAMPLE3", display: "user-c"))
            _ = await bed.history()
            _ = await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
            bed.clock.advance(by: .seconds(60))
            let refused = await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
            expectEqual(refused, .failure(.slack(code)))
            await expectEqual(bed.reader.cachedCount(channel), left, "\(code)")
            // The one who only wrote in the thread goes with it either way.
            await expectEqual(bed.reader.user("U0EXAMPLE3", for: module), .success(nil), "\(code)")
            guard left == 0 else { continue }
            await expectEqual(bed.history(), .failure(.slack(code)))
            expectEqual(bed.calls().count, 1)
        }
    }

    // Slack can give a thread's first page and then say it doesn't have the thread. The module
    // hears so once, and its asks get that answer until the read is due again, so one that asks on
    // every update doesn't have Bifrost read the thread from the start over and over.
    @Test func aThreadThatGoesPartWayIsntReadAgainOnTheUpdate() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(2, replies: 30)
        bed.web.answer(.conversationsHistory, SlackFixtures.page([parent]))
        let first = SlackFixtures.page(
            [parent, SlackFixtures.message(3, thread: SlackFixtures.ts(2))], more: "dGhyZWFkMQ==")
        let gone = SlackFixtures.failure("thread_not_found")
        bed.web.answer(.conversationsReplies, first, gone, first, gone)
        func thread() async -> Result<SlackPage, SlackProblem> {
            await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
        }
        _ = await bed.history()
        expectEqual(page(await thread())?.pending, true)
        let updates = bed.updates.values.count
        bed.clock.advance(by: .seconds(60))
        await eventually("the update") { bed.updates.values.count == updates + 1 }
        await bed.settled()
        await expectEqual(thread(), .failure(.slack("thread_not_found")))
        bed.clock.advance(by: .seconds(59))
        await expectEqual(thread(), .failure(.slack("thread_not_found")))
        expectEqual(bed.calls(.conversationsReplies).count, 2)
        await expectEqual(bed.reader.cachedCount(channel), 1)
    }

    // A cursor Slack won't take any more is about the page and not the channel, so the messages
    // stay with the gap in them, and the ask the update wakes is answered from memory.
    @Test func aCursorThatRanOutKeepsTheMessages() async {
        let bed = await Bed(budget: .ownApp)
        bed.web.answer(
            .conversationsHistory, newest(5, from: 5),
            newest(5, from: 100, more: "Y3Vyc29yMQ=="), SlackFixtures.failure("invalid_cursor"))
        _ = await bed.history()
        bed.clock.advance(by: .seconds(10))
        expectEqual(page(await bed.history())?.pending, true)
        let updates = bed.updates.values.count
        bed.clock.advance(by: .seconds(2))
        await eventually("the update") { bed.updates.values.count == updates + 1 }
        await bed.settled()
        let answer = page(await bed.history())
        expectEqual(numbers(answer), [100, 99, 98, 97, 96, 5, 4, 3, 2, 1])
        expectEqual(answer?.pending, false)
        expectEqual(bed.calls().count, 3)
        await eventually("the record") {
            bed.lines.values == ["Slack's answer was invalid_cursor."]
        }
    }

    // What Slack says of a channel it doesn't call public, and the line that goes with it.
    enum Gone: CaseIterable {
        case isPrivate, unsaid, missing

        var reply: SlackReply {
            var object = SlackFixtures.channelObject(
                SlackFixtures.channel, name: "general", isPrivate: self == .isPrivate)
            if self == .unsaid { object["is_private"] = nil }
            return self == .missing
                ? SlackFixtures.failure("channel_not_found") : SlackFixtures.info(object)
        }

        var line: String {
            self == .unsaid
                ? "Slack: stopped reading a channel, as Slack didn't say if it's public."
                : "Slack: stopped reading a channel, as it's gone or isn't public any more."
        }
    }

    // A chosen channel that a lookup stops the reads of says why in the Event log, once however
    // often it's read or looked up again, with no name or id, and again only if Slack has called
    // it public in between.
    @Test(arguments: Gone.allCases)
    func aChannelThatGoesQuietSaysSoOnce(gone: Gone) async {
        let bed = await Bed()
        let general = SlackChannel(id: channel, name: "general")
        let shown = SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general"))
        bed.web.answer(.conversationsInfo, gone.reply, gone.reply, shown, gone.reply)
        for asked in 1...2 {
            await expectEqual(bed.reader.names([channel], for: module), .success([]))
            for _ in 0..<3 {
                await expectEqual(bed.history(), .failure(.slack("not_public")))
            }
            expectEqual(bed.calls(.conversationsInfo).count, asked)
            expectEqual(bed.lines.values, [gone.line])
            bed.clock.advance(by: .seconds(3_600))
        }
        await expectEqual(bed.reader.names([channel], for: module), .success([general]))
        bed.clock.advance(by: .seconds(3_600))
        await expectEqual(bed.reader.names([channel], for: module), .success([]))
        expectEqual(bed.lines.values, [gone.line, gone.line])
        #expect(bed.calls().isEmpty)
    }

    // The picker's list can take minutes, so a lookup made while it was on its way knows better:
    // a channel it found private stays out of the list and unread when the list lands.
    @Test func aListDoesntUndoANewerLookup() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, newest(1, from: 1))
        bed.web.answer(
            .conversationsList,
            SlackFixtures.list([
                SlackFixtures.channelObject(channel, name: "general"),
                SlackFixtures.channelObject(other, name: "random"),
            ]))
        bed.web.answer(.conversationsInfo, Gone.isPrivate.reply)
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsList, at: gate)
        let listing = Task { await bed.reader.publicChannels() }
        #expect(await gate.waitUntilHolding(1))
        await expectEqual(bed.reader.names([channel], for: module), .success([]))
        gate.openAll()
        let random = SlackChannel(id: other, name: "random")
        await expectEqual(ended(listing), .success([random]))
        await expectEqual(bed.history(), .failure(.slack("not_public")))
        await expectEqual(bed.reader.names([channel, other], for: module), .success([random]))
        #expect(bed.calls().isEmpty)
    }

    // A lookup that says a channel isn't public drops what the reader held for it, and a read of
    // it is refused with no request, until the picker's list has it as public again.
    @Test func aChannelALookupFindsPrivateIsReadNoMore() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(2, replies: 1)
        bed.web.always(.conversationsHistory, SlackFixtures.page([parent]))
        bed.web.answer(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "a", isPrivate: true)))
        bed.web.answer(
            .conversationsList,
            SlackFixtures.list([SlackFixtures.channelObject(channel, name: "general")]))
        bed.web.always(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-a"))
        expectEqual(numbers(page(await bed.history())), [2])
        await expectEqual(bed.reader.names([channel], for: module), .success([]))
        await expectEqual(bed.reader.cachedCount(channel), 0)
        expectEqual(bed.updates.values, [[channel], [channel]])
        for _ in 0..<3 {
            await expectEqual(bed.history(), .failure(.slack("not_public")))
            let thread = await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
            expectEqual(thread, .failure(.slack("not_public")))
            await expectEqual(bed.reader.user(SlackFixtures.author, for: module), .success(nil))
            bed.clock.advance(by: .seconds(60))
        }
        expectEqual(bed.calls().count, 1)
        #expect(bed.calls(.conversationsReplies).isEmpty && bed.calls(.usersInfo).isEmpty)
        let general = SlackChannel(id: channel, name: "general")
        await expectEqual(bed.reader.publicChannels(), .success([general]))
        expectEqual(numbers(page(await bed.history())), [2])
    }

    // A read that's on its way to Slack, or waiting its turn, when a lookup finds the channel
    // private keeps nothing and makes no request, and the module that was answered pending hears
    // to ask again.
    @Test func aLookupDropsTheReadsUnderWay() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, newest(2, from: 2))
        let hidden = { (id: String) in
            SlackFixtures.info(SlackFixtures.channelObject(id, name: "a", isPrivate: true))
        }
        bed.web.answer(.conversationsInfo, hidden(channel), hidden(other))
        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsHistory, at: gate)
        let reading = bed.ask()
        #expect(await gate.waitUntilHolding(1))
        expectEqual(page(await bed.history(other))?.pending, true)
        await expectEqual(bed.reader.names([channel], for: module), .success([]))
        bed.clock.advance(by: .seconds(2))
        await expectEqual(bed.reader.names([other], for: module), .success([]))
        gate.openAll()
        await expectEqual(ended(reading), .failure(.slack("not_public")))
        await expectEqual(bed.reader.cachedCount(channel), 0)
        expectEqual(bed.updates.values, [[other]])
        bed.clock.advance(by: .seconds(120))
        await bed.settled()
        expectEqual(bed.asked(), [channel])
    }

    // A thread's ask that was waiting for the budget when its channel turned out private isn't
    // sent either.
    @Test func aThreadWaitingAsItsChannelGoesIsntRead() async {
        let bed = await Bed()
        bed.web.answer(
            .conversationsHistory, SlackFixtures.page([SlackFixtures.message(2, replies: 1)]))
        bed.web.answer(
            .conversationsInfo,
            SlackFixtures.info(SlackFixtures.channelObject(channel, name: "a", isPrivate: true)))
        _ = await bed.history()
        let gate = TestGate()
        defer { gate.openAll() }
        bed.tokens.holdBudget(at: gate)
        let reading = Task {
            await bed.reader.thread(channel, ts: SlackFixtures.ts(2), for: module)
        }
        #expect(await gate.waitUntilHolding(1))
        bed.tokens.holdBudget(at: nil)
        await expectEqual(bed.reader.names([channel], for: module), .success([]))
        gate.openAll()
        await expectEqual(ended(reading), .failure(.slack("not_public")))
        #expect(bed.calls(.conversationsReplies).isEmpty)
    }

    // MARK: Modules and Disconnect

    // A module's waiting fetch goes when it stops, unless another module asked for it too, and
    // what only it asked about goes a minute later. A fetch on its way keeps nothing it brings.
    @Test func aStoppedModulesQueuedFetchIsDropped() async {
        let bed = await Bed()
        let otherModule = "example-owner.other"
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await bed.history()
        _ = await bed.history(other)
        _ = await bed.history("C0EXAMPLE03", for: otherModule)
        _ = await bed.history("C0EXAMPLE03")
        await bed.reader.moduleStopped(module)
        bed.clock.advance(by: .seconds(60))
        await eventually("the other module's fetch") { bed.calls().count == 2 }
        await eventually("the drop") { await bed.reader.cachedCount(channel) == 0 }
        bed.clock.advance(by: .seconds(600))
        await bed.settled()
        expectEqual(bed.asked(), [channel, "C0EXAMPLE03"])
        await expectEqual(bed.reader.cachedCount("C0EXAMPLE03"), 1)

        let gate = TestGate()
        defer { gate.openAll() }
        bed.web.hold(.conversationsHistory, at: gate)
        let held = Task { await bed.reader.history(other, limit: 30, for: "example-owner.third") }
        #expect(await gate.waitUntilHolding(1))
        await bed.reader.moduleStopped("example-owner.third")
        gate.openAll()
        _ = await ended(held)
        await expectEqual(bed.reader.cachedCount(other), 0)
    }

    // An ask that's waiting for the budget when its module stops keeps nothing and fetches
    // nothing, so a stop can't be undone by an ask that was already inside the reader. A history
    // or thread ask that's waiting when its module leaves the channel goes the same way, even
    // when the channel's ticked again before the budget comes, and each says which dropped it.
    @Test func aStopWhileAnAskWaitsLeavesNothingOfIt() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let gate = TestGate()
        defer { gate.openAll() }
        bed.tokens.holdBudget(at: gate)
        let asking = bed.ask()
        #expect(await gate.waitUntilHolding(1))
        await bed.reader.moduleStopped(module)
        gate.openAll()
        await expectEqual(ended(asking), .failure(.moduleStopped))
        bed.clock.advance(by: .seconds(61))
        await bed.settled()
        #expect(bed.calls().isEmpty)
        await expectEqual(bed.reader.cachedCount(channel), 0)

        let leaving = await Bed()
        leaving.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let left = TestGate()
        defer { left.openAll() }
        leaving.tokens.holdBudget(at: left)
        let leavingAsk = leaving.ask()
        #expect(await left.waitUntilHolding(1))
        await leaving.reader.moduleLeft(module, channels: [channel])
        left.openAll()
        await expectEqual(ended(leavingAsk), .failure(.channelLeft))
        leaving.clock.advance(by: .seconds(61))
        await leaving.settled()
        #expect(leaving.calls().isEmpty)

        let threads = await Bed()
        let parent = SlackFixtures.message(5, replies: 1)
        threads.web.always(.conversationsHistory, SlackFixtures.page([parent]))
        threads.web.always(
            .conversationsReplies,
            SlackFixtures.page([parent, SlackFixtures.message(6, thread: SlackFixtures.ts(5))]))
        _ = await threads.history(for: "example-owner.other")
        let held = TestGate()
        defer { held.openAll() }
        threads.tokens.holdBudget(at: held)
        let reading = Task {
            await threads.reader.thread(channel, ts: SlackFixtures.ts(5), for: module)
        }
        #expect(await held.waitUntilHolding(1))
        await threads.reader.moduleLeft(module, channels: [channel])
        held.openAll()
        await expectEqual(ended(reading), .failure(.channelLeft))
        threads.clock.advance(by: .seconds(61))
        await threads.settled()
        #expect(threads.calls(.conversationsReplies).isEmpty)
    }

    // A module that leaves a channel drops its waiting history fetch there, so nothing reaches
    // Slack for it once the budget allows, and the next channel's fetch takes its turn.
    @Test func aLeftChannelsQueuedFetchIsDropped() async {
        let bed = await Bed()
        let third = "C0EXAMPLE03"
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await bed.history()
        expectEqual(page(await bed.history(other))?.pending, true)
        expectEqual(page(await bed.history(third))?.pending, true)
        await bed.reader.moduleLeft(module, channels: [other])
        bed.clock.advance(by: .seconds(60))
        await eventually("the third channel's fetch") { bed.calls().count == 2 }
        bed.clock.advance(by: .seconds(600))
        await bed.settled()
        expectEqual(bed.asked(), [channel, third])
        await expectEqual(bed.reader.cachedCount(other), 0)
    }

    // 1D M2: a stop that reaches the reader before an ask the service checked earlier refuses
    // it, as the ask's mark is older than the stop, so nothing is queued and nothing reaches
    // Slack, for history and for a thread whose parent the reader still holds. An ask whose mark
    // counts the stop, as the next run's does, is answered as ever.
    @Test func aStopThatReachesTheReaderFirstRefusesTheAsk() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(5, replies: 1)
        bed.web.always(.conversationsHistory, SlackFixtures.page([parent]))
        bed.web.always(
            .conversationsReplies,
            SlackFixtures.page([parent, SlackFixtures.message(6, thread: SlackFixtures.ts(5))]))
        let before = ReaderMark(stops: 0, leaves: 0, connections: 0)
        _ = await bed.reader.history(channel, limit: 30, for: module, seen: before)
        bed.clock.advance(by: .seconds(61))
        await bed.reader.moduleStopped(module)
        let history = await bed.reader.history(other, limit: 30, for: module, seen: before)
        expectEqual(history, .failure(.moduleStopped))
        let thread = await bed.reader.thread(
            channel, ts: SlackFixtures.ts(5), for: module, seen: before)
        expectEqual(thread, .failure(.moduleStopped))
        bed.clock.advance(by: .seconds(61))
        await bed.settled()
        expectEqual(bed.asked(), [channel])
        #expect(bed.calls(.conversationsReplies).isEmpty)

        let after = ReaderMark(stops: 1, leaves: 0, connections: 0)
        let next = await bed.reader.history(other, limit: 30, for: module, seen: after)
        expectEqual(numbers(page(next)), [5])
        expectEqual(bed.asked(), [channel, other])
    }

    // A leave that reaches the reader before an ask for that channel the service checked earlier
    // refuses it the same way, for history and for a thread, and nothing reaches Slack.
    @Test func aLeaveThatReachesTheReaderFirstRefusesTheAsk() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(5, replies: 1)
        bed.web.always(.conversationsHistory, SlackFixtures.page([parent]))
        bed.web.always(
            .conversationsReplies,
            SlackFixtures.page([parent, SlackFixtures.message(6, thread: SlackFixtures.ts(5))]))
        let before = ReaderMark(stops: 0, leaves: 0, connections: 0)
        _ = await bed.reader.history(channel, limit: 30, for: module, seen: before)
        // The read is due again, so only the mark keeps the reader from reading the channel.
        bed.clock.advance(by: .seconds(61))
        await bed.reader.moduleLeft(module, channels: [channel])
        let history = await bed.reader.history(channel, limit: 30, for: module, seen: before)
        expectEqual(history, .failure(.channelLeft))
        let thread = await bed.reader.thread(
            channel, ts: SlackFixtures.ts(5), for: module, seen: before)
        expectEqual(thread, .failure(.channelLeft))
        await bed.settled()
        expectEqual(bed.asked(), [channel])
        #expect(bed.calls(.conversationsReplies).isEmpty)
    }

    // An ask the service checked before a Disconnect or a sign-out can reach the reader once it's
    // over and another workspace is connected, where the same channel id could be somebody else's.
    // Its mark is older than the Disconnect, so every kind of ask is refused with nothing queued
    // and nothing sent to Slack, while one checked after it is answered as ever.
    @Test func aDisconnectRefusesEveryAskCheckedBeforeIt() async {
        let bed = await Bed()
        let parent = SlackFixtures.message(5, replies: 1)
        bed.web.always(.conversationsHistory, SlackFixtures.page([parent]))
        let general = SlackFixtures.channelObject(channel, name: "general")
        bed.web.always(.conversationsList, SlackFixtures.list([general]))
        let reader = bed.reader
        await reader.disconnected()
        await expectEqual(
            reader.history(channel, limit: 30, for: module, seen: fresh),
            .failure(.notConnected))
        await expectEqual(
            reader.names([channel], for: module, seen: fresh), .failure(.notConnected))
        await expectEqual(reader.publicChannels(seen: fresh), .failure(.notConnected))
        await bed.settled()
        #expect(bed.web.calls.isEmpty)

        // The reader holds the parent and its author now, from the workspace that's connected, so
        // only the mark refuses a thread or a user checked before.
        let after = ReaderMark(stops: 0, leaves: 0, connections: 1)
        let read = await reader.history(channel, limit: 30, for: module, seen: after)
        expectEqual(numbers(page(read)), [5])
        await expectEqual(
            reader.thread(channel, ts: SlackFixtures.ts(5), for: module, seen: fresh),
            .failure(.notConnected))
        await expectEqual(
            reader.user(SlackFixtures.author, for: module, seen: fresh),
            .failure(.notConnected))
        await bed.settled()
        expectEqual(bed.web.calls.map(\.method), [.conversationsHistory])
        await expectEqual(
            reader.publicChannels(seen: after),
            .success([SlackChannel(id: channel, name: "general")]))
    }

    // R18: a leave refuses only asks for the channel the module left, so a read of a channel it
    // still has, checked before the leave reached the reader, is answered.
    @Test func aLeaveOfAnotherChannelDoesntRefuseTheAsk() async {
        let bed = await Bed()
        bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        await bed.reader.moduleLeft(module, channels: [other])
        let read = await bed.reader.history(
            channel, limit: 30, for: module, seen: fresh)
        expectEqual(numbers(page(read)), [1])
        expectEqual(bed.asked(), [channel])
    }

    // names and user take the mark for stops only, so a stop that reaches the reader before them
    // refuses them before any lookup, and once a mark counts it they're looked up as ever, with
    // nobody read since. A leave refuses neither: the service leaves a channel the module lost out
    // of its list, and the reader has let go of the people who wrote only there, so a user read
    // only in the channel left is nil with no lookup, while after a leave of another channel the
    // same user is found.
    @Test func namesAndUserTakeTheMarkForStopsOnly() async {
        let general = SlackChannel(id: channel, name: "general")
        let author = SlackFixtures.author
        let before = ReaderMark(stops: 0, leaves: 0, connections: 0)
        // A bed whose module has read the channel, so the reader has seen its author.
        func reading() async -> Bed {
            let bed = await Bed()
            bed.web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
            bed.web.always(
                .conversationsInfo,
                SlackFixtures.info(SlackFixtures.channelObject(channel, name: "general")))
            bed.web.always(.usersInfo, SlackFixtures.user(author, display: "user-c"))
            _ = await bed.reader.history(channel, limit: 30, for: module, seen: before)
            return bed
        }

        let stopped = await reading()
        await stopped.reader.moduleStopped(module)
        let names = await stopped.reader.names([channel], for: module, seen: before)
        expectEqual(names, .failure(.moduleStopped))
        let user = await stopped.reader.user(author, for: module, seen: before)
        expectEqual(user, .failure(.moduleStopped))
        await stopped.settled()
        #expect(stopped.calls(.conversationsInfo).isEmpty)
        #expect(stopped.calls(.usersInfo).isEmpty)
        let after = ReaderMark(stops: 1, leaves: 0, connections: 0)
        let named = await stopped.reader.names([channel], for: module, seen: after)
        expectEqual(named, .success([general]))
        let nobody = await stopped.reader.user(author, for: module, seen: after)
        expectEqual(nobody, .success(nil))
        expectEqual(stopped.calls(.conversationsInfo).count, 1)
        #expect(stopped.calls(.usersInfo).isEmpty)

        for lost in [other, channel] {
            let bed = await reading()
            await bed.reader.moduleLeft(module, channels: [lost])
            let names = await bed.reader.names([channel], for: module, seen: before)
            expectEqual(names, .success([general]), "\(lost)")
            let user = await bed.reader.user(author, for: module, seen: before)
            expectEqual(user, .success(lost == other ? "user-c" : nil), "\(lost)")
            expectEqual(bed.calls(.usersInfo).count, (lost == other ? 1 : 0), "\(lost)")
        }
    }

    // A fetch on its way to Slack when Slack disconnects brings nothing back and tells nobody,
    // and the account has the reader forget before it says Slack isn't connected.
    @Test func aFetchInFlightAtDisconnectLeavesNothing() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (account, web, clock) = try await connectedAccount(in: folder)
        let updates = Recorder<[String]>()
        let reader = SlackReader(
            tokens: account, web: web, clock: clock, now: { now }, log: { _ in })
        await reader.setOnUpdate { updates.record($0) }
        let stateAtForget = Recorder<SlackAccount.State>()
        account.onDisconnect = {
            await reader.forgetAll()
            stateAtForget.record(account.state)
        }
        let gate = TestGate()
        defer { gate.openAll() }
        web.hold(.conversationsHistory, at: gate)
        web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        let ask = Task { await reader.history(channel, limit: 30, for: module) }
        #expect(await gate.waitUntilHolding(1))
        await account.disconnect()
        await expectEqual(ended(ask), .failure(.notConnected))
        // An ask after Disconnect makes the channel's entry again while the old fetch is still
        // out, so only the generation keeps that fetch's page out of it.
        let again = await reader.history(channel, limit: 30, for: module)
        expectEqual(again, .success(SlackPage(messages: [], fetchedAt: nil, pending: true)))
        gate.openAll()
        // The new fetch waits out the history spacing, then finds Slack isn't connected.
        clock.advance(by: .seconds(60))
        await eventually("the reader's rest") { await reader.isIdle }
        await expectEqual(reader.cachedCount(channel), 0)
        #expect(updates.values.isEmpty)
        expectEqual(stateAtForget.values, [.connected(connection)])
        expectEqual(account.state, .notConnected(nil))
    }

    // An account connected through the user's own app gives that app's budget, so the reader
    // asks Slack for 100 messages a page and a second channel's fetch waits 1.2 s, not a minute.
    // One connected through Bifrost's app keeps the strict budget.
    @Test func theOwnAppKeepsItsLimits() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (account, web, clock) = try await connectedAccount(
            in: folder, clientID: "1234567890.9876543210")
        await expectEqual(account.budget(), .ownApp)
        let reader = SlackReader(
            tokens: account, web: web, clock: clock, now: { now }, log: { _ in })
        web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await reader.history(channel, limit: 30, for: module)
        let second = Task { await reader.history(other, limit: 30, for: module) }
        clock.advance(by: .milliseconds(1_200))
        await eventually("the second fetch") { web.calls(.conversationsHistory).count == 2 }
        _ = await ended(second)
        let calls = web.calls(.conversationsHistory)
        expectEqual(calls.map { $0.args["limit"] }, ["100", "100"])
        expectEqual(calls.map { $0.at ?? .seconds(-1) }, [.zero, .milliseconds(1_200)])
        await reader.stop()

        let bifrosts = try TemporaryFolder()
        defer { bifrosts.remove() }
        let (strict, _, _) = try await connectedAccount(in: bifrosts)
        await expectEqual(strict.budget(), .unlisted)
    }

    // A sign-out, from a refresh Slack refuses, has the reader forget as well.
    @Test func aSignOutForgetsToo() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (account, web, clock) = try await connectedAccount(in: folder, expiresIn: 200)
        let reader = SlackReader(
            tokens: account, web: web, clock: clock, now: { now }, log: { _ in })
        account.onDisconnect = { await reader.forgetAll() }
        web.answer(.oauthAccess, .body(SlackFixtures.refreshed(1)))
        web.always(.conversationsHistory, SlackFixtures.page([SlackFixtures.message(1)]))
        _ = await reader.history(channel, limit: 30, for: module)
        await expectEqual(reader.cachedCount(channel), 1)
        try await expire(account, web)
        await expectEqual(reader.cachedCount(channel), 0)
        expectEqual(account.state, .needsConnect(connection))
    }

    // An account and a reader on a test support folder read two channels, a thread and a user,
    // then Disconnect: no file under the folder holds any message's text or a user's name.
    @Test func noMessageTextReachesTheDisk() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let (account, web, clock) = try await connectedAccount(in: folder, clientID: "1.2")
        let reader = SlackReader(
            tokens: account, web: web, clock: clock, now: { now }, log: { _ in })
        account.onDisconnect = { await reader.forgetAll() }
        let texts = ["Lunch plans in the usual place.", "The build is green again.", "A reply."]
        let parent = SlackFixtures.message(2, text: texts[1], replies: 1)
        web.answer(
            .conversationsHistory, SlackFixtures.page([SlackFixtures.message(1, text: texts[0])]),
            SlackFixtures.page([parent]))
        web.answer(
            .conversationsReplies,
            SlackFixtures.page([parent, SlackFixtures.message(3, text: texts[2])]))
        web.answer(.usersInfo, SlackFixtures.user(SlackFixtures.author, display: "user-d"))
        _ = await reader.history(channel, limit: 30, for: module)
        clock.advance(by: .seconds(2))
        _ = await reader.history(other, limit: 30, for: module)
        clock.advance(by: .seconds(2))
        let thread = page(await reader.thread(other, ts: SlackFixtures.ts(2), for: module))
        expectEqual(numbers(thread), [2, 3])
        await expectEqual(reader.user(SlackFixtures.author, for: module), .success("user-d"))
        await account.disconnect()
        await expectEqual(reader.cachedCount(other), 0)
        let files = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: nil)
        var read = 0
        while let file = files?.nextObject() as? URL {
            guard let data = try? Data(contentsOf: file) else { continue }
            read += 1
            let text = String(decoding: data, as: UTF8.self)
            for secret in texts + ["user-d"] { #expect(!text.contains(secret), "\(file)") }
        }
        #expect(read >= 1)
    }
}

// MARK: A real account

private let connection = SlackConnection(
    teamID: SlackFixtures.teamID, teamName: SlackFixtures.teamName,
    teamURL: SlackFixtures.teamURL, userID: SlackFixtures.userID, clientID: nil,
    connectedAt: now)

// An account on the folder that's connected as after an earlier launch, with its pair in a
// memory keychain, on a fake Slack and a manual clock the reader shares.
@MainActor
private func connectedAccount(
    in folder: TemporaryFolder, expiresIn: TimeInterval = 43_199, clientID: String? = nil
) async throws -> (SlackAccount, FakeSlackWeb, ManualClock) {
    let clock = ManualClock()
    let web = FakeSlackWeb(clock: clock)
    let saved = SlackConnection(
        teamID: connection.teamID, teamName: connection.teamName, teamURL: connection.teamURL,
        userID: connection.userID, clientID: clientID, connectedAt: now)
    let file = SlackConnectionFile(connection: saved)
    try JSONFile.write(JSONFile.encode(file), to: SlackConnectionFile.url(in: folder.url))
    let store = MemorySecretStore(
        stored: SlackFixtures.item(0, expiresAt: now.addingTimeInterval(expiresIn)))
    let account = SlackAccount(
        variant: .development, support: folder.url, store: store, web: web,
        openInBrowser: { _ in true }, clock: clock, now: { now }, log: { _ in })
    await account.waitForOpen()
    return (account, web, clock)
}

// Has Slack refuse the account's refresh, which signs it out.
@MainActor
private func expire(_ account: SlackAccount, _ web: FakeSlackWeb) async throws {
    web.answer(.oauthAccess, .body(SlackFixtures.error("invalid_refresh_token")))
    await account.tokenFailed(try await account.token().get())
}
