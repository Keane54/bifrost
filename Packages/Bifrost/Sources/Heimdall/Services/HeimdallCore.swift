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
//
// When slack-read goes off, or Slack disconnects, and the storage service finds the module has
// stored something, the core asks the user in Heimdall's panel whether to clear it. Only the
// user's Clear data clears it, and a module can neither put the offer up nor answer it.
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
    // Slack's connection, the reader and the channel names Settings shows.
    package let slackService: SlackService
    // Slack's account and reader, in a build that can connect it, from the slack service, which
    // the shell's test port and the tests still reach here.
    package var slack: SlackParts? { slackService.parts }
    // Link opening from a module's SourceLink, which only the user's press reaches.
    package let linksService: LinksService

    // Goes up on every change to a record, so a view that reads one redraws when it changes.
    private var changes = 0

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
    // Each module's offer to clear its data, from the moment it goes on the desk until the user's
    // Keep or the end of the clear, so a module only ever has one.
    @ObservationIgnored private var clearing: [String: Task<Void, Never>] = [:]
    // Runs as the user's Clear data starts, which the hub sets: it ends the module's run if one's
    // going, so the module can't write back what it holds in memory, and says whether one was.
    @ObservationIgnored package var onClearing: @MainActor (String) -> Bool = { _ in false }
    // Runs once the module's data has gone, with whether its run was ended for it, which the hub
    // sets to start it again, as Reload does.
    @ObservationIgnored package var onCleared: @MainActor (String, Bool) -> Void = { _, _ in }
    // Runs when what a module can read in Slack changes, with the module and every channel it
    // gained or lost: a Save in the picker, and slack-read turned off or back on. The hub sends
    // the module an update with them that says the user changed them, so it draws the channels
    // it now has, and asking again for one it's lost tells it that one's gone, even after a read
    // that failed.
    @ObservationIgnored package var onChannelsChanged: @MainActor (String, [String]) -> Void = {
        _, _ in
    }
    // The slack service's update hook, which the tests still set here until slack's step 8
    // part.
    package var onSlackUpdate: @MainActor (_ channels: [String], _ connection: Bool) -> Void {
        get { slackService.onUpdate }
        set { slackService.onUpdate = newValue }
    }
    // The Event log lines of Slack reads and links, at most one a minute for each module, part
    // and target.
    @ObservationIgnored private var permissiveLog = PermissiveLog()
    @ObservationIgnored private let log: @Sendable (String) -> Void
    @ObservationIgnored private let timeline: Timeline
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
        // Slack reads the channels each record chose, and tells the core when a Disconnect or a
        // sign-out has taken away what every module with slack-read could read. Every channel
        // any record has chosen hears of a change of connection, whether its slack-read is on or
        // not, as the hub only tells a module that holds it.
        let slackService = SlackService(
            parts: slack, channels: { me.core?.channels(of: $0) ?? [] },
            readers: {
                guard let store = me.core?.store else { return [] }
                return store.records.keys.sorted().filter {
                    store.record($0).grants.allowed.contains(.slackRead)
                }
            },
            everyChannel: {
                guard let store = me.core?.store else { return [] }
                var all: [String] = []
                for id in store.records.keys.sorted() {
                    for channel in store.record(id).channels where !all.contains(channel) {
                        all.append(channel)
                    }
                }
                return all
            },
            picking: { me.core.map { Array($0.choosing.keys) } ?? [] },
            permissive: { me.core?.notePermissive($0, module: $1, target: $2) })
        self.slackService = slackService
        // A link opens only from the user's press, which reads everything again in its turn. A
        // module's links are off while it's being removed or Bifrost is quitting, its web links
        // while it doesn't hold open-links and a Slack message unless it may read that channel,
        // each read from the record so a block that asks redraws as it changes. Open link in the
        // confirm needs the module listed and able to ask, and every line goes through the
        // Permissive log.
        let linksService = LinksService(
            links: links, desk: desk,
            slackLink: { channel, ts, thread, module in
                guard let core = me.core, !core.stopped, core.forgetting[module.id] == nil else {
                    return nil
                }
                return core.slackLink(channel: channel, ts: ts, thread: thread, module: module)
            },
            hosts: { module in
                guard let core = me.core, !core.stopped, core.forgetting[module.id] == nil else {
                    return nil
                }
                return core.record(module.id).allowedHosts(in: module.manifest)
            },
            current: { id in
                guard let core = me.core, let module = core.listed(id), core.canAsk(module.origin)
                else { return nil }
                return module
            },
            log: { me.core?.notePermissive($0, module: $1, target: $2) })
        self.linksService = linksService
        lifecycle = [storage, notify, data, jobs, discuss, slackService, linksService]
        let opening = Task {
            await jobs.emptyRoot()
            return await HeimdallStore.open(folder: supportFolder)
        }
        self.opening = opening
        me.core = self
        slackService.onLost = { me.core?.tellRevoked($0, modules: $1) }
        storage.offer = { me.core?.offerClear($0, after: $1) }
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
        slackService.runStarted(entry.id)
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
    // fetches for slack-read, telling the module its channels changed once the reader has its
    // stop, and its link confirm for open-links, and leaves the record's channels and hosts, so
    // slack-read turned back on reads the same channels. On asks first, with the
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
            case .slackRead: desk.drop(module: id, only: .channels)
            case .openLinks: desk.drop(module: id, only: .link)
            case .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .jobsAuto:
                break
            }
            tellRevoked(permission, modules: [id])
            if permission == .slackRead { tell(id, channels(of: id)) }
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
            slackService.moduleLeft(id, channels: lost)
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

    // Every public channel in the workspace for Heimdall's picker, from the slack service, which
    // keeps the list while a picker's on the desk.
    package func publicChannels() async -> Result<[SlackChannel], SlackProblem> {
        await slackService.publicChannels()
    }

    // The channel's name for Settings while Slack's connected, from the slack service.
    package func channelName(_ id: String) -> String? {
        slackService.channelName(id)
    }

    // Keeps the channels' names in memory for Settings, in the slack service.
    func noteChannelNames(_ channels: [SlackChannel]) {
        slackService.noteChannelNames(channels)
    }

    // True while Bifrost holds a working Slack connection, from the slack service.
    package var isSlackConnected: Bool {
        slackService.isConnected
    }

    // A press of the module's DiscussButton, from the discuss service, which the hub reaches
    // here until discuss's step 8 part.
    package func discussFromButton(_ request: DiscussRequest, module: ModuleEntry) {
        discussService.fromButton(request, module: module)
    }

    // MARK: Links

    // True while a press of the module's SourceLink to the target would do anything, from the links
    // service, which the tests still reach here until links' step 8 part.
    package func canOpenLink(_ target: SourceLinkTarget, module: ModuleEntry) -> Bool {
        linksService.canOpen(target, module: module)
    }

    // A press of the module's SourceLink, which the links service opens, asks about or refuses.
    package func openLink(_ target: SourceLinkTarget, module: ModuleEntry) {
        linksService.open(target, module: module)
    }

    // The user's Open link in the confirm, which the links service checks again.
    func confirmLink(_ ask: LinkAsk) {
        linksService.confirm(ask)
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
    // waiting, and has the reader drop the fetches only it was waiting for and let go of what
    // only it read. The hub calls it as each run ends.
    func runEnded(_ id: String) {
        for service in lifecycle { service.runEnded(module: id) }
    }

    // Hands the reader the module's stop through the slack service, which the tests still reach
    // here until slack's step 8 part.
    func moduleStopped(_ id: String) {
        slackService.moduleStopped(id)
    }

    // Hands the reader the work after everything handed to it before, through the slack service.
    func toReader(_ work: @escaping @Sendable (SlackReader) async -> Void) {
        slackService.toReader(work)
    }

    // Waits until every link handed to the browser so far has come back from it, from the links
    // service.
    func waitForBrowser() async {
        await linksService.waitForBrowser()
    }

    // Waits until everything handed to the reader so far has reached it, from the slack service.
    func waitForReader() async {
        await slackService.waitForReader()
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

    // MARK: Clearing a module's data

    // The storage service found the module has stored something after it lost the permission, so
    // the offer to clear it goes on the desk, in this turn, with the module's name and where it
    // came from. It only goes for a module that's listed and not being forgotten, with no offer
    // already, while the reason still holds: the switch is still off, or Slack still isn't
    // connected. Turning slack-read back on takes it off again, and a reconnect leaves it, as the
    // data's still there. Only the user's Clear data clears anything.
    func offerClear(_ id: String, after permission: ModulePermission) {
        guard clearing[id] == nil, !stopped, forgetting[id] == nil, let module = listed(id),
            !granted(permission, to: module) || !isSlackConnected
        else { return }
        let ask = ClearDataAsk(
            module: id, moduleName: module.manifest.name, source: module.source,
            permission: permission)
        let offering = Task.immediate { [self] in
            if await desk.offerClear(ask) { await clearData(of: id) }
            clearing[id] = nil
        }
        clearing[id] = offering
    }

    // Waits until every offer to clear data has been answered and its clear, if any, has ended.
    func waitForClears() async {
        while let offering = clearing.values.first { await offering.value }
    }

    // The user's Clear data. A running module ends first, so it can't write back what it still
    // holds in memory, then its storage is cleared, the Event log says so, and a module that was
    // running starts again. Nothing happens for a module that's been removed or is being
    // forgotten meanwhile, or once Bifrost is quitting.
    private func clearData(of id: String) async {
        guard !stopped, forgetting[id] == nil, listed(id) != nil else { return }
        let ran = onClearing(id)
        await storageService.clear(module: id)
        log("\(id): stored data cleared.")
        onCleared(id, ran)
    }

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
            notes: update?.notes, slackConnected: reads ? isSlackConnected : nil,
            fromName: update?.fromName)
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
            let list = slackService.pickerList(keeping: !choosing.isEmpty)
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
    // chosen the picker comes up, as the approval said it would. It also takes the offer to clear
    // the module's data off the desk, and calls off a check for one, as the user wants the module
    // reading again.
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
            desk.drop(module: id, only: .clearData)
            storageService.dropOffer(module: id)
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

    // Each Slack call goes to the core's slack service, which waits for what's been handed to the
    // reader before it, checks that the module may read Slack in the same turn as it asks the
    // reader, and checks again in the same turn as it hands the answer over. A page comes back
    // already cut to fit the host's line, off the main actor, so it goes to the router as it is
    // until slack's step 8 part.

    @MainActor func slackChannels() async -> Result<WireValue, CallRefusal> {
        await core.slackService.channels(for: calling()).map { .array($0.map(\.wire)) }
    }

    @MainActor func slackHistory(_ channel: String, limit: Int) async
        -> Result<WireValue, CallRefusal>
    {
        await core.slackService.history(channel: channel, limit: limit, for: calling())
            .map(\.wire)
    }

    @MainActor func slackThread(_ channel: String, ts: String) async
        -> Result<WireValue, CallRefusal>
    {
        await core.slackService.thread(channel: channel, ts: ts, for: calling()).map(\.wire)
    }

    @MainActor func slackUser(_ user: String) async -> Result<WireValue, CallRefusal> {
        await core.slackService.user(id: user, for: calling()).map { $0?.wire ?? .null }
    }

    func secrets() async -> [String] { readSecrets() }
}
