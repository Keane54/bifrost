import BifrostFoundation
import Foundation

// Reads Slack for the modules that ask, within Slack's limits, and holds what it read in memory
// only. It holds no file and no store, so message text, names and the channel list go when Bifrost
// quits, at Disconnect or sign-out (disconnected), when the modules that asked have stopped, and 30
// minutes after the last ask.
//
// Each method has its own queue with the time it's next free on the clock, from the budget
// (SlackBudget), and one fetch runs at a time from each. A 429 holds the method back by
// Retry-After, from 1 s to 15 minutes, in the workspace it came from, and its fetch goes back to
// the front of the queue. A channel read from memory in the last minute (10 s for the user's own
// app) is answered at once. Otherwise the ask queues one fetch for it, or joins the one already
// queued, and waits up to 10 s for it when the queue can start it now, or answers at once from
// memory with pending set. The update handler names the channel once the fetch has changed
// anything, and also once it has landed or Slack has failed it, when a module was answered pending
// for it, so no page stays pending for good. A newest page that failed is the answer until the
// channel is due again, as a fresh read is, so a module that asks again on every update can't make
// Bifrost read a failing Slack any faster than a working one.
//
// A fetch reads the newest page and merges it (ChannelCache). When that page's oldest message is
// newer than the newest held, up to three older pages fill the gap, and what they don't fill the
// next read goes on with. When fewer messages are held than a module asked for, up to three older
// pages bring more. A thread is read from its parent on to its end, one longer than four pages only
// once, as later reads go on near its end. Pages that only bring more, older ones and those after a
// thread's first four, come in the background: no page is pending for them, since a module may
// show nothing until then, and the update says so when they've brought something.
//
// A thread is only read for a parent the reader holds in that channel, and a user
// is looked up only when a message the asking module has read names them, so a module can't make
// Bifrost read whatever it names or spend the workspace's shared budget on it. Each module can
// have at most 20 fetches waiting in a queue, the reader holds at most 50 threads and 500 users,
// and each ask can only add to what a module's chosen channels already hold.
//
// Without a network a fetch is tried again after a few seconds, up to three times, before it
// fails.
//
// Every ask names the module it's for. When a module stops (moduleStopped), its waiting fetches
// go unless another module asked for them too, a fetch it was the last asker of keeps nothing it
// reads, and a channel or thread no running module has asked about goes a minute later, as the
// reader only reads while a module that uses it is open. A module that loses a channel
// (moduleLeft) lets go of it the same way, so it can't look up the people who wrote there. An
// ask that was waiting for the budget when its module stopped or left the channel keeps nothing
// and fetches nothing, and says which of the two dropped it. The service checks each ask before
// it hands it over and gives it a mark of the stops and leaves it had handed the reader by then,
// so an ask the reader's actor runs after a stop the service handed later, or a read after a later
// leave of its channel, is refused before it queues anything, whichever reached the reader first.
// The mark counts the Disconnects and sign-outs too, so an ask checked before one can't come in
// after it and be answered from the workspace the user connects next.
//
// A channel Slack refuses, or that a lookup says isn't public, loses everything held for it at
// once (dropHeld), so a module can't go on reading what a channel said before it turned private.
// Slack being down or slow keeps it.
//
// forgetAll drops everything and starts a new generation, so a fetch still on its way to Slack
// brings nothing back and tells nobody. The log names a method and Slack's error code at most,
// and never a token or anything Slack wrote.

// How many stops and leaves the module had when its ask was checked, and how many times Slack had
// been disconnected, which every ask is held to, the picker's list among them. history and thread
// count the leaves of their own channel, so losing one channel doesn't refuse a read of another,
// while user and names are held to stops only, as a leave already takes away the people who wrote
// only there and the service leaves a channel the module lost out of its list. It names the
// workspace the ask was checked in, which is how the reader knows whose waits to keep to. Every ask
// needs one, so code without the mark the slack service took as it checked the ask doesn't compile.
struct ReaderMark: Sendable, Equatable {
    let stops: Int
    let leaves: Int
    let connections: Int
    let workspace: String?

    init(stops: Int, leaves: Int, connections: Int, workspace: String? = nil) {
        self.stops = stops
        self.leaves = leaves
        self.connections = connections
        self.workspace = workspace
    }
}

// The stops and leaves handed to the reader for each module, and the connections that have ended.
// The service counts them as it hands them over and the reader as it takes them, the same way, and
// all of them only go up, so the reader can tell an ask whose mark is older than what it has heard.
struct ReaderCounts: Sendable {
    private(set) var connections = 0
    private var stops: [String: Int] = [:]
    private var leaves: [String: [String: Int]] = [:]

    mutating func stopped(_ module: String) {
        stops[module, default: 0] += 1
    }

    mutating func left(_ module: String, channels: [String]) {
        for channel in channels { leaves[module, default: [:]][channel, default: 0] += 1 }
    }

    // A Disconnect or a sign-out, which ends every module's asks at once.
    mutating func disconnected() {
        connections += 1
    }

    // The module's stops, and its leaves of the channel, or every leave it has had for an ask
    // that names no channel, which the reader doesn't hold that ask to.
    func mark(_ module: String, channel: String?, in workspace: String? = nil) -> ReaderMark {
        let mine = leaves[module] ?? [:]
        let left = channel.map { mine[$0, default: 0] } ?? mine.values.reduce(0, +)
        return ReaderMark(
            stops: stops[module, default: 0], leaves: left, connections: connections,
            workspace: workspace)
    }

    // The mark of an ask that's no module's, which is the picker's for the workspace's list.
    func picker(in workspace: String?) -> ReaderMark {
        ReaderMark(stops: 0, leaves: 0, connections: connections, workspace: workspace)
    }
}

package actor SlackReader {
    // The caps of "Slack's budget and the reader's caps" in the plan.
    static let coldWait = Duration.seconds(10)
    static let olderPages = 3
    static let namesWait = Duration.seconds(30)
    static let nameAge = Duration.seconds(3_600)
    static let userAge = Duration.seconds(3_600)
    static let listAge = Duration.seconds(600)
    static let listPages = 10
    // Slack takes a limit under 1,000.
    static let listPageSize = 999
    static let shortestWait = Duration.seconds(1)
    static let longestWait = Duration.seconds(900)
    static let rateLimitedWait = Duration.seconds(60)
    static let idle = Duration.seconds(1_800)
    static let sweepEvery = Duration.seconds(300)
    static let afterLastAsker = Duration.seconds(60)
    static let queuedPerModule = 20
    static let threadsKept = 50
    static let usersKept = 500
    static let failedLineEvery = Duration.seconds(60)
    static let listWait = Duration.seconds(30)
    // The waits before each new try without a network, which together stay within namesWait.
    static let offlineWaits: [Duration] = [.seconds(2), .seconds(5), .seconds(10)]

    static func waitingLine(_ method: SlackMethod, _ wait: Duration) -> String {
        let (seconds, rest) = wait.components
        let whole = seconds + (rest > 0 ? 1 : 0)
        return
            "Slack: \(method.rawValue) is waiting \(whole) s, as Slack asked Bifrost to slow down."
    }

    // Why a chosen channel has gone quiet, with no name or id in either.
    static let goneLine = "Slack: stopped reading a channel, as it's gone or isn't public any more."
    static let unsaidLine =
        "Slack: stopped reading a channel, as Slack didn't say if it's public."

    // Why a channel the user expects isn't in the picker, as a count with no names or ids. The
    // list is kept 10 minutes, so this goes out no more often than that.
    static func unprovenLine(_ count: Int) -> String {
        let (channels, they) = count == 1 ? ("channel", "it's") : ("channels", "they're")
        return "Slack: left \(count) \(channels) out of the list, "
            + "as Slack didn't say if \(they) public."
    }

    // What a fetch is for, which a second ask for the same thing joins.
    private enum Key: Hashable, Sendable {
        case channel(String)
        case thread(String, String)
        case info(String)
        case user(String)
        case list
    }

    // Which page a fetch reads.
    private enum Step: Sendable {
        case newest
        // An older page: with the last page's cursor when it goes on from that one, and otherwise
        // from just before the ts.
        case older(cursor: String?, before: String, left: Int)
        // A page of a thread: with the last page's cursor, just after the ts, or from its parent.
        case replies(cursor: String?, after: String?, left: Int)
        case single
        case list
    }

    private struct Fetch: Sendable {
        let id: Int
        let method: SlackMethod
        let key: Key
        var step: Step
        let generation: Int
        // The modules waiting for it. Only the channel list, which Heimdall's own picker asks
        // for, has none, and no module's stop drops it.
        var askers: Set<String>
        let forHeimdall: Bool
        // It only brings more than the module has been answered with, so nothing's pending for it.
        var inBackground = false
        // The tries that found no network.
        var offlineTries = 0

        var isWanted: Bool { forHeimdall || !askers.isEmpty }
    }

    // How a fetch ended, for whoever waits for it.
    private enum Landing: Sendable {
        case landed, failed(SlackProblem), dropped, timedOut
    }

    // What the reader holds for a channel or a thread, and who asked about it when.
    private struct Entry {
        var cache = ChannelCache()
        var fetchedAt: Date?
        var readAt: Duration?
        var askedAt: Duration
        var askers: Set<String>
        var orphanedAt: Duration?
        // The modules answered pending, which hear the update when the fetch ends.
        var waiting: Set<String> = []
        // The newest read's failure, which an ask gets until the read is due again.
        var failure: Known<SlackProblem>?
        // The most messages an ask has wanted of a channel.
        var wanted = 0
        // A thread longer than four pages, which isn't read from its parent each time.
        var isLong = false

        // Nothing is held and nothing has been read, as before the first read.
        mutating func empty() {
            cache = ChannelCache()
            fetchedAt = nil
            readAt = nil
            isLong = false
        }

        mutating func asked(by module: String, at time: Duration, for limit: Int = 0) {
            wanted = max(wanted, limit)
            askedAt = time
            askers.insert(module)
            orphanedAt = nil
        }

        // The module has stopped, and when it was the last that asked, the clock starts on the
        // minute before what's held goes.
        mutating func left(_ module: String, at time: Duration) {
            waiting.remove(module)
            guard askers.remove(module) != nil, askers.isEmpty else { return }
            orphanedAt = time
        }
    }

    private struct Known<Value> {
        let value: Value
        let at: Duration
    }

    private let tokens: any SlackTokenSource
    private let web: any SlackWeb
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let records: LogWriter
    // How far the clock has come since the reader was made, and a sleep until the clock gets
    // that far. Every wait is to a time worked out once, so a clock that moves on between working
    // it out and starting the sleep can't push it later.
    private let elapsed: @Sendable () -> Duration
    private let sleepUntil: @Sendable (Duration) async throws -> Void
    private var onUpdate: (@Sendable ([String]) -> Void)?

    // Goes up at every forgetAll, so nothing that started before one lands.
    private var generation = 0
    private var stopped = false
    private var channels: [String: Entry] = [:]
    private var threads: [Key: Entry] = [:]
    // A user's name, nil for a user Slack has no name for or doesn't have.
    private var users: [String: Known<String?>] = [:]
    // A channel's name, nil for one that isn't a public channel any more.
    private var names: [String: Known<SlackChannel?>] = [:]
    private var list: Known<[SlackChannel]>?
    // When Slack last said, of each channel here, that it's private or that it doesn't have it. The
    // list leaves these out until Slack gives the channel again or a newer list replaces it.
    private var refused: [String: Duration] = [:]
    // The channels whose line has gone out since a lookup stopped their reads.
    private var saidGone: Set<String> = []
    // Every user a message held for each module names, worked out again after a change.
    private var seenUsers: [String: Set<String>] = [:]
    // How many times each module has stopped, and left each channel, so an ask that was checked
    // or was waiting meanwhile can tell.
    private var counts = ReaderCounts()

    private var queued: [SlackMethod: [Fetch]] = [:]
    private var running: [SlackMethod: Fetch] = [:]
    // When each method is next free by the budget's spacing, which is Bifrost's own and holds
    // across a change of workspace.
    private var nextFree: [SlackMethod: Duration] = [:]
    // When Slack said to ask again, by the workspace it said so in, as its limits are for each. A
    // workspace's stay for when the user comes back to it, and the newest ask says which one it is.
    private var retryAt: [String?: [SlackMethod: Duration]] = [:]
    private var workspace: String?
    // The sleeps of the queues that wait for their method, which a change of workspace ends.
    private var naps: [SlackMethod: Task<Void, Never>] = [:]
    private var workers: [SlackMethod: Task<Void, Never>] = [:]
    private var nextID = 0
    private var waiters: [Int: [Int: CheckedContinuation<Landing, Never>]] = [:]
    private var timers: [Int: Task<Void, Never>] = [:]
    private var sweeper: Task<Void, Never>?
    private var sweeperID = 0
    private var lastFailed: [String: Duration] = [:]
    private var lastWaiting: [SlackMethod: Duration] = [:]
    // The most threads and users the reader holds, which a test can lower.
    private let threadsKept: Int
    private let usersKept: Int

    // tokens is Slack's account, web the way to Slack, the clock times the queues, the waits and
    // the sweep, and now dates each read for the module.
    package init(
        tokens: any SlackTokenSource, web: any SlackWeb, clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date, log: @escaping @Sendable (String) -> Void,
        records: LogWriter = .none, threadsKept: Int = SlackReader.threadsKept,
        usersKept: Int = SlackReader.usersKept
    ) {
        self.tokens = tokens
        self.web = web
        self.now = now
        self.log = log
        self.records = records
        self.threadsKept = threadsKept
        self.usersKept = usersKept
        let timing = Self.timing(clock)
        elapsed = timing.elapsed
        sleepUntil = timing.sleepUntil
    }

    // Called with the channels whose messages, or whose threads' messages, have changed, or
    // whose read a module was answered pending for has ended.
    package func setOnUpdate(_ handler: @escaping @Sendable ([String]) -> Void) {
        onUpdate = handler
    }

    // MARK: Asks

    // The channel's newest limit messages, newest first, for a module. A channel id that isn't a
    // C id never reaches Slack. seen is the mark the service took as it checked the ask, which
    // refuses it once the module has stopped or left the channel since. The four asks are
    // internal and need the mark, so nothing outside Heimdall can reach them and nothing inside
    // can ask without one.
    func history(
        _ channel: String, limit: Int, for module: String, seen: ReaderMark
    ) async -> Result<SlackPage, SlackProblem> {
        guard SlackEligibility.mayRead(channel) else { return .failure(.slack("bad_channel")) }
        guard !stopped else { return .failure(.notConnected) }
        if let why = dropped(since: seen, module, channel) { return .failure(why) }
        follow(seen)
        sweep()
        let started = generation
        let budget = await tokens.budget()
        guard started == generation, !stopped else { return .failure(.notConnected) }
        if let why = dropped(since: seen, module, channel) { return .failure(why) }
        if isFoundPrivate(channel) { return .failure(SlackCodes.notPublic) }
        let at = elapsed()
        channels[channel, default: Entry(askedAt: at, askers: [])]
            .asked(by: module, at: at, for: limit)
        seenUsers[module] = nil
        if let read = channels[channel]?.readAt, at - read < budget.fresh {
            return .success(page(channel, limit))
        }
        if let failure = channels[channel]?.failure, at - failure.at < budget.fresh {
            return .failure(failure.value)
        }
        let key = Key.channel(channel)
        guard let fetch = queue(key, .conversationsHistory, .newest, for: module) else {
            return .success(told(module, key, page(channel, limit, pending: true)))
        }
        if let problem = await waitIfItCanStart(fetch, started) { return .failure(problem) }
        // The channel can have gone while this waited, through a lookup or a thread's read.
        if isFoundPrivate(channel) { return .failure(SlackCodes.notPublic) }
        if let failure = channels[channel]?.failure, failure.at >= at {
            return .failure(failure.value)
        }
        return .success(told(module, key, page(channel, limit)))
    }

    // A thread's parent and then its replies, oldest first, for a module. Only a thread whose
    // parent the reader holds in that channel, with replies, can be read. seen works as it does
    // for history.
    func thread(
        _ channel: String, ts: String, for module: String, seen: ReaderMark
    ) async -> Result<SlackPage, SlackProblem> {
        guard SlackEligibility.mayRead(channel) else { return .failure(.slack("bad_channel")) }
        guard !stopped else { return .failure(.notConnected) }
        if let why = dropped(since: seen, module, channel) { return .failure(why) }
        follow(seen)
        sweep()
        guard SlackIDs.isTimestamp(ts) else { return .failure(.notSeen) }
        guard holdsParent(channel, ts) else { return .failure(noParent(channel)) }
        let started = generation
        let budget = await tokens.budget()
        guard started == generation, !stopped else { return .failure(.notConnected) }
        if let why = dropped(since: seen, module, channel) { return .failure(why) }
        // The channel's messages can have gone while this waited for the budget.
        guard holdsParent(channel, ts) else { return .failure(noParent(channel)) }
        let key = Key.thread(channel, ts)
        let at = elapsed()
        if threads[key] == nil { makeRoomForAThread() }
        threads[key, default: Entry(askedAt: at, askers: [])].asked(by: module, at: at)
        seenUsers[module] = nil
        if let read = threads[key]?.readAt, at - read < budget.fresh {
            return .success(threadPage(key))
        }
        if let failure = threads[key]?.failure, at - failure.at < budget.fresh {
            return .failure(failure.value)
        }
        // Half a page is read again, which leaves room for as many new replies.
        let start = threads[key]?.isLong == true
            ? threads[key]?.cache.repliesStart(again: budget.historyLimit / 2) : nil
        let step = Step.replies(cursor: nil, after: start, left: Self.olderPages)
        guard let fetch = queue(key, .conversationsReplies, step, for: module) else {
            return .success(told(module, key, threadPage(key, pending: true)))
        }
        if let problem = await waitIfItCanStart(fetch, started) { return .failure(problem) }
        // The channel's messages went while this waited, and the thread with them.
        if threads[key] == nil, !holdsParent(channel, ts) { return .failure(noParent(channel)) }
        // A thread that made room for another while this waited has nothing to give yet, so the
        // module hears to ask again rather than that it has no replies.
        return .success(told(module, key, threadPage(key, pending: threads[key] == nil)))
    }

    // The user's name, or nil for a user that no message the module has read names, one Slack
    // has no name for, or one whose lookup didn't land in 10 s. A name is looked up once an hour.
    // seen refuses the ask once the module has stopped since the service checked it. A leave
    // doesn't, as the reader has let go of the people who wrote only in the channel left, so one
    // of them is nil with no lookup.
    func user(_ id: String, for module: String, seen: ReaderMark) async
        -> Result<String?, SlackProblem>
    {
        guard !stopped else { return .failure(.notConnected) }
        if let why = dropped(since: seen, module, nil) { return .failure(why) }
        follow(seen)
        sweep()
        guard SlackIDs.isUser(id), self.seen(by: module).contains(id) else { return .success(nil) }
        if let known = users[id], elapsed() - known.at < Self.userAge {
            return .success(known.value)
        }
        let started = generation
        guard let fetch = queue(.user(id), .usersInfo, .single, for: module) else {
            return .success(users[id]?.value)
        }
        if case .failed(let problem) = await wait(for: fetch, upTo: Self.coldWait) {
            return .failure(problem)
        }
        guard started == generation else { return .failure(.notConnected) }
        return .success(users[id]?.value)
    }

    // The channels' names, in the order given, leaving out any that isn't a public channel any
    // more or that Slack refuses. A name is looked up once an hour, or taken from the channel
    // list, and every name the answer needs has to land within 30 s, or the ask fails as rate
    // limited and the lookups go on, so the next ask has them. seen refuses the ask once the
    // module has stopped since the service checked it. A leave doesn't, as a name holds no message
    // text and the service leaves a channel the module lost out of its answer.
    func names(_ ids: [String], for module: String, seen: ReaderMark) async
        -> Result<[SlackChannel], SlackProblem>
    {
        guard ids.allSatisfy(SlackEligibility.mayRead) else {
            return .failure(.slack("bad_channel"))
        }
        guard !stopped else { return .failure(.notConnected) }
        if let why = dropped(since: seen, module, nil) { return .failure(why) }
        follow(seen)
        sweep()
        let started = generation
        let wanted = ids.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var fetches: [Int] = []
        for id in wanted where knownName(id) == nil {
            guard let fetch = queue(.info(id), .conversationsInfo, .single, for: module) else {
                return .failure(.rateLimited(Self.namesWait))
            }
            fetches.append(fetch)
        }
        let deadline = elapsed() + Self.namesWait
        for fetch in fetches where isWaiting(fetch) {
            switch await wait(for: fetch, upTo: max(.zero, deadline - elapsed())) {
            case .failed(let problem) where SlackCodes.refuses(problem): break
            case .failed(let problem): return .failure(problem)
            case .timedOut: return .failure(.rateLimited(Self.namesWait))
            case .landed, .dropped: break
            }
            guard started == generation else { return .failure(.notConnected) }
        }
        guard started == generation else { return .failure(.notConnected) }
        if let why = dropped(since: seen, module, nil) { return .failure(why) }
        return .success(wanted.compactMap { knownName($0) ?? nil })
    }

    // Every public channel that isn't archived, for Heimdall's channel picker, read 999 at a
    // time up to 10 pages and kept 10 minutes. A list that hasn't come within 30 s, as Slack
    // keeps asking Bifrost to slow down, fails as rate limited, so the picker can say to try
    // again, and the fetch stops at Slack's next ask to slow down once nobody waits for it. seen
    // refuses the ask once Slack has been disconnected since the service checked it. A channel
    // Slack has since said Bifrost can't read is left out, and the rest stays as it was, its age
    // too.
    func publicChannels(seen: ReaderMark) async -> Result<[SlackChannel], SlackProblem> {
        guard !stopped, !isFromBefore(seen) else { return .failure(.notConnected) }
        follow(seen)
        sweep()
        if let list, elapsed() - list.at < Self.listAge { return .success(offered(list.value)) }
        let started = generation
        guard let fetch = queue(.list, .conversationsList, .list, for: nil) else {
            return .failure(.notConnected)
        }
        switch await wait(for: fetch, upTo: Self.listWait) {
        case .failed(let problem): return .failure(problem)
        case .timedOut: return .failure(.rateLimited(Self.listWait))
        case .landed, .dropped: break
        }
        guard started == generation, let list else { return .failure(.notConnected) }
        return .success(offered(list.value))
    }

    private func offered(_ list: [SlackChannel]) -> [SlackChannel] {
        list.filter { refused[$0.id] == nil }
    }

    // A module's run has ended: its waiting fetches go unless another module asked for them, and
    // what only it asked about goes a minute later. It's internal, as only the slack service may
    // hand a stop, which it counts for the marks.
    func moduleStopped(_ module: String) {
        counts.stopped(module)
        letGo(module) { _ in true }
    }

    // The module has lost these channels: its waiting fetches for them and their threads go
    // unless another module asked for them, what only it asked about there goes a minute later,
    // and it can no longer look up the people who wrote there. A waiting name lookup for one of
    // them stays, as it holds no message text, the core leaves a channel the module has lost out
    // of its answer, and dropping it would fail the module's whole channel list for the
    // channels it still has. A user lookup isn't tied to a channel, and once seenUsers goes the
    // module can't ask for that user again anyway. It's internal, as only the slack service may
    // hand a leave, which it counts for the marks.
    func moduleLeft(_ module: String, channels left: [String]) {
        guard !left.isEmpty else { return }
        counts.left(module, channels: left)
        let gone = Set(left)
        letGo(module) { key in
            switch key {
            case .channel(let channel), .thread(let channel, _): gone.contains(channel)
            case .info, .user, .list: false
            }
        }
    }

    // Takes the module off every fetch and entry whose key the test takes.
    private func letGo(_ module: String, from isGone: (Key) -> Bool) {
        let at = elapsed()
        for method in queued.keys {
            var kept: [Fetch] = []
            for var fetch in queued[method] ?? [] {
                if isGone(fetch.key) { fetch.askers.remove(module) }
                if fetch.isWanted { kept.append(fetch) } else { land(fetch.id, .dropped) }
            }
            queued[method] = kept
        }
        for method in running.keys where running[method].map({ isGone($0.key) }) == true {
            running[method]?.askers.remove(module)
        }
        for key in channels.keys where isGone(.channel(key)) {
            channels[key]?.left(module, at: at)
        }
        for key in threads.keys where isGone(key) { threads[key]?.left(module, at: at) }
        seenUsers[module] = nil
        startSweeper(restart: true)
    }

    // Why an ask with the mark is dropped, or nil when it isn't: the module has stopped since the
    // mark was taken, or left the channel for an ask that names one, which user and names don't.
    // A leave drops it even when the user ticked the channel again, as the reader has let go of
    // what the module asked for there, and the module hears about the channel and asks again.
    // Only more than the mark counts, as a stop or a leave handed over before the check, which
    // the mark counts, may still be on its way here.
    private func dropped(since mark: ReaderMark, _ module: String, _ channel: String?)
        -> SlackProblem?
    {
        if isFromBefore(mark) { return .notConnected }
        let now = counts.mark(module, channel: channel)
        if now.stops > mark.stops { return .moduleStopped }
        if channel != nil, now.leaves > mark.leaves { return .channelLeft }
        return nil
    }

    // True when Slack has been disconnected since the mark was taken. The ask was checked against
    // a workspace that may not be the one connected by now, so it gets nothing from this one.
    private func isFromBefore(_ mark: ReaderMark) -> Bool {
        counts.connections > mark.connections
    }

    // Takes the workspace from an ask that isn't from before a Disconnect. In a new one the waits
    // Slack asked for in the last don't count, so each sleeping queue works out its time again.
    private func follow(_ mark: ReaderMark) {
        guard workspace != mark.workspace else { return }
        workspace = mark.workspace
        for nap in naps.values { nap.cancel() }
    }

    // Disconnect or sign-out: every ask checked before it is refused from here on, and everything
    // held goes. It's internal, as only the slack service may hand one over, which it counts for
    // the marks.
    func disconnected() {
        counts.disconnected()
        forgetAll()
    }

    // Everything held goes, every waiting fetch with it, and a fetch on its way to Slack keeps
    // nothing it brings back.
    package func forgetAll() {
        generation += 1
        channels = [:]
        threads = [:]
        users = [:]
        names = [:]
        saidGone = []
        refused = [:]
        list = nil
        seenUsers = [:]
        queued = [:]
        for id in Array(waiters.keys) { land(id, .dropped) }
        stopSweeper()
    }

    // The app is quitting: the reader forgets everything, its timers end and it reads nothing more.
    package func stop() {
        stopped = true
        forgetAll()
        for worker in workers.values { worker.cancel() }
        workers = [:]
    }

    // True once no queue has a worker and no fetch is running, so a test can tell that
    // everything the reader was going to do has been done.
    var isIdle: Bool { workers.isEmpty && running.isEmpty }

    #if DEBUG
    // How many messages the reader holds for a channel, for the test port.
    package func cachedCount(_ channel: String) -> Int {
        channels[channel]?.cache.messages.count ?? 0
    }
    #endif

    // MARK: Answers

    // Waits up to 10 s for a fetch when its queue can start it now, so the ask can answer from
    // memory once it has landed. A fetch that failed gives its problem, and a forgetAll while it
    // waited gives not connected.
    private func waitIfItCanStart(_ fetch: Int, _ started: Int) async -> SlackProblem? {
        if canStartNow(fetch),
            case .failed(let problem) = await wait(for: fetch, upTo: Self.coldWait)
        {
            return problem
        }
        return started == generation ? nil : .notConnected
    }

    private func page(_ channel: String, _ limit: Int, pending: Bool = false) -> SlackPage {
        let entry = channels[channel]
        return SlackPage(
            messages: entry?.cache.newest(limit) ?? [],
            fetchedAt: entry?.fetchedAt.map { Int($0.milliseconds) },
            pending: pending || isPending(.channel(channel)))
    }

    private func threadPage(_ key: Key, pending: Bool = false) -> SlackPage {
        let entry = threads[key]
        return SlackPage(
            messages: (entry?.cache.messages ?? []).reversed(),
            fetchedAt: entry?.fetchedAt.map { Int($0.milliseconds) },
            pending: pending || isPending(key))
    }

    // A module answered pending hears the update once the fetch ends, however it ends. A thread
    // that made room for another while its ask waited has no entry left to note the module in,
    // but that ask has already answered pending, which tells the module to ask again.
    private func told(_ module: String, _ key: Key, _ page: SlackPage) -> SlackPage {
        guard page.pending else { return page }
        switch key {
        case .channel(let channel): channels[channel]?.waiting.insert(module)
        case .thread: threads[key]?.waiting.insert(module)
        case .info, .user, .list: break
        }
        return page
    }

    // A channel's name while it's fresh: from its own lookup, or the channel list. The outer nil
    // is a name the reader doesn't have, the inner one a channel that isn't public any more.
    private func knownName(_ id: String) -> SlackChannel?? {
        let at = elapsed()
        if let known = names[id], at - known.at < Self.nameAge { return .some(known.value) }
        if let list, at - list.at < Self.listAge, let channel = list.value.first(where: {
            $0.id == id
        }) {
            return .some(refused[id] == nil ? channel : nil)
        }
        return nil
    }

    // True while a lookup that said the channel isn't public stands: for the hour a name is kept,
    // or until the picker's list has the channel as public again.
    private func isFoundPrivate(_ channel: String) -> Bool {
        guard let known = names[channel], elapsed() - known.at < Self.nameAge else { return false }
        return known.value == nil
    }

    // True when the reader holds the message in the channel, and it has replies.
    private func holdsParent(_ channel: String, _ ts: String) -> Bool {
        channels[channel]?.cache.messages.contains { $0.ts == ts && $0.replies > 0 } == true
    }

    // Why there's no such message to read a thread from: the channel's gone or isn't public, by the
    // last thing Slack said of it, or the module hasn't seen it.
    private func noParent(_ channel: String) -> SlackProblem {
        if isFoundPrivate(channel) { return SlackCodes.notPublic }
        if let last = channels[channel]?.failure?.value, SlackCodes.isGone(last) { return last }
        return .notSeen
    }

    // The users the messages held for the module's own asks name, so a module can only look up
    // someone in a channel or a thread it has read itself.
    private func seen(by module: String) -> Set<String> {
        if let known = seenUsers[module] { return known }
        let read = (Array(channels.values) + Array(threads.values))
            .filter { $0.askers.contains(module) }
        let found = Set(read.flatMap(\.cache.messages).flatMap(\.users))
        seenUsers[module] = found
        return found
    }

    // MARK: Queues

    // Queues a fetch for the key, or joins the one already waiting or running, and gives its id.
    // nil when the module already has its 20 fetches waiting in this queue.
    private func queue(_ key: Key, _ method: SlackMethod, _ step: Step, for module: String?)
        -> Int?
    {
        // An ask for a channel's newest page isn't answered by one further back, so it doesn't
        // join one that runs and takes the place of one that waits, which the newest page asks
        // for again.
        let isNewest = if case .newest = step { true } else { false }
        if var fetch = running[method], fetch.key == key, fetch.generation == generation,
            !(isNewest && fetch.inBackground)
        {
            if let module { fetch.askers.insert(module) }
            running[method] = fetch
            return fetch.id
        }
        if let index = queued[method]?.firstIndex(where: { $0.key == key }) {
            if let module { queued[method]?[index].askers.insert(module) }
            if isNewest, queued[method]?[index].inBackground == true {
                queued[method]?[index].step = step
                queued[method]?[index].inBackground = false
            }
            return queued[method]?[index].id
        }
        if let module {
            let mine = (queued[method] ?? []).filter { $0.askers.contains(module) }.count
            guard mine < Self.queuedPerModule else { return nil }
        }
        return add(key, method, step, askers: module.map { [$0] } ?? [], forHeimdall: module == nil)
    }

    private func add(
        _ key: Key, _ method: SlackMethod, _ step: Step, askers: Set<String>, forHeimdall: Bool,
        inBackground: Bool = false
    ) -> Int {
        nextID += 1
        queued[method, default: []].append(
            Fetch(
                id: nextID, method: method, key: key, step: step, generation: generation,
                askers: askers, forHeimdall: forHeimdall, inBackground: inBackground))
        if workers[method] == nil, !stopped {
            workers[method] = Task { [weak self] in await self?.work(method) }
        }
        return nextID
    }

    // True while a fetch for the key waits or runs, leaving out those in the background and the one
    // with the id besides, which is a fetch that's ending.
    private func isPending(_ key: Key, besides id: Int? = nil) -> Bool {
        queued.values.contains {
            $0.contains { $0.key == key && $0.id != id && !$0.inBackground }
        }
            || running.values.contains {
                $0.key == key && $0.id != id && $0.generation == generation && !$0.inBackground
            }
    }

    private func isWaiting(_ id: Int) -> Bool {
        queued.values.contains { $0.contains { $0.id == id } }
            || running.values.contains { $0.id == id && $0.generation == generation }
    }

    // True when the fetch is running, or is next in its queue and the queue is free now.
    private func canStartNow(_ id: Int) -> Bool {
        if running.values.contains(where: { $0.id == id }) { return true }
        for (method, fetches) in queued where fetches.first?.id == id {
            return running[method] == nil && freeAt(method) <= elapsed()
        }
        return false
    }

    // One queue's worker: it runs each fetch in turn, each once the method is free, and ends
    // when the queue is empty.
    private func work(_ method: SlackMethod) async {
        while !stopped, let next = queued[method]?.first {
            if freeAt(method) > elapsed() {
                await nap(method)
                if Task.isCancelled { break }
                continue
            }
            queued[method]?.removeFirst()
            running[method] = next
            await run(next)
            running[method] = nil
        }
        workers[method] = nil
    }

    // When the method may be asked next: once its spacing has passed, and any wait Slack asked for
    // in this workspace.
    private func freeAt(_ method: SlackMethod) -> Duration {
        max(nextFree[method] ?? .zero, retryAt[workspace]?[method] ?? .zero)
    }

    // Sleeps until the method is free, or until a change of workspace or the queue's own end wakes
    // it early, so whoever calls it looks at the time again.
    private func nap(_ method: SlackMethod) async {
        let (free, sleep) = (freeAt(method), sleepUntil)
        let nap = Task { _ = try? await sleep(free) }
        naps[method] = nap
        await withTaskCancellationHandler { await nap.value } onCancel: { nap.cancel() }
        naps[method] = nil
    }

    // MARK: Fetches

    private func run(_ fetch: Fetch) async {
        let budget = await tokens.budget()
        guard isCurrent(fetch) else { return land(fetch.id, .dropped) }
        if case .list = fetch.step { return await readList(fetch, budget) }
        let result = await call(fetch.method, arguments(fetch, budget), budget: budget)
        guard isCurrent(fetch) else { return land(fetch.id, .dropped) }
        switch result {
        case .failure(let problem):
            if let wait = Self.retryWait(problem) {
                noteWait(fetch.method, wait, problem)
                tryAgain(fetch)
            } else if problem == .offline, fetch.offlineTries < Self.offlineWaits.count {
                // A call that didn't reach Slack doesn't count towards the budget.
                nextFree[fetch.method] = elapsed() + Self.offlineWaits[fetch.offlineTries]
                var again = fetch
                again.offlineTries += 1
                tryAgain(again)
            } else {
                failed(fetch, problem)
            }
        case .success(let data):
            records.laterWorked(.slack(fetch.method))
            took(fetch, data)
        }
    }

    // Puts a fetch back at the front of its queue, with whoever waits for it.
    private func tryAgain(_ fetch: Fetch) {
        var again = fetch
        again.askers = running[fetch.method]?.askers ?? fetch.askers
        queued[fetch.method, default: []].insert(again, at: 0)
    }

    // Merges what a fetch brought back and tells whoever waited.
    private func took(_ fetch: Fetch, _ data: Data) {
        let askers = running[fetch.method]?.askers ?? fetch.askers
        switch (fetch.key, fetch.step) {
        case (.channel(let channel), .newest):
            readHistory(channel, data, fetch, askers, older: nil)
        case (.channel(let channel), .older(_, _, let left)):
            readHistory(channel, data, fetch, askers, older: left)
        case (.thread, .replies(let cursor, let after, let left)):
            readReplies(data, fetch, askers, cursor: cursor, after: after, left: left)
        case (.info(let id), _):
            switch SlackReads.channel(data) {
            case .success(let read) where read.channel?.id == id:
                names[id] = Known(value: read.channel, at: elapsed())
                saidGone.remove(id)
                refused[id] = nil
                land(fetch.id, .landed)
            case .success(let read):
                // An answer about some other channel says nothing of this one either.
                foundPrivate(id, fetch, unproven: read.unproven || read.channel != nil)
            case .failure(let problem):
                failed(fetch, problem)
            }
        case (.user(let id), _):
            switch SlackReads.userName(data) {
            case .success(let name): keepUser(id, name, fetch, askers)
            case .failure(let problem): failed(fetch, problem)
            }
        default:
            land(fetch.id, .dropped)
        }
        startSweeper(restart: false)
    }

    // A fetch Slack turned down. A channel Slack doesn't have has no name, and a user it doesn't
    // have none either, which is an answer in itself. Anything else gets its line and goes to
    // whoever waited.
    private func failed(_ fetch: Fetch, _ problem: SlackProblem) {
        switch (problem, fetch.key) {
        case (.slack("channel_not_found"), .info(let id)):
            foundPrivate(id, fetch, unproven: false)
        case (.slack("user_not_found"), .user(let id)):
            keepUser(id, nil, fetch, [])
        default:
            noteFailure(fetch.method, problem)
            if Self.isSlacks(problem) {
                let went = SlackCodes.refuses(problem) && dropRefused(problem, by: fetch)
                hold(problem, after: fetch)
                ended(fetch, changed: went, read: false)
            }
            land(fetch.id, .failed(problem))
        }
    }

    // Slack not being connected isn't Slack's failure: Disconnect and sign-out tell every module
    // that reads Slack themselves, and connecting again works at once.
    private static func isSlacks(_ problem: SlackProblem) -> Bool {
        switch problem {
        case .notConnected, .needsConnect: false
        default: true
        }
    }

    // A lookup has said the channel isn't public, or that Slack doesn't have it, or left out what
    // would prove it, so it has no name and nothing of it is kept. Its reads are refused with no
    // request from here on, so the Event log says why, once until Slack says it's public again.
    private func foundPrivate(_ channel: String, _ fetch: Fetch, unproven: Bool) {
        names[channel] = Known(value: nil, at: elapsed())
        // Slack leaving something out isn't Slack saying no, so the list keeps that channel.
        if !unproven { refused[channel] = elapsed() }
        if saidGone.insert(channel).inserted { log(unproven ? Self.unsaidLine : Self.goneLine) }
        if dropHeld(channel, because: nil) { onUpdate?([channel]) }
        land(fetch.id, .landed)
    }

    // Slack has refused a read of a channel or a thread, so everything held for the channel goes,
    // its name too, and its asks get the refusal until it's due again. A thread that Slack no
    // longer has only takes its own messages. True when a module has something to hear about.
    private func dropRefused(_ problem: SlackProblem, by fetch: Fetch) -> Bool {
        switch fetch.key {
        case .thread where problem == .slack("thread_not_found"):
            let held = threads[fetch.key]?.cache.isEmpty == false
            threads[fetch.key]?.empty()
            // Whichever page it was, the thread's asks get this until it's due again, as a module
            // that asks on every update would otherwise have it read from the start each time.
            threads[fetch.key]?.failure = Known(value: problem, at: elapsed())
            seenUsers = [:]
            return held
        case .channel(let channel), .thread(let channel, _):
            names[channel] = nil
            if SlackCodes.isGone(problem) { refused[channel] = elapsed() }
            return dropHeld(channel, because: problem)
        case .info, .user, .list:
            return false
        }
    }

    // Drops the messages held for the channel, its threads, and every read of it still waiting or
    // on its way to Slack, which then keeps nothing. The channel's entry stays, with the problem
    // its asks get until it's due again. True when there were messages, or a module was answered
    // pending, so that module has something to hear about.
    private func dropHeld(_ channel: String, because problem: SlackProblem?) -> Bool {
        let gone = threads.keys.filter {
            if case .thread(channel, _) = $0 { true } else { false }
        }
        let held = gone.compactMap { threads[$0] } + [channels[channel]].compactMap(\.self)
        for key in gone { threads[key] = nil }
        channels[channel]?.empty()
        channels[channel]?.waiting = []
        channels[channel]?.failure = problem.map { Known(value: $0, at: elapsed()) }
        let keys = Set(gone + [.channel(channel)])
        drop(keys)
        for method in running.keys where running[method].map({ keys.contains($0.key) }) == true {
            running[method]?.askers = []
        }
        seenUsers = [:]
        return held.contains { !$0.cache.isEmpty || !$0.waiting.isEmpty }
    }

    // A channel's newest page or a thread's first failed, so an ask gets the failure until the
    // read is due again, as it would get a fresh read, rather than queueing a fetch of its own.
    private func hold(_ problem: SlackProblem, after fetch: Fetch) {
        let failure = Known(value: problem, at: elapsed())
        switch (fetch.key, fetch.step) {
        case (.channel(let channel), .newest): channels[channel]?.failure = failure
        case (.thread, .replies(cursor: .none, after: _, left: _)):
            threads[fetch.key]?.failure = failure
        default: break
        }
    }

    private func readHistory(
        _ channel: String, _ data: Data, _ fetch: Fetch, _ askers: Set<String>, older: Int?
    ) {
        guard var entry = channels[channel] else { return land(fetch.id, .dropped) }
        let page: SlackReads.Page
        switch SlackReads.page(data) {
        case .success(let read): page = read
        case .failure(let problem): return failed(fetch, problem)
        }
        let (changed, needsOlder): (Bool, Bool)
        if older == nil {
            (changed, needsOlder) = entry.cache.merge(
                page.messages, stamps: page.stamps, hasMore: page.hasMore, wanted: entry.wanted)
            entry.fetchedAt = now()
            entry.readAt = elapsed()
            entry.failure = nil
            refused[channel] = nil
        } else {
            (changed, needsOlder) = entry.cache.mergeOlder(
                page.messages, stamps: page.stamps, hasMore: page.hasMore, wanted: entry.wanted)
        }
        channels[channel] = entry
        let left = older.map { $0 - 1 } ?? Self.olderPages
        // A newest page can already be waiting behind one in the background, and it asks for the
        // older ones itself.
        let key = Key.channel(channel)
        let isQueued = queued[.conversationsHistory]?.contains { $0.key == key } == true
        if needsOlder, left > 0, !isQueued, let before = entry.cache.olderFrom(entry.wanted) {
            // The cursor goes on from this page, which isn't where an earlier gap starts. An empty
            // older page has only its cursor to go on.
            let goesOn = page.stamps.min().map { $0 == before } ?? (older != nil)
            _ = add(
                key, .conversationsHistory,
                .older(cursor: goesOn ? page.cursor : nil, before: before, left: left),
                askers: askers, forHeimdall: false, inBackground: !entry.cache.hasGap)
        }
        landed(fetch, changed: changed)
    }

    private func readReplies(
        _ data: Data, _ fetch: Fetch, _ askers: Set<String>, cursor: String?, after: String?,
        left: Int
    ) {
        guard var entry = threads[fetch.key] else { return land(fetch.id, .dropped) }
        let page: SlackReads.Page
        switch SlackReads.page(data) {
        case .success(let read): page = read
        case .failure(let problem): return failed(fetch, problem)
        }
        let (changed, needsNext) = entry.cache.mergeReplies(
            page.messages, stamps: page.stamps, hasMore: page.hasMore,
            first: cursor == nil && after == nil, after: after)
        if cursor == nil {
            entry.fetchedAt = now()
            entry.readAt = elapsed()
            entry.failure = nil
        }
        // A cursor that comes back would give the same page for ever.
        let next = needsNext && page.cursor != cursor ? page.cursor : nil
        if next != nil, left <= 0 { entry.isLong = true }
        threads[fetch.key] = entry
        if let next {
            _ = add(
                fetch.key, .conversationsReplies,
                .replies(cursor: next, after: nil, left: left - 1),
                askers: askers, forHeimdall: false, inBackground: left <= 0)
        }
        landed(fetch, changed: changed)
    }

    // A user's name, which makes room first when the reader already holds 500. One that comes once
    // nobody waits for it any more sends the update for the asking modules' channels that name the
    // user, so they ask again.
    private func keepUser(
        _ id: String, _ name: String?, _ fetch: Fetch, _ askers: Set<String>
    ) {
        if users[id] == nil, users.count >= usersKept,
            let oldest = users.min(by: { $0.value.at < $1.value.at })?.key
        {
            users[oldest] = nil
        }
        users[id] = Known(value: name, at: elapsed())
        if name != nil, waiters[fetch.id] == nil {
            let naming = channelsNaming(id, for: askers)
            if !naming.isEmpty { onUpdate?(naming) }
        }
        land(fetch.id, .landed)
    }

    private func channelsNaming(_ user: String, for askers: Set<String>) -> [String] {
        func names(_ entry: Entry) -> Bool {
            !entry.askers.isDisjoint(with: askers)
                && entry.cache.messages.contains { $0.users.contains(user) }
        }
        var found = Set(channels.filter { names($0.value) }.keys)
        for case (.thread(let channel, _), let entry) in threads where names(entry) {
            found.insert(channel)
        }
        return found.sorted()
    }

    private func landed(_ fetch: Fetch, changed: Bool) {
        if changed { seenUsers = [:] }
        ended(fetch, changed: changed, read: true)
        land(fetch.id, .landed)
    }

    // A channel's or a thread's fetch has landed (read is true), or Slack has failed it. Its
    // channel's update goes out when it changed something, and also, once nothing more is coming
    // for it, when a module was answered pending for it, so a read that brought nothing new or
    // failed can't leave that module's page pending for good. A read of several pages counts as
    // read from when its last page lands, as on Bifrost's app the later pages come a minute
    // apart, so the module's next ask gets the page or the failure from memory, and the update
    // can't start another fetch before the read is due again.
    private func ended(_ fetch: Fetch, changed: Bool, read: Bool) {
        let channel: String
        switch fetch.key {
        case .channel(let id), .thread(let id, _): channel = id
        case .info, .user, .list: return
        }
        var waited = false
        if !isPending(fetch.key, besides: fetch.id) {
            let at = elapsed()
            if case .channel = fetch.key {
                waited = channels[channel]?.waiting.isEmpty == false
                channels[channel]?.waiting = []
                if read { channels[channel]?.readAt = at }
            } else {
                waited = threads[fetch.key]?.waiting.isEmpty == false
                threads[fetch.key]?.waiting = []
                if read { threads[fetch.key]?.readAt = at }
            }
        }
        if changed || waited { onUpdate?([channel]) }
    }

    // The channel list, a page at a time on the list's own budget, all of it or nothing.
    private func readList(_ fetch: Fetch, _ budget: SlackBudget) async {
        let began = elapsed()
        var found: [SlackChannel] = []
        var ids = Set<String>()
        var unproven = 0
        var cursor: String?
        var pages = 0
        while pages < Self.listPages {
            while freeAt(fetch.method) > elapsed(), isCurrent(fetch) { await nap(fetch.method) }
            guard isCurrent(fetch) else { return land(fetch.id, .dropped) }
            var args = [
                ("types", "public_channel"), ("exclude_archived", "true"),
                ("limit", "\(Self.listPageSize)"),
            ]
            if let cursor { args.append(("cursor", cursor)) }
            let result = await call(fetch.method, args, budget: budget)
                .flatMap(SlackReads.channels)
            guard isCurrent(fetch) else { return land(fetch.id, .dropped) }
            switch result {
            case .failure(let problem):
                if let wait = Self.retryWait(problem) {
                    noteWait(fetch.method, wait, problem)
                    // Nobody's waiting for the list any more, so it stops, and the picker's next
                    // load asks again.
                    guard waiters[fetch.id] != nil else { return land(fetch.id, .dropped) }
                    continue
                }
                noteFailure(fetch.method, problem)
                return land(fetch.id, .failed(problem))
            case .success(let read):
                pages += 1
                let new = read.channels.filter { ids.insert($0.id).inserted }
                found += new
                unproven += read.unproven
                cursor = read.cursor
            }
            if cursor == nil { break }
        }
        if unproven > 0 { log(Self.unprovenLine(unproven)) }
        // Slack can take minutes to give the whole list, so a lookup made meanwhile is the newer
        // word on its channel, and one that said it isn't public keeps it out of the list as well.
        // So does a refusal since the list was asked for, and one from before is out of date.
        let at = elapsed()
        let newer = names.filter { $0.value.at >= began }
        found.removeAll { newer[$0.id].map { $0.value == nil } == true }
        refused = refused.filter { $0.value >= began }
        list = Known(value: found, at: at)
        for channel in offered(found) {
            saidGone.remove(channel.id)
            if newer[channel.id] == nil { names[channel.id] = Known(value: channel, at: at) }
        }
        land(fetch.id, .landed)
        startSweeper(restart: false)
    }

    // One call with the account's token, giving Slack's error code for an answer that says
    // ok: false. An answer that says the token has gone gets one refresh and one more try with
    // the new token.
    private func call(_ method: SlackMethod, _ args: [(String, String)], budget: SlackBudget)
        async -> Result<Data, SlackProblem>
    {
        let started = generation
        let asked = workspace
        let token: String
        switch await tokens.token() {
        case .success(let current): token = current
        case .failure(let problem):
            holdBack(method, for: problem, in: asked)
            return .failure(problem)
        }
        guard started == generation else { return .failure(.notConnected) }
        nextFree[method] = elapsed() + (budget.spacing[method] ?? .zero)
        let first = await ask(method, args, token: token, in: asked)
        guard case .failure(.slack(let code)) = first, SlackCodes.refreshAfter.contains(code)
        else { return first }
        await tokens.tokenFailed(token)
        let fresh: String
        switch await tokens.token() {
        case .success(let newer) where newer != token: fresh = newer
        case .success: return .failure(.slack(code))
        case .failure(let problem):
            holdBack(method, for: problem, in: asked)
            return .failure(problem)
        }
        guard started == generation else { return .failure(.notConnected) }
        return await ask(method, args, token: fresh, in: asked)
    }

    // The answer to one call. One that says to slow down is noted for the workspace it was asked
    // in, even when that's gone by the time it comes, as the user can connect to it again.
    private func ask(
        _ method: SlackMethod, _ args: [(String, String)], token: String, in asked: String?
    ) async -> Result<Data, SlackProblem> {
        let answer = Self.body(await web.call(method, args, token: token))
        if case .failure(let problem) = answer { holdBack(method, for: problem, in: asked) }
        return answer
    }

    // Slack can ask to slow down in a call's own answer, or in that of the token refresh before it.
    private func holdBack(_ method: SlackMethod, for problem: SlackProblem, in asked: String?) {
        guard let wait = Self.retryWait(problem) else { return }
        let until = max(retryAt[asked]?[method] ?? .zero, elapsed() + wait)
        retryAt[asked, default: [:]][method] = until
    }

    private func arguments(_ fetch: Fetch, _ budget: SlackBudget) -> [(String, String)] {
        let limit = ("limit", "\(budget.historyLimit)")
        switch (fetch.key, fetch.step) {
        case (.channel(let channel), .older(let cursor, let before, _)):
            let from = cursor.map { ("cursor", $0) } ?? ("latest", before)
            return [("channel", channel), limit, from]
        case (.channel(let channel), _):
            return [("channel", channel), limit]
        case (.thread(let channel, let ts), .replies(let cursor, let after, _)):
            let next = cursor.map { ("cursor", $0) } ?? after.map { ("oldest", $0) }
            return [("channel", channel), ("ts", ts), limit] + [next].compactMap(\.self)
        case (.thread(let channel, let ts), _):
            return [("channel", channel), ("ts", ts), limit]
        case (.info(let channel), _):
            return [("channel", channel)]
        case (.user(let id), _):
            return [("user", id)]
        case (.list, _):
            return []
        }
    }

    // True while the fetch is from this generation and someone still wants it.
    private func isCurrent(_ fetch: Fetch) -> Bool {
        guard fetch.generation == generation, !stopped else { return false }
        return (running[fetch.method] ?? fetch).isWanted
    }

    // The line that says the method's queue waits, as Slack asked. It goes out at most once a
    // minute for each method, so short waits in a row don't flood the Event log.
    // Slack hasn't asked for anything when it's the keychain that's locked.
    private func noteWait(_ method: SlackMethod, _ wait: Duration, _ problem: SlackProblem) {
        if case .keychain = problem { return }
        let at = elapsed()
        if let last = lastWaiting[method], at - last < Self.failedLineEvery { return }
        lastWaiting[method] = at
        log(Self.waitingLine(method, wait))
    }

    // A failure's line, at most once a minute for each method and code, and none for Slack not
    // being connected, which isn't Slack's failure.
    private func noteFailure(_ method: SlackMethod, _ problem: SlackProblem) {
        guard Self.isSlacks(problem) else { return }
        let key = "\(method.rawValue) \(problem.code)"
        let at = elapsed()
        if let last = lastFailed[key], at - last < Self.failedLineEvery { return }
        lastFailed[key] = at
        records.later(
            problem.record(
                .slack(method), "Bifrost couldn't read Slack.",
                next: "Bifrost tries again when a module asks."))
    }

    // How long to wait before trying a fetch again, for an answer that said to slow down, from 1 s
    // to 15 minutes, or for a token that needs a keychain that's locked, as it is while the screen
    // is, which opens by itself.
    private static func retryWait(_ problem: SlackProblem) -> Duration? {
        switch problem {
        case .rateLimited(let wait): min(max(wait, shortestWait), longestWait)
        case .slack("ratelimited"), .keychain(.locked): rateLimitedWait
        default: nil
        }
    }

    private static func body(_ reply: SlackReply) -> Result<Data, SlackProblem> {
        switch reply {
        case .body(let data): SlackReads.code(data).map { .failure(.slack($0)) } ?? .success(data)
        case .rateLimited(let wait): .failure(.rateLimited(wait))
        case .offline: .failure(.offline)
        case .tooLarge: .failure(.badAnswer)
        case .failed(let status): .failure(.slack("http_\(status)"))
        }
    }

    // MARK: Waiting

    // Waits until the fetch lands, fails or is dropped, or until the limit on the clock. A cancel
    // ends the wait at once, as a module's run only ends once its calls have, and its panels say
    // why it stopped only then.
    private func wait(for fetch: Int, upTo limit: Duration) async -> Landing {
        nextID += 1
        let waiter = nextID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { return continuation.resume(returning: .dropped) }
                waiters[fetch, default: [:]][waiter] = continuation
                let (deadline, wake) = (elapsed() + limit, sleepUntil)
                timers[waiter] = Task { [weak self] in
                    do { try await wake(deadline) } catch { return }
                    await self?.endWait(for: fetch, waiter: waiter, .timedOut)
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.endWait(for: fetch, waiter: waiter, .dropped) }
        }
    }

    private func endWait(for fetch: Int, waiter: Int, _ landing: Landing) {
        timers.removeValue(forKey: waiter)?.cancel()
        guard let continuation = waiters[fetch]?.removeValue(forKey: waiter) else { return }
        if waiters[fetch]?.isEmpty == true { waiters[fetch] = nil }
        continuation.resume(returning: landing)
    }

    private func land(_ fetch: Int, _ landing: Landing) {
        guard let waiting = waiters.removeValue(forKey: fetch) else { return }
        for (waiter, continuation) in waiting {
            timers.removeValue(forKey: waiter)?.cancel()
            continuation.resume(returning: landing)
        }
    }

    // MARK: Sweeping

    // Drops what's been idle for 30 minutes, what no running module has asked about for a
    // minute, and names, users and the list once they're stale, with any fetch still waiting for
    // what goes.
    private func sweep() {
        let at = elapsed()
        func isDone(_ entry: Entry) -> Bool {
            at - entry.askedAt >= Self.idle
                || entry.orphanedAt.map { at - $0 >= Self.afterLastAsker } == true
        }
        var gone: [Key] = []
        for (channel, entry) in channels where isDone(entry) {
            channels[channel] = nil
            gone.append(.channel(channel))
        }
        for (key, entry) in threads {
            guard case .thread(let channel, _) = key else { continue }
            if isDone(entry) || channels[channel] == nil {
                threads[key] = nil
                gone.append(key)
            }
        }
        if !gone.isEmpty {
            seenUsers = [:]
            drop(Set(gone))
        }
        users = users.filter { at - $0.value.at < Self.userAge }
        names = names.filter { at - $0.value.at < Self.nameAge }
        if let current = list, at - current.at >= Self.listAge { list = nil }
    }

    private func drop(_ keys: Set<Key>) {
        for method in queued.keys {
            for fetch in queued[method] ?? [] where keys.contains(fetch.key) {
                land(fetch.id, .dropped)
            }
            queued[method]?.removeAll { keys.contains($0.key) }
        }
    }

    // Before a 51st thread, the one asked about longest ago goes.
    private func makeRoomForAThread() {
        guard threads.count >= threadsKept,
            let oldest = threads.min(by: { $0.value.askedAt < $1.value.askedAt })?.key
        else { return }
        threads[oldest] = nil
        seenUsers = [:]
        drop([oldest])
    }

    private var holdsAnything: Bool {
        !channels.isEmpty || !threads.isEmpty || !users.isEmpty || !names.isEmpty || list != nil
    }

    // The sweep runs every 5 minutes while the reader holds anything, and sooner when something
    // no running module has asked about is due to go.
    private func startSweeper(restart: Bool) {
        guard !stopped, holdsAnything, restart || sweeper == nil else { return }
        stopSweeper()
        sweeperID += 1
        let id = sweeperID
        sweeper = Task { [weak self] in await self?.sweepLoop(id) }
    }

    private func stopSweeper() {
        sweeper?.cancel()
        sweeper = nil
    }

    private func sweepLoop(_ id: Int) async {
        while !stopped, holdsAnything, sweeperID == id {
            let at = elapsed()
            let orphans = (Array(channels.values) + Array(threads.values))
                .compactMap { $0.orphanedAt.map { $0 + Self.afterLastAsker - at } }
            let wait = min(Self.sweepEvery, max(.zero, orphans.min() ?? Self.sweepEvery))
            do { try await sleepUntil(at + wait) } catch { return }
            guard sweeperID == id else { return }
            sweep()
        }
        if sweeperID == id { sweeper = nil }
    }

    private nonisolated static func timing<C: Clock<Duration>>(_ clock: C) -> (
        elapsed: @Sendable () -> Duration, sleepUntil: @Sendable (Duration) async throws -> Void
    ) {
        let origin = clock.now
        return (
            { origin.duration(to: clock.now) },
            { try await clock.sleep(until: origin.advanced(by: $0), tolerance: nil) }
        )
    }
}
