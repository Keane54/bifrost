import BifrostFoundation
import BifrostModuleHostCore
import Foundation
import Observation

// Slack behind slack.json's calls: Bifrost's one connection, the reader that reads the channels
// the user chose for each module, the names Settings shows and the list a channel picker loaded.
// The core keeps the records, the desk and the picker, and gives the service the channels each
// module chose, the modules that hold slack-read and the throttled Event log lines of their reads.
//
// Each call waits for what's been handed to the reader before it (the stops of runs that have ended
// and the channels a module lost), then checks in the same turn as it asks the reader that the
// module may read Slack now: it's on, it holds slack-read, it chose the channel when the call reads
// one, and Slack's connected, in that order. The check also takes the ask's mark, the stops, leaves
// and Disconnects the service has handed the reader so far, and the reader refuses the ask once it
// has heard more stops or Disconnects, or for a read of a channel more leaves of it, so a stop, a
// Disconnect, or an untick of the channel a read names, that comes after the check refuses the ask
// whether it reaches the reader before the ask or while a read waits for Slack's budget. Once the
// reader has answered and a page is cut to fit the host's line, it checks again as the last thing
// it does before handing the answer over, in that same turn, so a channel unticked, slack-read
// turned off or a Disconnect started while the reader worked lets nothing through. slack.json's
// generated serve then measures the cut page a second time, which keeps every message of a page
// that already fits, so nothing about the page changes after that check. The router still waits for
// Bifrost's secrets and filters the answer after that, and the runtime sends it, so a change in
// those last moments can't stop an answer that had already passed. Slack not being connected, or
// having signed Bifrost out, is slack-not-connected, a thread the reader hasn't seen is bad-input,
// a read the reader dropped as the module left the channel is channel-not-chosen, even when the
// user ticked it again meanwhile, one it dropped as the run stopped is module-off, one of a channel
// that's gone or isn't public is channel-not-readable, and anything else is call-failed, with the
// method and Slack's code in the Event log only, as the reader writes it. A read that's handed over
// writes its Permissive line.
//
// A run's end and slack-read turned off hand the reader the module's stop, and a Disconnect or a
// sign-out has it drop everything it held, then tells the core every module that held slack-read
// has lost it. Only this service hands the reader a stop, a leave or a Disconnect, as the marks
// count only what it hands. The reader takes none of them from outside Heimdall, and nothing else
// here can put work for the reader in its line.
@MainActor
@Observable
package final class SlackService: SlackCalls {
    // Slack's account and reader, in a build that can connect it.
    @ObservationIgnored package let parts: SlackParts?
    // Runs with the channels whose messages the reader has seen change. The hub sets it and sends
    // each running module that reads one of them an update.
    @ObservationIgnored package var onUpdate: @MainActor (_ channels: [String]) -> Void = { _ in }
    // Runs right after Slack connects, and once a Disconnect or a sign-out has dropped what the
    // reader held, with the workspace that came or went, so each module asks again and hears what
    // it can read now. The hub sets it and tells every running module that reads Slack.
    @ObservationIgnored package var onConnection: @MainActor (_ workspace: String?) -> Void = {
        _ in
    }
    // Runs with every module that held slack-read once a Disconnect or a sign-out has dropped what
    // the reader held, as each has lost what it could read. The core sets it to tell its services.
    @ObservationIgnored package var onLost: @MainActor (ModulePermission, [String]) -> Void = {
        _, _ in
    }

    // The names of the modules' chosen channels this run, for Settings, by id, from the list a
    // picker loaded or a module's own channel list. They live in memory only, as names are never
    // stored, and go when Slack disconnects or signs out.
    private var names: [String: String] = [:]
    // True from the moment a Disconnect or a sign-out starts until the next connect. The account
    // still says it's connected while it revokes the tokens at Slack, but nothing should read
    // Slack or keep a name from it by then.
    private var going = false

    @ObservationIgnored private let chosen: @MainActor (String) -> [String]
    @ObservationIgnored private let access: @MainActor (String, String) -> ChannelAccess
    @ObservationIgnored private let readers: @MainActor () -> [String]
    @ObservationIgnored private let picking: @MainActor () -> [String]
    @ObservationIgnored private let permissive: @MainActor (PermissivePart, String, String) -> Void
    // The newest channel list a picker loaded, kept only while a picker's on the desk and Slack's
    // connected, so a Save can give Settings the names of the channels the user ticked.
    @ObservationIgnored private var pickerList: [SlackChannel] = []
    // The newest work handed to the reader, which waits for the work before it, so it all reaches
    // the reader in turn and a Slack call can wait for it.
    @ObservationIgnored private var readerWork: Task<Void, Never>?
    // The modules with a run whose end the reader hasn't heard yet, so a second end of the same
    // run, as a Remove of a running module sends, hands it nothing.
    @ObservationIgnored private var running: Set<String> = []
    // The stops, leaves and Disconnects handed to the reader so far, each counted in the turn it's
    // handed, so a call's mark, taken in the turn it's checked, counts exactly what came before the
    // check.
    @ObservationIgnored private var handed = ReaderCounts()
    // True while a Disconnect tells the core what each module lost. The reader has just dropped
    // everything, so the revoke that comes back hands it no stop.
    @ObservationIgnored private var losingAll = false

    // channels gives the channels the user chose for a module in the connected workspace, access
    // whether a module may read a channel, by the channel and then the module, readers the modules
    // whose record holds slack-read, and picking the modules whose channel picker is on the desk.
    // permissive writes a read's Event log line, at most one a minute for each module, part and
    // target.
    init(
        parts: SlackParts?, channels: @escaping @MainActor (String) -> [String],
        access: @escaping @MainActor (_ channel: String, _ module: String) -> ChannelAccess,
        readers: @escaping @MainActor () -> [String],
        picking: @escaping @MainActor () -> [String],
        permissive: @escaping @MainActor (PermissivePart, String, String) -> Void
    ) {
        self.parts = parts
        chosen = channels
        self.readers = readers
        self.access = access
        self.picking = picking
        self.permissive = permissive
        let me = ServiceRef()
        // From the start of a Disconnect or a sign-out Slack counts as gone and every ask checked
        // before it is refused, and once the reader has dropped what it held the names and the
        // picker's list go too and every module that reads Slack hears so. The next connect makes
        // Slack count again, and every module that reads Slack hears that too. Each chains what
        // was set before. The reader hears of a Disconnect straight away rather than in line, as
        // it has nothing to wait for and Settings waits for it.
        if let account = parts?.account {
            let before = account.onDisconnect
            account.onDisconnect = { [weak reader = parts?.reader] in
                let leaving = me.service?.workspace
                me.service?.going = true
                me.service?.handed.disconnected()
                await before()
                await reader?.disconnected()
                me.service?.gone(leaving)
            }
            let connected = account.onConnect
            account.onConnect = {
                connected()
                me.service?.going = false
                if let service = me.service { service.onConnection(service.workspace) }
            }
        }
        me.service = self
        // The reader calls its handler on its own actor, so the update hops to the main actor.
        if let reader = parts?.reader {
            Task {
                await reader.setOnUpdate { channels in
                    Task { @MainActor in me.service?.onUpdate(channels) }
                }
            }
        }
    }

    // MARK: Calls

    package func channels(for module: CallingModule) async -> Result<[SlackChannel], CallRefusal> {
        await waitForReader()
        let ask: Ask
        switch ready(module) {
        case .success(let ready): ask = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let result = await ask.reader.names(chosen(module.id), for: module.id, seen: ask.seen)
        // A channel unticked while the names were looked up isn't the module's any more.
        let now = Set(chosen(module.id))
        let found = result.map { list in list.filter { now.contains($0.id) } }
            .mapError(Self.namesRefusal)
        let answer = handOver(found, to: ask, module, part: .channels)
        if case .success(let list) = answer { noteChannelNames(list) }
        return answer
    }

    package func history(channel: String, limit: Int, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        await waitForReader()
        let ask: Ask
        switch ready(module, channel: channel) {
        case .success(let ready): ask = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let answer: Result<SlackPage, CallRefusal>
        switch await ask.reader.history(channel, limit: limit, for: module.id, seen: ask.seen) {
        case .success(let page): answer = .success(await Self.cut(page, thread: false))
        case .failure(let problem): answer = .failure(Self.readRefusal(problem))
        }
        return handOver(answer, to: ask, module, channel: channel, part: .history, target: channel)
    }

    package func thread(channel: String, ts: String, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        await waitForReader()
        let ask: Ask
        switch ready(module, channel: channel) {
        case .success(let ready): ask = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let answer: Result<SlackPage, CallRefusal>
        switch await ask.reader.thread(channel, ts: ts, for: module.id, seen: ask.seen) {
        case .success(let page): answer = .success(await Self.cut(page, thread: true))
        case .failure(let problem): answer = .failure(Self.readRefusal(problem))
        }
        return handOver(answer, to: ask, module, channel: channel, part: .thread, target: channel)
    }

    package func user(id: String, for module: CallingModule) async
        -> Result<SlackUser?, CallRefusal>
    {
        await waitForReader()
        let ask: Ask
        switch ready(module) {
        case .success(let ready): ask = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let found = await ask.reader.user(id, for: module.id, seen: ask.seen)
            .mapError(Self.refusal)
        let answer = found.map { name in name.map { SlackUser(id: id, name: $0) } }
        return handOver(answer, to: ask, module, part: .user)
    }

    // MARK: The connection, names and the picker's list

    // The id of the workspace Bifrost is connected to, which every channel in force belongs to, or
    // nil while it isn't connected to one. A connection that Slack signed out needs a Connect
    // first, as a build with no account does, and one whose Disconnect or sign-out has started has
    // gone already.
    package var workspace: String? { connection?.teamID }

    private var connection: SlackConnection? {
        guard !going, case .connected(let connection)? = parts?.account.state else { return nil }
        return connection
    }

    // True while Bifrost holds a working Slack connection.
    package var isConnected: Bool { workspace != nil }

    // The channel's name for Settings while Slack's connected, once a picker's list or a module's
    // own channel list has given it this run, or nil. Names are never stored, so after a relaunch
    // Settings shows the ids until one of those brings them back.
    package func channelName(_ id: String) -> String? {
        isConnected ? names[id] : nil
    }

    // Keeps the channels' names in memory for Settings, while Slack's connected, so a name that
    // comes in once a Disconnect or a sign-out has started isn't kept past it.
    func noteChannelNames(_ list: [SlackChannel]) {
        guard isConnected else { return }
        for channel in list { names[channel.id] = channel.name }
    }

    // Every public channel in the workspace for the module's picker, with the workspace and what
    // the module reads there. The workspace's id and name are the connection's as the list was
    // asked for, and the list is refused once that's gone, so all of it is from one connection. The
    // name came with the sign-in, so it costs no request. It's notConnected while Slack isn't
    // connected, in which case the reader isn't asked. While a picker's on the desk the list is
    // kept for its Save, and Settings gets the names of the channels each module with a picker up
    // already reads, so a picker cancelled after a relaunch still names them. A list that lands
    // once a Disconnect or a sign-out has started keeps nothing, even when Slack has connected
    // again by then, as it may be another workspace's.
    package func channelChoices(for module: String) async -> Result<ChannelChoices, SlackProblem> {
        guard let connection, let reader = parts?.reader else { return .failure(.notConnected) }
        let workspace = SlackWorkspace(id: connection.teamID, name: connection.teamName)
        let seen = handed.picker(in: workspace.id)
        let list: [SlackChannel]
        switch await reader.publicChannels(seen: seen) {
        case .success(let read): list = read
        case .failure(let problem): return .failure(problem)
        }
        guard seen == handed.picker(in: self.workspace) else {
            return .failure(.notConnected)
        }
        let pickers = picking()
        if !pickers.isEmpty {
            pickerList = list
            let read = Set(pickers.flatMap(chosen))
            noteChannelNames(list.filter { read.contains($0.id) })
        }
        return .success(
            ChannelChoices(workspace: workspace, channels: list, chosen: chosen(module)))
    }

    // The newest list a picker loaded, for a Save to name the channels the user ticked. Once no
    // picker is left on the desk the list goes.
    func pickerList(keeping: Bool) -> [SlackChannel] {
        let list = pickerList
        if !keeping { pickerList = [] }
        return list
    }

    // MARK: The reader

    // A run of the module has started, so its end hands the reader the module's stop.
    func runStarted(_ module: String) {
        running.insert(module)
    }

    // Hands the reader the module's stop, after everything handed to it before: its waiting
    // fetches go unless another module asked for them, and what only it read goes a minute later.
    // A call checked before this turn is refused if the stop reaches the reader before the ask or
    // while a read waits for Slack's budget.
    func moduleStopped(_ module: String) {
        handed.stopped(module)
        toReader { await $0.moduleStopped(module) }
    }

    // Hands the reader the channels the module lost, after everything handed to it before, so it
    // lets go of them and can't look up who wrote there any more. A read of one of them checked
    // before this turn is refused if the leave reaches the reader before the ask or while the read
    // waits for Slack's budget. The channel list and a user lookup aren't held to leaves, as the
    // list is cut to the channels chosen now and the reader has let go of who wrote only there.
    func moduleLeft(_ module: String, channels lost: [String]) {
        guard !lost.isEmpty else { return }
        handed.left(module, channels: lost)
        toReader { await $0.moduleLeft(module, channels: lost) }
    }

    // Holds back everything handed to the reader after this until wait ends, once everything
    // handed before it has reached the reader, which a test uses to hold a stop in line. wait
    // never gets the reader, so it can't hand it anything.
    func holdReaderLine(until wait: @escaping @Sendable () async -> Void) {
        toReader { _ in await wait() }
    }

    // Waits until everything handed to the reader so far has reached it, so a Slack call that
    // comes after a run ended, the next run's first among them, or after an untick, can't be
    // overtaken by it.
    func waitForReader() async {
        await readerWork?.value
    }

    // MARK: Lifecycle

    // The run's end stops the reader working for the module, and a second end of the same run,
    // as a Remove of a running module sends, finds nothing to stop.
    package func runEnded(module: String) {
        guard running.remove(module) != nil else { return }
        moduleStopped(module)
    }

    // slack-read turned off stops the reader working for the module, as a run's end does.
    package func revoked(_ permission: ModulePermission, module: String) {
        guard permission == .slackRead, !losingAll else { return }
        moduleStopped(module)
    }

    // MARK: Private

    // Hands the reader the work after everything handed to it before, as stops and channels a
    // module lost have to reach it in turn and ahead of the Slack calls that come after them.
    // It's private, so a stop or a leave only ever reaches the reader through moduleStopped and
    // moduleLeft, which count it for the marks.
    private func toReader(_ work: @escaping @Sendable (SlackReader) async -> Void) {
        guard let reader = parts?.reader else { return }
        let previous = readerWork
        readerWork = Task {
            await previous?.value
            await work(reader)
        }
    }

    // The reader to ask and the mark the ask carries.
    private struct Ask {
        let reader: SlackReader
        let seen: ReaderMark
    }

    // The reader and the ask's mark, when the module may read Slack now: it's on, it holds
    // slack-read, the user chose the channel for it when the call reads one, and Slack's connected,
    // to the workspace they chose it in. slack-read
    // goes first, as a module keeps its channels while the switch is off. The mark is taken here,
    // in the same turn as the check, so it counts every stop and leave handed over before it.
    private func ready(_ module: CallingModule, channel: String? = nil)
        -> Result<Ask, CallRefusal>
    {
        guard module.isOn() else { return .failure(.moduleOff) }
        guard module.allows(.slackRead) else { return .failure(.notAllowed) }
        if let channel {
            switch access(channel, module.id) {
            case .inForce: break
            case .notConnected: return .failure(.slackNotConnected)
            case .notChosen: return .failure(.channelNotChosen)
            }
        }
        guard let workspace, let reader = parts?.reader else {
            return .failure(.slackNotConnected)
        }
        let seen = handed.mark(module.id, channel: channel, in: workspace)
        return .success(Ask(reader: reader, seen: seen))
    }

    // The answer, when the module may still read Slack and the channel, if any, as this last
    // check runs in the same turn as the answer goes back, with the Permissive line of a read
    // that's handed over. Otherwise the refusal the module would get now. An answer from before a
    // Disconnect is refused as well, as Slack can be connected to another workspace by now, and one
    // that has a channel of the same id.
    private func handOver<Answer>(
        _ answer: Result<Answer, CallRefusal>, to ask: Ask, _ module: CallingModule,
        channel: String? = nil, part: PermissivePart, target: String = ""
    ) -> Result<Answer, CallRefusal> {
        if case .failure(let refusal) = ready(module, channel: channel) { return .failure(refusal) }
        guard ask.seen.connections == handed.connections else {
            return .failure(.slackNotConnected)
        }
        if case .success = answer { permissive(part, module.id, target) }
        return answer
    }

    // A Disconnect or a sign-out has dropped what the reader held: the names and the picker's list
    // go, every module that reads Slack hears which workspace went, and every module that held
    // slack-read has lost what it could read.
    private func gone(_ workspace: String?) {
        names = [:]
        pickerList = []
        onConnection(workspace)
        let lost = readers()
        guard !lost.isEmpty else { return }
        losingAll = true
        onLost(.slackRead, lost)
        losingAll = false
    }

    // Names that didn't come within the reader's wait are Bifrost waiting its turn, not Slack
    // failing, and the lookups go on, so the module hears too-fast and its next ask has them,
    // rather than call-failed, which the framework takes as the end of the read until Refresh.
    private static func namesRefusal(_ problem: SlackProblem) -> CallRefusal {
        if case .rateLimited = problem { return .tooFast }
        return refusal(problem)
    }

    // A read of a channel that's gone or isn't public says so, so the framework's hooks take the
    // old page away rather than keep it for a retry that can't work. The channel's one the user
    // ticked, and slack.channels leaves it out too, so it tells the module nothing more. Any other
    // code that empties a channel, one Bifrost doesn't know among them, doesn't say which of those
    // it is, or that it's either.
    private static func readRefusal(_ problem: SlackProblem) -> CallRefusal {
        SlackCodes.isGone(problem) ? .channelNotReadable : refusal(problem)
    }

    private static func refusal(_ problem: SlackProblem) -> CallRefusal {
        switch problem {
        case .notConnected, .needsConnect: .slackNotConnected
        case .notSeen: .badInput
        case .channelLeft: .channelNotChosen
        case .moduleStopped: .moduleOff
        case .offline, .rateLimited, .slack, .badAnswer, .noRotation, .keychain: .callFailed
        }
    }

    // The page as fitted cuts it, before the last check, as it measures each message as it goes,
    // off the main actor. The generated serve fits it again for the router, which keeps every
    // message of a page that already fits.
    @concurrent
    private static func cut(_ page: SlackPage, thread: Bool) async -> SlackPage {
        page.cut(thread: thread)
    }
}

// The workspace a channel list is from: its team's id, which the channels are kept under, and the
// name Slack gave with the sign-in, which is only there to show.
package struct SlackWorkspace: Sendable, Equatable {
    package let id: String
    package let name: String

    package init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

// What a module's channel picker offers: the workspace Slack's connected to, its public channels,
// and the ones the module reads there now. The picker shows and saves from this one value, so the
// name it shows is always of the workspace the channels are in.
package struct ChannelChoices: Sendable, Equatable {
    package let workspace: SlackWorkspace
    package let channels: [SlackChannel]
    package let chosen: [String]

    package init(workspace: SlackWorkspace, channels: [SlackChannel], chosen: [String]) {
        self.workspace = workspace
        self.channels = channels
        self.chosen = chosen
    }
}

// Lets the init hand the account and the reader closures that reach the service, which only
// exists once every stored property is set.
@MainActor
private final class ServiceRef {
    weak var service: SlackService?
}
