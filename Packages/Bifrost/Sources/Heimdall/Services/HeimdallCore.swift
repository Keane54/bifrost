import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation
import Observation

// Heimdall's side of every module call: it owns heimdall.json and the desk, holds each
// capability's service, and gives each run a router bound to its own module. Only a build with
// the host makes one, and it opens heimdall.json in the background as soon as it's made, after
// the jobs service has emptied the job root, so nothing a job left behind at the last quit
// survives. Every call waits for the store. It tells each service as a module's run ends, a
// permission goes off, a module's removed and Bifrost quits, walking lifecycle in core.json's
// order.
//
// A service checks the module's grant again from the in-memory record in the same main-actor
// turn as its side effect, so a permission switched off while a call waited lets nothing
// through.
@MainActor
@Observable
package final class HeimdallCore {
    package let desk: HeimdallDesk
    // Each module's own storage.
    package let storageService: StorageService
    // Modules' notifications.
    package let notifyService: NotifyService
    // The sessions, usage and service status modules read.
    package let bifrostDataService: BifrostDataService
    // Module jobs, whose policy and count read and write the module's record.
    package let jobsService: JobsService
    // The job queue, which tests still reach here until jobs' step 8 part.
    package var jobs: ModuleJobs { jobsService.queue }
    // Modules' Discuss requests and DiscussButton presses, which it hands the desk.
    package let discussService: DiscussService
    // Slack's account, in a build that can connect it.
    package let slack: SlackParts?

    // Goes up on every change to a record, so a view that reads one redraws when it changes.
    private var changes = 0
    // The names of the modules' chosen channels this run, for Settings, by id, from the list a
    // picker loaded. They live in memory only, as names are never stored, and go when Slack
    // disconnects or signs out.
    private var channelNames: [String: String] = [:]
    // True from the moment a Disconnect or a sign-out starts until the next connect. The account
    // still says it's connected while it revokes the tokens at Slack, but nothing should read
    // Slack or keep a name from it by then.
    private var slackGoing = false

    @ObservationIgnored private let links: HeimdallLinks
    // The caps on every module's calls, which a sample mode run's router keeps as well.
    @ObservationIgnored let limits: CallLimits
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let opening: Task<HeimdallStore, Never>
    @ObservationIgnored private var store: HeimdallStore?
    // The newest module each router was made for, which the job queue reads its policy from.
    @ObservationIgnored private var modules: [String: ModuleEntry] = [:]
    // The services that hear of each module's run ending, its permissions going off, its Remove
    // and the quit, in core.json's order. A test adds one of its own to hear them too.
    @ObservationIgnored var lifecycle: [any CapabilityService]
    @ObservationIgnored private var forgetting: [String: Task<Void, Never>] = [:]
    // The save of the newest records, which waitForWrites waits for.
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    // Changes made before heimdall.json opened, which opened applies in order before anything
    // reads a record.
    @ObservationIgnored private var pending: [@MainActor (HeimdallStore) -> Void] = []
    @ObservationIgnored private var stopped = false
    // The switch-on asks still waiting on the user, so a second press of the same switch while
    // its approval shows hands back the same ask rather than queueing another.
    @ObservationIgnored private var switchingOn: [SwitchOn: Task<Void, Never>] = [:]
    // Each module's channel picker while it's on the desk, so a second Choose channels… while it
    // shows hands back the same one rather than queueing another.
    @ObservationIgnored private var choosing: [String: Task<Void, Never>] = [:]
    // The newest channel list a picker loaded, kept only while a picker's on the desk and Slack's
    // connected, so a Save can give Settings the names of the channels the user ticked.
    @ObservationIgnored private var pickerList: [SlackChannel] = []
    // Runs when what a module can read in Slack changes, with the module and every channel it
    // gained or lost: a Save in the picker, and slack-read turned off or back on. The hub sends
    // the module an update with them that says the user changed them, so it draws the channels
    // it now has, and asking again for one it's lost tells it that one's gone, even after a read
    // that failed.
    @ObservationIgnored package var onChannelsChanged: @MainActor (String, [String]) -> Void = {
        _, _ in
    }
    // Runs with the channels whose messages the reader has seen change, and with every channel
    // any module reads right after Slack connects and once a Disconnect or a sign-out has
    // dropped what the reader held, so each module asks again and hears what it can read now.
    // connection is true for those two, as the framework's hooks ask again then even after a
    // read that failed. The hub sets it and sends each running module that reads one of them an
    // update.
    @ObservationIgnored package var onSlackUpdate:
        @MainActor (_ channels: [String], _ connection: Bool) -> Void = { _, _ in }
    // The Event log lines of Slack reads, at most one a minute for each module, part and target.
    @ObservationIgnored private var permissiveLog = PermissiveLog()
    @ObservationIgnored private let log: @Sendable (String) -> Void
    @ObservationIgnored private let timeline: Timeline
    // The newest work handed to the reader (toReader), which waits for the work before it, so it
    // all reaches the reader in turn and a Slack call can wait for it.
    @ObservationIgnored private var readerWork: Task<Void, Never>?
    // The links handed to the browser that haven't come back yet, by a number of their own, so
    // waitForBrowser can tell when each has written its line.
    @ObservationIgnored private var browsing: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var browses = 0
    // The listed module of an id, which the hub sets, so a Settings switch can show the approval
    // for a module that hasn't run yet.
    @ObservationIgnored var listed: @MainActor (String) -> ModuleEntry? = { _ in nil }
    // The folders of every module the hub keeps and each folder install's source, which the hub
    // sets, so Discuss refuses them.
    @ObservationIgnored var listedFolders: @MainActor () -> [String] = { [] }
    // Whether a module that came this way may ask now, which the hub sets: a dev module only
    // while Developer mode is on, so its Load, Reload or Settings switch never asks while it's
    // off, and an installed module whenever Bifrost runs.
    @ObservationIgnored var canAsk: @MainActor (ModuleOrigin) -> Bool = { _ in true }

    // jobsRoot is this support folder's own folder under the per-user temporary folder, outside
    // any git work tree. Every line of log goes to the Event log.
    package init(
        supportFolder: URL, jobsRoot: URL, links: HeimdallLinks, limits: CallLimits = .standard,
        slack: SlackParts? = nil, clock: any Clock<Duration>,
        log: @escaping @Sendable (String) -> Void
    ) {
        let me = CoreRef()
        let modulesFolder = supportFolder.appending(path: "Modules", directoryHint: .isDirectory)
        self.links = links
        self.limits = limits
        self.slack = slack
        self.clock = clock
        self.log = log
        timeline = Timeline(clock)
        let storage = StorageService(
            supportFolder: supportFolder, limits: limits, clock: clock,
            isForgetting: { me.core?.forgetting[$0] })
        storageService = storage
        let notify = NotifyService(links: links)
        notifyService = notify
        // A session Discuss started is hidden by the row id and the short id it's recorded under.
        let data = BifrostDataService(
            links: links, hidden: { Set(me.core?.store?.discussSessions ?? []) },
            waitForStart: { await me.core?.desk.waitForStart() })
        bifrostDataService = data
        // The 10-minute wait for a turn counts the time the Mac sleeps, so it's on the
        // continuous clock rather than the app's. A module no router has been made for gets no
        // policy, which refuses its jobs, and a job that starts counts against today's caps from
        // then on, its module's and the one for all modules, the first of a new day starting each
        // count again. Both counts go up in memory in this call, as the queue can start another
        // job straight after.
        let jobs = JobsService(
            limits: limits, clock: ContinuousClock(), root: jobsRoot, links: links,
            policy: { id in
                guard let core = me.core, core.store != nil, let module = core.modules[id] else {
                    return nil
                }
                return core.policy(module)
            },
            count: { id in
                let today = JobsService.today()
                me.core?.update(id) { record in
                    if record.jobDay != today {
                        record.jobDay = today
                        record.jobsToday = 0
                    }
                    record.jobsToday += 1
                }
                me.core?.countInAll(on: today)
            },
            log: log)
        jobsService = jobs
        // Discuss refuses module data and every module's own folder, which the discuss service
        // gives.
        let desk = HeimdallDesk(
            limits: limits, clock: clock,
            roots: { [modulesFolder, jobsRoot] in
                [modulesFolder, jobsRoot] + (me.core?.discussService.moduleFolders() ?? [])
            },
            // The row id a start gives is kept as well as the short id, so the row hides by
            // either.
            startSession: { [links] spec, launched in
                let result = await links.startSession(spec, launched)
                if case .success(let row) = result { me.core?.discussService.recordSession(row) }
                return result
            },
            recordSession: { me.core?.discussService.recordSession($0) },
            open: links.openHeimdall, close: links.closeHeimdall)
        self.desk = desk
        // Every listed module's folder, and the folder of each module a router was made for, so
        // a module that's still running counts as well. A press reads discuss as the record has
        // it now, and a module that's being forgotten has none. A session is kept by its id in
        // heimdall.json, which is open by then, as a request only reaches the desk through the
        // discuss grant, and nothing's granted before it opens.
        let discuss = DiscussService(
            desk: desk,
            folders: {
                guard let core = me.core else { return [] }
                return Set(core.listedFolders() + core.modules.values.map(\.folder)).sorted()
                    .map { URL(filePath: $0, directoryHint: .isDirectory) }
            },
            granted: { module in
                guard let core = me.core, core.forgetting[module.id] == nil else { return false }
                return core.granted(.discuss, to: module)
            },
            addSession: { id in
                guard let core = me.core, let store = core.store else { return }
                core.lastSave = store.addDiscussSession(id)
            })
        discussService = discuss
        lifecycle = [storage, notify, data, jobs, discuss]
        let opening = Task {
            await jobs.emptyRoot()
            return await HeimdallStore.open(folder: supportFolder)
        }
        self.opening = opening
        me.core = self
        // From the start of a Disconnect or a sign-out Slack counts as gone, and once the reader
        // has dropped what it held the core forgets the channel names Settings shows and the list
        // a picker loaded, and every module that reads Slack hears so. The next connect makes
        // Slack count again, and every module that reads Slack hears that too. Each chains what
        // the shell set before, the reader's forgetAll among them.
        if let account = slack?.account {
            let before = account.onDisconnect
            account.onDisconnect = {
                me.core?.slackGoing = true
                await before()
                me.core?.channelNames = [:]
                me.core?.pickerList = []
                me.core?.tellEverySlackModule()
            }
            let connected = account.onConnect
            account.onConnect = {
                connected()
                me.core?.slackGoing = false
                me.core?.tellEverySlackModule()
            }
        }
        // The reader calls its handler on its own actor, so the update hops to the main actor.
        if let reader = slack?.reader {
            Task {
                await reader.setOnUpdate { channels in
                    Task { @MainActor in me.core?.onSlackUpdate(channels, false) }
                }
            }
        }
        Task { [weak self] in
            let store = await opening.value
            self?.opened(store)
        }
    }

    // MARK: Calls

    // A router for one run of the module. isOn is true while the module is listed and may run,
    // which a dev module only may while Developer mode is on, and the run is still the module's
    // current one.
    package func router(
        for entry: ModuleEntry, isOn: @escaping @MainActor @Sendable () -> Bool
    ) -> any CallRouter {
        modules[entry.id] = entry
        let services = CoreServices(
            core: self, module: entry, on: isOn, readSecrets: links.secrets)
        return HeimdallRouter(services: services, limits: limits, clock: clock)
    }

    // MARK: Approvals and records

    // Asks the user when the manifest asks for anything they haven't answered, and on Allow, or
    // when there was nothing to ask, gives the module exactly what its manifest asks for, apart
    // from what they removed.
    package func approve(_ entry: ModuleEntry, kind: ApprovalRequest.Kind) async -> Bool {
        guard await ask(entry, kind: kind) == .allowed else { return false }
        allow(entry)
        return true
    }

    // The question half of approve, which writes nothing, so the hub can check the list again
    // before allow. A module that asks for nothing new starts at once (user decision,
    // 2026-12-01), and at a Reload only the new permissions are marked. A manifest that now
    // suggests a higher daily cap or another model asks for llm-jobs again, and the module's jobs
    // keep the old ones until the user allows the new. Developer mode can go off while the hub
    // reads a dev module's folder or forgets an old id, or while this waits for heimdall.json,
    // and its clear has taken that module's asks off the desk by then, so the ask is cancelled
    // rather than put up after it. That goes for a Load or a Reload that asks for nothing new
    // too, so nothing's added or replaced after Developer mode went off. An installed module
    // asks whatever Developer mode is. An install and an update always go on the desk, even when
    // nothing's new, so the user sees what's going in (user decisions, 2026-12-07), and an update
    // carries the version it replaces and the release's notes.
    func ask(
        _ entry: ModuleEntry, kind: ApprovalRequest.Kind, update: UpdateInfo? = nil
    ) async -> ApprovalOutcome {
        let manifest = entry.manifest
        let store = await openedStore()
        guard !stopped, canAsk(entry.origin) else { return .cancelled }
        let unapproved = store.record(manifest.id)
            .unapproved(in: manifest, standardCap: limits.dailyCap)
        let alwaysAsks = kind == .install || kind == .update
        guard alwaysAsks || !unapproved.isEmpty else { return .allowed }
        return await desk.outcome(
            of: approval(entry, new: Set(unapproved), kind: kind, update: update))
    }

    // What the manifest asks for that the user hasn't answered, the permissions its approval
    // marks New, or nothing until heimdall.json is open.
    func unapproved(in manifest: ModuleManifest) -> [ModulePermission] {
        store?.record(manifest.id).unapproved(in: manifest, standardCap: limits.dailyCap) ?? []
    }

    // The write half of approve. The job suggestion the approval showed is what the user allowed
    // with llm-jobs, and its hosts what they allowed with open-links, unless they've turned that
    // permission off, when the module asked them nothing about it and the switch's own approval
    // takes the manifest's once they turn it back on. A manifest that no longer asks for
    // open-links leaves no hosts, and one that no longer asks for slack-read leaves no channels,
    // so a later version that asks again starts from nothing, as its grant does.
    //
    // An Allow that gives slack-read to a module that didn't have it, with no channels chosen,
    // puts the channel picker on the desk after the approval. It's only for that move, as every
    // Load, Reload, install and update comes through here, and a module whose user cancelled the
    // picker shouldn't see it again at each Reload. A module that no longer has slack-read loses
    // a picker that's still on the desk, and one that no longer has open-links its link confirm.
    func allow(_ module: ModuleEntry) {
        let manifest = module.manifest
        let id = manifest.id
        let reads = manifest.permissions.contains { $0.permission == .slackRead }
        whenOpen { [weak self] store in
            guard let self else { return }
            let hadSlack = store.record(id).grants.allowed.contains(.slackRead)
            update(id) { record in
                record.grants.allow(manifest)
                if !record.grants.removed.contains(.jobs) { record.suggests = manifest.suggests }
                if !record.grants.removed.contains(.openLinks) {
                    record.hosts = manifest.linkHosts
                }
                if !reads, !record.grants.removed.contains(.slackRead) { record.channels = [] }
            }
            let now = store.record(id)
            if !now.grants.allowed.contains(.openLinks) { desk.drop(module: id, only: .link) }
            if !now.grants.allowed.contains(.slackRead) {
                desk.drop(module: id, only: .channels)
            } else if !hadSlack, now.channels.isEmpty {
                startPicking(module)
            }
        }
    }

    // Removes everything Bifrost keeps for the module: its jobs end, its Discuss request and
    // channel picker go, its Reload and switch approvals are answered No, its record is deleted,
    // and each service forgets it, which deletes its storage and, once the module's jobs have
    // ended, empties its job folder, as a run empties its folder again at its end, so nothing can
    // bring it back. A call that needs the storage meanwhile waits for all of this.
    package func forget(_ id: String) async {
        await startForget(id).value
    }

    // The forget, started now: everything in memory goes at once, each service hears the run's
    // end in this turn, which cancels the module's jobs, and the services' forgets and the files
    // follow in the task, which ends once they've gone.
    func startForget(_ id: String) -> Task<Void, Never> {
        for service in lifecycle { service.runEnded(module: id) }
        desk.drop(module: id)
        desk.refuseChanges(of: id)
        modules[id] = nil
        whenOpen { [weak self] store in self?.forgetRecord(id, in: store) }
        let previous = forgetting[id]
        let services = lifecycle
        let work = Task {
            await previous?.value
            // The newest save holds the forget, whether it ran now or once the store opened.
            _ = await openedStore()
            await lastSave?.value
            for service in services { await service.forget(module: id) }
        }
        forgetting[id] = work
        Task {
            await work.value
            if forgetting[id] == work { forgetting[id] = nil }
        }
        return work
    }

    // What Heimdall keeps for the module, or an empty record until heimdall.json is open.
    package func record(_ id: String) -> ModuleRecord {
        _ = changes
        return store?.record(id) ?? ModuleRecord()
    }

    // What the job queue reads for the module: its grants, the model and cap the user picked,
    // else the manifest's suggestion the user last allowed, else the standard, the jobs it's
    // started today, and the cap for all modules with the jobs every module has started today.
    package func policy(_ entry: ModuleEntry) -> JobPolicy {
        let manifest = entry.manifest
        let kept = record(manifest.id)
        let today = JobsService.today()
        let inAll = jobsInAll(on: today)
        return JobPolicy(
            allowed: kept.grants.has(.jobs, in: manifest),
            auto: kept.grants.has(.jobsAuto, in: manifest),
            model: kept.model ?? kept.suggests?.model ?? .standard,
            cap: kept.dailyCap ?? kept.suggests?.dailyCap ?? limits.dailyCap,
            usedToday: kept.usedToday(today), capInAll: inAll.cap, usedTodayInAll: inAll.used)
    }

    // How many jobs every module together has started today and the cap on them, for Settings.
    package func jobsInAll() -> (used: Int, cap: Int) {
        jobsInAll(on: JobsService.today())
    }

    // The cap on every module's jobs together. One Settings wouldn't take is ignored, and nil is
    // the standard. Lowering it ends no job that's running, but a waiting one ends at its turn.
    package func setDailyCapInAll(_ cap: Int?) {
        if let cap, !limits.dailyCapInAllRange.contains(cap) { return }
        whenOpen { [weak self] store in
            guard let self else { return }
            lastSave = store.setDailyCapInAll(cap)
            changes += 1
        }
    }

    // A Settings switch. Off takes the permission away at once, ends the module's jobs for
    // llm-jobs, its Discuss request for discuss, its channel picker and the reader's queued
    // fetches for slack-read and its link confirm for open-links, and leaves the record's channels
    // and hosts, so slack-read turned back on reads the same channels. On asks first, with the
    // permission marked New, and only Allow turns it back on, as only the user's Allow in
    // Heimdall's panel ever gives a module a permission. llm-jobs-auto turned on lets a waiting
    // job start at once. A second On for the same switch while it still asks gives back the ask
    // that's waiting, and On for a dev module while Developer mode is off asks nothing.
    @discardableResult
    package func setPermission(_ permission: ModulePermission, on: Bool, module id: String)
        -> Task<Void, Never>
    {
        guard on else {
            change(id) { $0.grants.set(permission, on: false) }
            switch permission {
            case .discuss: desk.drop(module: id, only: .discuss)
            case .slackRead:
                desk.drop(module: id, only: .channels)
                toReader { await $0.moduleStopped(id) }
                tell(id, channels(of: id))
            case .openLinks: desk.drop(module: id, only: .link)
            case .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .jobsAuto:
                break
            }
            tellRevoked(permission, modules: [id])
            return Task {}
        }
        let key = SwitchOn(module: id, permission: permission)
        if let asking = switchingOn[key] { return asking }
        let asking = Task {
            await turnOn(permission, module: id)
            switchingOn[key] = nil
        }
        switchingOn[key] = asking
        return asking
    }

    // nil follows the manifest's suggestion, then the standard.
    package func setModel(_ model: ModelChoice?, module id: String) {
        change(id) { $0.model = model }
    }

    // A cap Settings wouldn't take is ignored, and nil follows the manifest, then the standard.
    package func setDailyCap(_ cap: Int?, module id: String) {
        if let cap, !limits.dailyCapRange.contains(cap) { return }
        change(id) { $0.dailyCap = cap }
    }

    // The Slack channels the user chose for the module in Heimdall's picker, kept as Heimdall
    // keeps them (ModuleRecord.chosen), so heimdall.json never holds a name, a direct message or
    // more than 20. Only a module that's listed or running and asks for slack-read gets any, so
    // a Save that lands after a Remove, or between an install's forget and its Allow, can't leave
    // channels behind for a module that's gone or hand them to the next one with its id.
    // A change tells the module (onChannelsChanged), a channel it loses is let go of in the
    // reader, so it can't look up who wrote there any more, and a Save of the same channels
    // changes nothing.
    package func setChannels(_ ids: [String], module id: String) {
        guard !stopped, forgetting[id] == nil, let module = listed(id) ?? modules[id],
            module.manifest.permissions.contains(where: { $0.permission == .slackRead })
        else { return }
        let chosen = ModuleRecord.chosen(ids)
        whenOpen { [weak self] store in
            guard let self else { return }
            let before = store.record(id).channels
            guard before != chosen else { return }
            update(id) { $0.channels = chosen }
            let lost = before.filter { !chosen.contains($0) }
            if !lost.isEmpty { toReader { await $0.moduleLeft(id, channels: lost) } }
            tell(id, chosen + lost)
        }
    }

    // The channels the user chose for the module, which slack-read reads, as ids.
    package func channels(of id: String) -> [String] {
        record(id).channels
    }

    // Puts the module's channel picker on the desk, from Choose channels… on its slack-read row
    // in Settings, and gives the task that waits for the user's Save or Cancel. A second press
    // while it's on the desk gives the same task. It's for a listed module that holds slack-read
    // and may ask now, so a dev module's picker never opens while Developer mode is off. Only
    // Heimdall opens a picker, never a module.
    @discardableResult
    package func chooseChannels(for id: String) -> Task<Void, Never> {
        if let picking = choosing[id] { return picking }
        guard let module = listed(id) ?? modules[id] else { return Task {} }
        return startPicking(module)
    }

    // Every public channel in the workspace for Heimdall's picker, or notConnected while Slack
    // isn't connected, in which case the reader isn't asked. While a picker's on the desk the
    // list is kept for its Save, and Settings gets the names of the channels each module with a
    // picker up already reads, so a picker cancelled after a relaunch still names them. A list
    // that lands once a Disconnect or a sign-out has started keeps nothing.
    package func publicChannels() async -> Result<[SlackChannel], SlackProblem> {
        guard isSlackConnected, let reader = slack?.reader else { return .failure(.notConnected) }
        let result = await reader.publicChannels()
        guard case .success(let list) = result else { return result }
        guard isSlackConnected else { return .failure(.notConnected) }
        if !choosing.isEmpty {
            pickerList = list
            let chosen = Set(choosing.keys.flatMap(channels(of:)))
            noteChannelNames(list.filter { chosen.contains($0.id) })
        }
        return result
    }

    // The channel's name for Settings while Slack's connected, once a picker's list or a
    // module's own channel list (noteChannelNames) has given it this run, or nil. Names are
    // never stored, so after a relaunch Settings shows the ids until one of those brings them
    // back.
    package func channelName(_ id: String) -> String? {
        isSlackConnected ? channelNames[id] : nil
    }

    // Keeps the channels' names in memory for Settings, while Slack's connected, so a name that
    // comes in once a Disconnect or a sign-out has started isn't kept past it.
    func noteChannelNames(_ channels: [SlackChannel]) {
        guard isSlackConnected else { return }
        for channel in channels { channelNames[channel.id] = channel.name }
    }

    // True while Bifrost holds a working Slack connection. One that Slack signed out needs a
    // Connect first, as a build with no account does, and one whose Disconnect or sign-out has
    // started has gone already.
    package var isSlackConnected: Bool {
        guard !slackGoing, case .connected? = slack?.account.state else { return false }
        return true
    }

    // A press of the module's DiscussButton, from the discuss service, which the hub reaches
    // here until discuss's step 8 part.
    package func discussFromButton(_ request: DiscussRequest, module: ModuleEntry) {
        discussService.fromButton(request, module: module)
    }

    // MARK: Links

    // True while a press of the module's SourceLink to the target would do anything, which the
    // hub hands the block so a dead link draws off: a Slack message while the module holds
    // slack-read, the user chose the channel for it, Slack's connected and the workspace's
    // address is Slack's, and a web link while it holds open-links. It reads the observed record
    // and Slack's state, so the block follows each change.
    package func canOpenLink(_ target: SourceLinkTarget, module: ModuleEntry) -> Bool {
        guard !stopped, forgetting[module.id] == nil else { return false }
        switch target {
        case .slack(let channel, let ts, let thread):
            return slackLink(channel: channel, ts: ts, thread: thread, module: module) != nil
        case .web:
            return linkHosts(module) != nil
        }
    }

    // A press of the module's SourceLink, which goes straight to Heimdall and never through the
    // module, so a module can't open anything without the user's own click. Everything is read
    // again in this same turn. A Slack message opens the link Heimdall builds from the
    // workspace's own address, with no confirm. A web link needs open-links, and goes through
    // the link rule with the hosts the user allowed that the manifest still names and every
    // secret Bifrost holds: one that looks like it holds a secret is refused, with Heimdall's
    // notice when the desk is free, one to an allowed host opens straight away, and any other
    // puts the confirm on the desk when it's free, as a DiscussButton's press does, so a press
    // while the desk is busy asks nothing. Each open, ask and refusal writes its Event log line,
    // an open once the browser has it.
    package func openLink(_ target: SourceLinkTarget, module: ModuleEntry) {
        let id = module.id
        guard !stopped, forgetting[id] == nil else { return }
        switch target {
        case .slack(let channel, let ts, let thread):
            guard let url = slackLink(channel: channel, ts: ts, thread: thread, module: module)
            else { return }
            browse(url) { [weak self] in
                self?.notePermissive(.slackLink, module: id, target: channel)
            }
        case .web(let url):
            guard let allowed = linkHosts(module), let host = LinkRule.host(of: url) else {
                return
            }
            switch LinkRule.decide(url, allowed: allowed, secrets: links.secrets()) {
            case .open:
                browse(url) { [weak self] in
                    self?.notePermissive(.linkOpened, module: id, target: host)
                }
            case .ask:
                let ask = LinkAsk(
                    module: id, moduleName: module.manifest.name, source: module.source, url: url)
                if desk.confirmLink(ask, open: { [weak self] in self?.confirmLink($0) }) {
                    notePermissive(.linkAsked, module: id, target: host)
                }
            case .refused:
                refuse(host, module: module)
            }
        }
    }

    // The user's Open link in the confirm. The module may have been removed, lost open-links
    // or gone with Developer mode while the confirm showed, and a refresh may have brought
    // Bifrost a new secret, so it has to be listed and hold open-links still, and the rule runs
    // again with the secrets as they are now. A link the rule now refuses gets the notice.
    func confirmLink(_ ask: LinkAsk) {
        let id = ask.module
        guard !stopped, forgetting[id] == nil, let module = listed(id), canAsk(module.origin),
            let allowed = linkHosts(module), let host = LinkRule.host(of: ask.url)
        else { return }
        switch LinkRule.decide(ask.url, allowed: allowed, secrets: links.secrets()) {
        case .open, .ask:
            browse(ask.url) { [weak self] in
                self?.notePermissive(.linkOpened, module: id, target: host)
            }
        case .refused:
            refuse(host, module: module)
        }
    }

    // Refuses everything after, as Bifrost quits, and each service stops too, which ends every job
    // at once.
    package func stopAll() {
        stopped = true
        for service in lifecycle { service.stopAll() }
    }

    // Waits until heimdall.json has opened, which makes the Modules folder.
    package func waitForOpen() async {
        _ = await openedStore()
    }

    // Waits until every forget has finished, each service has flushed, so each storage's newest
    // values are on disk, and heimdall.json holds the newest records, changes made before it
    // opened included, so a quit keeps them.
    func waitForWrites() async {
        if !pending.isEmpty { _ = await openedStore() }
        for task in forgetting.values { await task.value }
        for service in lifecycle { await service.flush() }
        await lastSave?.value
    }

    // MARK: For the services

    // False once Bifrost is quitting.
    var isRunning: Bool { !stopped }

    // The grant once heimdall.json is open.
    func has(_ permission: ModulePermission, in module: ModuleEntry) async -> Bool {
        let store = await openedStore()
        return store.record(module.id).grants.has(permission, in: module.manifest)
    }

    // The grant as the record has it right now, with no wait, for a service to check in the same
    // turn as its side effect. Nothing is granted before heimdall.json is open.
    func granted(_ permission: ModulePermission, to module: ModuleEntry) -> Bool {
        store?.record(module.id).grants.has(permission, in: module.manifest) ?? false
    }

    // True when the user chose the Slack channel for the module, once heimdall.json is open.
    func hasChannel(_ channel: String, in module: ModuleEntry) async -> Bool {
        await openedStore().record(module.id).channels.contains(channel)
    }

    // Writes the Event log line of a Permissive read, unless the same module, part and target
    // had one in the last minute.
    func notePermissive(_ part: PermissivePart, module: String, target: String = "") {
        guard
            let line = permissiveLog.line(
                module: module, part: part, target: target, at: timeline.now())
        else { return }
        log(line)
    }

    // A module's run has ended, so each service hears so, which ends its jobs, running or
    // waiting, and the reader drops the fetches only it was waiting for and lets go of what only
    // it read. The hub calls it as each run ends.
    func runEnded(_ id: String) {
        for service in lifecycle { service.runEnded(module: id) }
        moduleStopped(id)
    }

    // The reader's half of a run's end, which runEnded calls.
    func moduleStopped(_ id: String) {
        toReader { await $0.moduleStopped(id) }
    }

    // Hands the reader the work after everything handed to it before, as stops and channels a
    // module lost have to reach it in turn and ahead of the Slack calls that come after them.
    func toReader(_ work: @escaping @Sendable (SlackReader) async -> Void) {
        guard let reader = slack?.reader else { return }
        let previous = readerWork
        readerWork = Task {
            await previous?.value
            await work(reader)
        }
    }

    // Waits until every link handed to the browser so far has come back from it, and written its
    // line when the browser took it.
    func waitForBrowser() async {
        while let open = browsing.values.first { await open.value }
    }

    // Waits until everything handed to the reader so far has reached it, so a Slack call that
    // comes after a run ended, the next run's first among them, or after an untick, can't be
    // overtaken by it.
    func waitForReader() async {
        await readerWork?.value
    }

    // The module's storage, from its service.
    func storage(for id: String, while isOn: @MainActor () -> Bool) async -> ModuleStorage? {
        await storageService.storage(for: id, while: { isOn() })
    }

    // A notification from the module, straight to its service's send with no grant check, which
    // the shell's tests use until notify's step 8 part.
    func notify(from module: ModuleEntry, title: String, body: String) {
        notifyService.send(from: module, title: title, body: body)
    }

    // Bifrost's sessions apart from the ones Discuss started, from the bifrost-data service, which
    // the shell's tests use until bifrost-data's step 8 part.
    func listedSessions() -> [SessionSummary] {
        bifrostDataService.listed()
    }

    func usage() -> UsageSummary? { links.usage() }

    func serviceStatus() -> [ServiceSummary] { links.serviceStatus() }

    // MARK: Private

    // The approval for the module's manifest, with the terms of its jobs when it asks for them,
    // whether Slack's connected when the Allow would give slack-read to a module with no
    // channels chosen, so the approval says what comes after the Allow only when the picker
    // follows it, and for an install or an update the version going in.
    private func approval(
        _ module: ModuleEntry, new: Set<ModulePermission>, kind: ApprovalRequest.Kind,
        update: UpdateInfo? = nil
    ) -> ApprovalRequest {
        let manifest = module.manifest
        let jobs = manifest.permissions.contains { $0.permission == .jobs }
        let reads =
            new.contains(.slackRead) && (store?.record(manifest.id).channels.isEmpty ?? true)
        let versioned = kind == .install || kind == .update
        return ApprovalRequest(
            module: manifest.id, name: manifest.name, source: module.source, tier: manifest.tier,
            permissions: manifest.permissions, new: new, kind: kind,
            jobs: jobs ? JobTerms(manifest.suggests, standardCap: limits.dailyCap) : nil,
            version: versioned ? manifest.version.text : nil, fromVersion: update?.from,
            notes: update?.notes, slackConnected: reads ? isSlackConnected : nil)
    }

    // Puts the module's channel picker on the desk, ticked with the channels it reads now, unless
    // one's already there for it, and saves what the user ticks. The picker goes up in this same
    // turn, so a switch turned off or a forget straight after takes it off again. Nothing opens
    // for a module that's being forgotten, doesn't hold slack-read or may not ask now, and a
    // Save is checked again in the same turn as it's written, as the module may have been
    // removed, lost slack-read or gone with Developer mode while the user chose. The names of the
    // channels saved stay in memory for Settings, unless Slack has started going meanwhile.
    @discardableResult
    private func startPicking(_ module: ModuleEntry) -> Task<Void, Never> {
        let id = module.id
        if let picking = choosing[id] { return picking }
        guard !stopped, forgetting[id] == nil, canAsk(module.origin),
            granted(.slackRead, to: module)
        else { return Task {} }
        let pick = ChannelPick(
            module: id, moduleName: module.manifest.name, source: module.source,
            chosen: channels(of: id), ownApp: slack?.account.app.isOwn ?? false)
        let picking = Task.immediate { [self] in
            let picked = await desk.pick(pick)
            choosing[id] = nil
            let list = pickerList
            if choosing.isEmpty { pickerList = [] }
            guard let picked, !stopped, forgetting[id] == nil, canAsk(module.origin),
                let now = listed(id) ?? modules[id], granted(.slackRead, to: now)
            else { return }
            setChannels(picked, module: id)
            let saved = Set(channels(of: id))
            noteChannelNames(list.filter { saved.contains($0.id) })
        }
        choosing[id] = picking
        return picking
    }

    // The hosts the module may open links to straight away, or nil while it doesn't hold
    // open-links, when its web links are off: the ones the user allowed that the manifest still
    // names, which is empty when every link asks.
    private func linkHosts(_ module: ModuleEntry) -> [String]? {
        record(module.id).allowedHosts(in: module.manifest)
    }

    // The link to a Slack message, while the module may open it: it holds slack-read, the user
    // chose the channel for it, Slack's connected and the workspace's address is Slack's.
    private func slackLink(channel: String, ts: String, thread: String?, module: ModuleEntry)
        -> URL?
    {
        let kept = record(module.id)
        guard kept.grants.has(.slackRead, in: module.manifest), kept.channels.contains(channel),
            isSlackConnected, case .connected(let connection)? = slack?.account.state
        else { return nil }
        return LinkRule.slackURL(
            teamURL: connection.teamURL, channel: channel, ts: ts, thread: thread)
    }

    // Hands the link to the browser, and writes the Event log line once it has it.
    private func browse(_ url: URL, then logged: @escaping @MainActor () -> Void) {
        let open = links.openInBrowser
        browses += 1
        let number = browses
        browsing[number] = Task { [weak self] in
            if await open(url) { logged() }
            self?.browsing[number] = nil
        }
    }

    // A link that looked like it held a secret: its line, and the notice when the desk is free.
    private func refuse(_ host: String, module: ModuleEntry) {
        notePermissive(.linkRefused, module: module.id, target: host)
        _ = desk.refuseLink(moduleName: module.manifest.name)
    }

    // Tells each service the modules lost the permission, once its grant's change is made, or
    // queued until heimdall.json opens, and its desk items have gone.
    private func tellRevoked(_ permission: ModulePermission, modules ids: [String]) {
        for id in ids {
            for service in lifecycle { service.revoked(permission, module: id) }
        }
    }

    // Tells the module its channels changed, when there's anything to tell.
    private func tell(_ id: String, _ channels: [String]) {
        guard !channels.isEmpty else { return }
        onChannelsChanged(id, channels)
    }

    // Tells every module that reads Slack about all its channels, as Slack has connected or
    // gone, by handing the hub every channel any module has chosen as a change of connection.
    private func tellEverySlackModule() {
        guard let store else { return }
        var all: [String] = []
        for id in store.records.keys.sorted() {
            for channel in store.record(id).channels where !all.contains(channel) {
                all.append(channel)
            }
        }
        guard !all.isEmpty else { return }
        onSlackUpdate(all, true)
    }

    // Applies the changes made before the store opened, in order, in the same turn as the store
    // becomes readable, so has() and record() never see it without them.
    private func opened(_ store: HeimdallStore) {
        guard self.store == nil else { return }
        self.store = store
        let waiting = pending
        pending = []
        for change in waiting { change(store) }
        changes += 1
    }

    private func openedStore() async -> HeimdallStore {
        if let store { return store }
        let store = await opening.value
        opened(store)
        return self.store ?? store
    }

    // Changes the record now, or once heimdall.json is open, in the order the changes came.
    private func change(_ id: String, _ edit: @escaping (inout ModuleRecord) -> Void) {
        whenOpen { [weak self] _ in self?.update(id, edit) }
    }

    private func whenOpen(_ change: @escaping @MainActor (HeimdallStore) -> Void) {
        if let store {
            change(store)
        } else {
            pending.append(change)
        }
    }

    private func update(_ id: String, _ edit: (inout ModuleRecord) -> Void) {
        guard let store else { return }
        lastSave = store.update(id, edit)
        changes += 1
    }

    // The jobs every module together started on the day and the cap on them, the standard until
    // heimdall.json is open. It reads changes, so a view that shows it redraws as either moves.
    private func jobsInAll(on day: String) -> (used: Int, cap: Int) {
        _ = changes
        return (store?.usedInAll(on: day) ?? 0, store?.dailyCapInAll ?? limits.dailyCapInAll)
    }

    // A job that started counts against the cap for all modules, which a Remove never takes back.
    private func countInAll(on day: String) {
        guard let store else { return }
        lastSave = store.countJobInAll(on: day)
        changes += 1
    }

    // Drops the record, and only saves when there was one, as every Load forgets its id first.
    private func forgetRecord(_ id: String, in store: HeimdallStore) {
        guard store.records[id] != nil else { return }
        lastSave = store.forget(id)
        changes += 1
    }

    // The Allow of llm-jobs allows the job terms the approval showed too, and the Allow of
    // open-links the hosts it showed, so hosts from before the switch went off never come back.
    // slack-read back on reads the channels it kept, and the module hears so, or with none
    // chosen the picker comes up, as the approval said it would.
    private func turnOn(_ permission: ModulePermission, module id: String) async {
        let store = await openedStore()
        guard let module = listed(id) ?? modules[id], canAsk(module.origin), !stopped else {
            return
        }
        let manifest = module.manifest
        guard manifest.permissions.contains(where: { $0.permission == permission }),
            !store.record(id).grants.has(permission, in: manifest)
        else { return }
        let allowed = await desk.ask(approval(module, new: [permission], kind: .switchedOn))
        // The module may have been removed, or Developer mode turned off for a dev module, while
        // the user answered.
        guard allowed, !stopped, forgetting[id] == nil, let now = listed(id) ?? modules[id],
            canAsk(now.origin)
        else { return }
        update(id) { record in
            record.grants.set(permission, on: true)
            if permission == .jobs { record.suggests = manifest.suggests }
            if permission == .openLinks { record.hosts = manifest.linkHosts }
        }
        if permission == .jobsAuto { jobsService.refresh(id) }
        if permission == .slackRead {
            let chosen = store.record(id).channels
            if chosen.isEmpty { startPicking(now) } else { tell(id, chosen) }
        }
    }
}

// Lets the init hand the services and the desk closures that reach the core, which only exists
// once they're made.
@MainActor
private final class CoreRef {
    weak var core: HeimdallCore?
}

// One module's Settings switch for one permission.
private struct SwitchOn: Hashable {
    let module: String
    let permission: ModulePermission
}

// The services of one module's router. Each one checks that the module is still on and still
// holds the call's permission in the same main-actor turn as it starts its work, and starts that
// work before its first await.
private struct CoreServices: ModuleServices {
    let core: HeimdallCore
    let module: ModuleEntry
    let on: @MainActor @Sendable () -> Bool
    let readSecrets: @Sendable () -> [String]

    private var id: String { module.id }

    @MainActor func isOn() -> Bool { core.isRunning && on() }

    func has(_ permission: ModulePermission) async -> Bool {
        await core.has(permission, in: module)
    }

    func hasChannel(_ id: String) async -> Bool {
        await core.hasChannel(id, in: module)
    }

    @MainActor private func allows(_ permission: ModulePermission) -> Bool {
        isOn() && core.granted(permission, to: module)
    }

    // The module as its capability services see it, which reads the grant again whenever a
    // service asks.
    @MainActor private func calling() -> CallingModule {
        CallingModule(entry: module, isOn: { isOn() }, allows: { allows($0) })
    }

    // Storage goes through its generated glue to the core's storage service. A get answers null
    // whatever happens, as ModuleServices has it, so a failure, which the service never gives,
    // would be null too.
    @MainActor func storageGet(_ key: String) async -> WireValue {
        let answer = await StorageCall.get(key: key)
            .serve(with: core.storageService, for: calling())
        guard case .success(let value) = answer else { return .null }
        return value
    }

    @MainActor func storageSet(_ key: String, _ value: WireValue) async
        -> Result<Void, CallRefusal>
    {
        await StorageCall.set(key: key, value: value)
            .serve(with: core.storageService, for: calling()).map { _ in () }
    }

    // A notification goes through its generated glue to the core's notify service, which never
    // fails, so the module gets null either way.
    @MainActor func notify(title: String, body: String) async {
        _ = await NotifyCall.notify(title: title, body: body)
            .serve(with: core.notifyService, for: calling())
    }

    // The data calls go to the core's bifrost-data service, which waits out a Discuss start
    // that's under way before it reads the rows. The router still orders and cuts the session
    // list itself until bifrost-data's step 8 part, so sessions hands it the service's rows as
    // they are, ids and times included.
    @MainActor func sessions() async -> Result<[SessionSummary], CallRefusal> {
        .success(await core.bifrostDataService.rows(for: calling()))
    }

    @MainActor func usage() async -> Result<UsageSummary?, CallRefusal> {
        await core.bifrostDataService.usage(for: calling())
    }

    @MainActor func serviceStatus() async -> Result<[ServiceSummary], CallRefusal> {
        await core.bifrostDataService.serviceStatus(for: calling())
    }

    // A job goes through its generated glue to the core's jobs service, which reads llm-jobs in
    // the same turn as the job joins the queue.
    @MainActor func job(_ request: JobRequest) async -> Result<WireValue, CallRefusal> {
        await JobsCall.job(prompt: request.prompt, input: request.input, json: request.json)
            .serve(with: core.jobsService, for: calling())
    }

    // A Discuss request goes through its generated glue to the core's discuss service, which
    // reads discuss in the same turn as it hands the request to the desk.
    @MainActor func discuss(_ request: DiscussRequest) async -> Result<Void, CallRefusal> {
        await DiscussCall.discuss(title: request.title, cards: request.cards)
            .serve(with: core.discussService, for: calling()).map { _ in () }
    }

    // MARK: Slack

    // Each Slack call waits for what's been handed to the reader before it (the stops of runs
    // that have ended and the channels a module lost), then checks in the same turn as it asks
    // the reader that the module may read Slack now. Once the reader has answered and the answer
    // is built, it checks again as the last thing the service does before handing it over, in
    // that same turn, so a channel unticked, slack-read turned off or a Disconnect started while
    // the reader worked lets nothing through. The router still awaits secrets() and filters the
    // answer after that, and the runtime sends it, so a change in those last moments can't stop
    // an answer that had already passed. Slack not being connected, or having signed Bifrost
    // out, is slack-not-connected, a thread the reader hasn't seen is bad-input, a read the
    // reader dropped as the module left the channel is channel-not-chosen, even when the user
    // ticked it again meanwhile, one it dropped as the run stopped is module-off, and anything
    // else is call-failed, with the method and Slack's code in the Event log only, as the reader
    // writes it. A read that's handed over writes its Permissive line.

    @MainActor func slackChannels() async -> Result<WireValue, CallRefusal> {
        await core.waitForReader()
        let reader: SlackReader
        switch slackReader() {
        case .success(let ready): reader = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let result = await reader.names(core.channels(of: id), for: id)
        // A channel unticked while the names were looked up isn't the module's any more.
        let chosen = Set(core.channels(of: id))
        let found = result.map { list in list.filter { chosen.contains($0.id) } }
            .mapError(Self.namesRefusal)
        let answer = handOver(found.map { WireValue.array($0.map(\.wire)) }, part: .channels)
        if case .success(let channels) = found, case .success = answer {
            core.noteChannelNames(channels)
        }
        return answer
    }

    @MainActor func slackHistory(_ channel: String, limit: Int) async
        -> Result<WireValue, CallRefusal>
    {
        await core.waitForReader()
        let reader: SlackReader
        switch slackReader(for: channel) {
        case .success(let ready): reader = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let answer: Result<WireValue, CallRefusal>
        switch await reader.history(channel, limit: limit, for: id) {
        case .success(let page): answer = .success(await Self.fitted(page, thread: false))
        case .failure(let problem): answer = .failure(Self.refusal(problem))
        }
        return handOver(answer, channel: channel, part: .history, target: channel)
    }

    @MainActor func slackThread(_ channel: String, ts: String) async
        -> Result<WireValue, CallRefusal>
    {
        await core.waitForReader()
        let reader: SlackReader
        switch slackReader(for: channel) {
        case .success(let ready): reader = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let answer: Result<WireValue, CallRefusal>
        switch await reader.thread(channel, ts: ts, for: id) {
        case .success(let page): answer = .success(await Self.fitted(page, thread: true))
        case .failure(let problem): answer = .failure(Self.refusal(problem))
        }
        return handOver(answer, channel: channel, part: .thread, target: channel)
    }

    @MainActor func slackUser(_ user: String) async -> Result<WireValue, CallRefusal> {
        await core.waitForReader()
        let reader: SlackReader
        switch slackReader() {
        case .success(let ready): reader = ready
        case .failure(let refusal): return .failure(refusal)
        }
        let found = await reader.user(user, for: id).mapError(Self.refusal)
        let answer = found.map { name in
            name.map { WireValue.object(["id": .string(user), "name": .string($0)]) } ?? .null
        }
        return handOver(answer, part: .user)
    }

    // The answer, when the module may still read Slack and the channel, if any, as this last
    // check runs in the same turn as the answer goes back, with the Permissive line of a read
    // that's handed over. Otherwise the refusal the module would get now.
    @MainActor private func handOver(
        _ answer: Result<WireValue, CallRefusal>, channel: String? = nil, part: PermissivePart,
        target: String = ""
    ) -> Result<WireValue, CallRefusal> {
        if case .failure(let refusal) = slackReader(for: channel) { return .failure(refusal) }
        if case .success = answer { core.notePermissive(part, module: id, target: target) }
        return answer
    }

    // The reader, when the module may read Slack now: it's on, it holds slack-read, it chose the
    // channel when the call reads one, and Slack's connected. slack-read goes first, as a module
    // keeps its channels while the switch is off.
    @MainActor private func slackReader(for channel: String? = nil)
        -> Result<SlackReader, CallRefusal>
    {
        guard isOn() else { return .failure(.moduleOff) }
        guard core.granted(.slackRead, to: module) else { return .failure(.notAllowed) }
        if let channel, !core.channels(of: id).contains(channel) {
            return .failure(.channelNotChosen)
        }
        guard core.isSlackConnected, let reader = core.slack?.reader else {
            return .failure(.slackNotConnected)
        }
        return .success(reader)
    }

    // Names that didn't come within the reader's wait are Bifrost waiting its turn, not Slack
    // failing, and the lookups go on, so the module hears too-fast and its next ask has them,
    // rather than call-failed, which the framework takes as the end of the read until Refresh.
    private static func namesRefusal(_ problem: SlackProblem) -> CallRefusal {
        if case .rateLimited = problem { return .tooFast }
        return refusal(problem)
    }

    private static func refusal(_ problem: SlackProblem) -> CallRefusal {
        switch problem {
        case .notConnected, .needsConnect: .slackNotConnected
        case .notSeen: .badInput
        case .channelLeft: .channelNotChosen
        case .moduleStopped: .moduleOff
        case .offline, .rateLimited, .slack, .badAnswer, .keychain: .callFailed
        }
    }

    // The page measures each message as it goes, so it's fitted off the main actor.
    @concurrent
    private static func fitted(_ page: SlackPage, thread: Bool) async -> WireValue {
        page.fitted(thread: thread)
    }

    func secrets() async -> [String] { readSecrets() }
}
