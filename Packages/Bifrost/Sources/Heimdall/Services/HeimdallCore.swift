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
// permission goes off, a module's removed and Bifrost quits, in core.json's order.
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
    // Which modules exist, installed or loaded from a folder.
    package let lists: ModuleLists
    package let desk: HeimdallDesk
    // Each module's own storage.
    package let storageService: StorageService
    // Modules' notifications.
    package let notifyService: NotifyService
    // The sessions, usage and service status modules read.
    package let bifrostDataService: BifrostDataService
    // Module jobs, whose policy and count read and write the module's record.
    package let jobsService: JobsService
    // Modules' Discuss requests and DiscussButton presses, which it hands the desk.
    package let discussService: DiscussService
    // Slack's connection, the reader and the channel names Settings shows.
    package let slackService: SlackService
    // Link opening from a module's SourceLink, which only the user's press reaches.
    package let linksService: LinksService

    // Goes up on every change to a record, so a view that reads one redraws when it changes.
    private var changes = 0

    @ObservationIgnored let links: HeimdallLinks
    // The caps on every module's calls, which a sample mode run's router keeps as well.
    @ObservationIgnored let limits: CallLimits
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let opening: Task<HeimdallStore, Never>
    @ObservationIgnored private var store: HeimdallStore?
    // The newest module each router was made for, which the job queue reads its policy from.
    @ObservationIgnored private var modules: [String: ModuleEntry] = [:]
    // Hears of each module's run ending, its permissions going off, its Remove and the quit after
    // the core's own services have, for a test.
    @ObservationIgnored var listener: (any CapabilityService)?
    @ObservationIgnored private var forgetting: [String: Task<Void, Never>] = [:]
    // The save of the newest records, which waitForWrites waits for.
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    // The modules the Event log said something taken from them couldn't be saved for.
    @ObservationIgnored private var saidUnsaved: Set<String> = []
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
    // The Event log lines of Slack reads and links, at most one a minute for each module, part
    // and target.
    @ObservationIgnored private var permissiveLog = PermissiveLog()
    @ObservationIgnored private let log: @Sendable (String) -> Void
    @ObservationIgnored private let timeline: Timeline

    // jobsRoot is this support folder's own folder under the per-user temporary folder, outside
    // any git work tree. Every line of log goes to the Event log, and storeLog hears of what the
    // stores couldn't save. A test gives the steps of heimdall.json's safe write.
    package init(
        supportFolder: URL, jobsRoot: URL, links: HeimdallLinks, limits: CallLimits = .standard,
        slack: SlackParts? = nil, clock: any Clock<Duration>,
        storeLog: any StoreLog = SystemStoreLog(), steps: WriteSteps = .system,
        log: @escaping @Sendable (String) -> Void
    ) {
        let me = CoreRef()
        let modulesFolder = supportFolder.appending(path: "Modules", directoryHint: .isDirectory)
        lists = ModuleLists(support: supportFolder)
        self.links = links
        self.limits = limits
        self.clock = clock
        self.log = log
        timeline = Timeline(clock)
        let storage = StorageService(
            supportFolder: supportFolder, limits: limits, clock: clock, log: storeLog,
            isForgetting: { me.core?.forgetting[$0] })
        storageService = storage
        let notify = NotifyService(links: links)
        notifyService = notify
        // A session Discuss started is hidden by the row id and the short id it's recorded under.
        let data = BifrostDataService(
            links: links, hidden: { Set(me.core?.store?.discussSessions ?? []) },
            hide: { me.core?.discussService.recordSession($0) },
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
                me.core?.update(id) { $0.countJob(on: today) }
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
            // either. A start whose id couldn't be read may have a session up all the same, and
            // its row is known by its name and folder.
            startSession: { [links, data] spec, launched in
                let before = Set(links.sessions().map(\.id))
                let result = await links.startSession(spec, launched)
                switch result {
                case .success(let row): me.core?.discussService.recordSession(row)
                case .failure(.startGaveNoId): data.hideStart(spec, besides: before)
                case .failure: break
                }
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
                return Set(core.lists.folders + core.modules.values.map(\.folder)).sorted()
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
        // Slack reads the channels each record chose in the connected workspace, and tells the core
        // when a Disconnect or a sign-out has taken away what every module with slack-read could
        // read.
        let slackService = SlackService(
            parts: slack, channels: { me.core?.channels(of: $0) ?? [] },
            access: { me.core?.access(to: $0, of: $1) ?? .notChosen },
            readers: {
                guard let store = me.core?.store else { return [] }
                return store.records.keys.sorted().filter {
                    store.record($0).grants.allowed.contains(.slackRead)
                }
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
                guard let core = me.core, let module = core.lists.entry(id),
                    core.lists.canAsk(module.origin)
                else { return nil }
                return module
            },
            log: { me.core?.notePermissive($0, module: $1, target: $2) })
        self.linksService = linksService
        let opening = Task {
            await jobs.emptyRoot()
            return await HeimdallStore.open(
                folder: supportFolder, clock: clock, log: storeLog, steps: steps)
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

    // A router for one run of the module, over the core's own services. isOn is true while the
    // module is listed and may run, which a dev module only may while Developer mode is on, and
    // the run is still the module's current one.
    package func router(
        for entry: ModuleEntry, isOn: @escaping @MainActor @Sendable () -> Bool
    ) -> any CallRouter {
        modules[entry.id] = entry
        slackService.runStarted(entry.id)
        return HeimdallRouter(
            policy: callPolicy(for: entry, isOn: isOn), services: services, limits: limits,
            clock: clock)
    }

    // The core's service for each capability, which every real run's router hands its calls to.
    var services: CapabilityServices {
        CapabilityServices(
            storage: storageService, notify: notifyService, bifrostData: bifrostDataService,
            jobs: jobsService, discuss: discussService, slack: slackService, links: linksService)
    }

    // Every service that hears of a module's life, in core.json's order.
    private var everyService: [any CapabilityService] {
        services.all + (listener.map { [$0] } ?? [])
    }

    // What one real run of the module may do. The module is on while Bifrost isn't quitting and
    // the run's own isOn holds, a grant and a chosen target are read once heimdall.json is open,
    // and the module a service sees reads its grant from the record again whenever the service
    // asks, so a switch turned off while a call waits stops it.
    func callPolicy(
        for entry: ModuleEntry, isOn: @escaping @MainActor @Sendable () -> Bool
    ) -> CallPolicy {
        let on: @MainActor @Sendable () -> Bool = { [self] in isRunning && isOn() }
        let secrets = links.secrets
        return CallPolicy(
            isOn: on,
            has: { [self] in await has($0, in: entry) },
            hasTarget: { [self] in await hasTarget($0, in: entry) },
            secrets: { secrets() },
            calling: { [self] in
                CallingModule(
                    entry: entry, isOn: { on() }, allows: { on() && self.granted($0, to: entry) })
            })
    }

    // MARK: Approvals and records

    // Asks the user when the manifest asks for anything they haven't answered, and on Allow, or
    // when there was nothing to ask, gives the module exactly what its manifest asks for, apart
    // from what they removed.
    package func approve(_ entry: ModuleEntry, kind: ApprovalRequest.Kind) async -> Bool {
        guard case .allowed(let choice) = await ask(entry, kind: kind) else { return false }
        allow(entry, choice: choice)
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
    // carries the version it replaces and the release's notes. What the module's start still
    // asks goes, as this is about the version that takes over from it. pressed is false for a new
    // build of a dev module that Bifrost found by itself.
    func ask(
        _ entry: ModuleEntry, kind: ApprovalRequest.Kind, update: UpdateInfo? = nil,
        pressed: Bool = true
    ) async -> ApprovalOutcome {
        let manifest = entry.manifest
        let store = await openedStore()
        guard !stopped, lists.canAsk(entry.origin) else { return .cancelled }
        desk.dropStartAsk(of: manifest.id)
        let unapproved = store.record(manifest.id)
            .unapproved(in: manifest, standardCap: limits.dailyCap)
        let alwaysAsks = kind == .install || kind == .update
        guard alwaysAsks || !unapproved.isEmpty else { return .allowed(PermissionChoice()) }
        return await desk.outcome(
            of: approval(entry, new: Set(unapproved), kind: kind, update: update),
            pressed: pressed)
    }

    // What the manifest asks for that the user hasn't answered, the permissions its approval
    // marks New, or nothing until heimdall.json is open.
    func unapproved(in manifest: ModuleManifest) -> [ModulePermission] {
        store?.record(manifest.id).unapproved(in: manifest, standardCap: limits.dailyCap) ?? []
    }

    // What a real run of the module asks as it starts, when its manifest has permissions the user
    // has never answered: ones the Bifrost that allowed it didn't know, or all of them when there's
    // no saved answer. The run goes on meanwhile and is refused each of those, as nothing's given
    // before an Allow. Not now turns them off, so they aren't asked again and Settings has their
    // switches. A higher cap or a new host alone isn't asked here, as the module keeps the ones it
    // was allowed. An ask Bifrost cancels, or that's still waiting as Bifrost quits, answers
    // nothing, so the next start asks again. True when the Allow changed what the module holds,
    // so the hub can start it afresh.
    func askAtStart(_ module: ModuleEntry) async -> Bool {
        let (id, manifest) = (module.id, module.manifest)
        let store = await openedStore()
        let mayAsk = { [self] in
            !stopped && forgetting[id] == nil && lists.canAsk(module.origin)
                && lists.entry(id)?.manifest == manifest
        }
        let grants = store.record(id).grants
        guard mayAsk(), !desk.asksAtStart(id), !grants.unapproved(in: manifest).isEmpty else {
            return false
        }
        let outcome = await desk.outcome(
            of: approval(
                module, new: Set(unapproved(in: manifest)),
                kind: store.hasAnswer(id) ? .newPermissions : .askAgain))
        guard mayAsk() else { return false }
        switch outcome {
        case .allowed(let choice):
            let had = store.record(id).grants.allowed
            allow(module, choice: choice)
            return store.record(id).grants.allowed != had
        case .denied:
            update(id) { $0.grants.refuse(manifest) }
            return false
        case .cancelled:
            return false
        }
    }

    // The write half of approve. The job suggestion the approval showed is what the user allowed
    // with llm-jobs, and its hosts what they allowed with open-links, unless they've turned that
    // permission off, when the module asked them nothing about it and the switch's own approval
    // takes the manifest's once they turn it back on. A manifest that no longer asks for a
    // permission takes its settings along with its grant, so a later version that asks again
    // starts from nothing. One that gives llm-jobs to a module that didn't have it gives the terms
    // it showed, so a higher cap or another model picked before goes.
    //
    // An Allow that gives slack-read to a module that didn't have it, with nothing to read yet
    // (needsChannels), puts the channel picker on the desk after the approval. It's only for that
    // move, as every Load, Reload, install and update comes through here, and a module whose user
    // cancelled the picker shouldn't see it again at each Reload. A module that no longer has
    // slack-read loses a picker that's still on the desk, and one that no longer has open-links its
    // link confirm. A manifest that drops a permission, or a switch the user turned off in the
    // approval, takes it from a module that held it just as the switch in Settings does (lost), so
    // each service hears so, which for slack-read stops the reader for it and offers to clear what
    // it stored, and a later one that asks for that again takes the offer away, as the switch
    // turned back on does. The question the module's start still has waiting goes, as this has
    // answered it.
    func allow(_ module: ModuleEntry, choice: PermissionChoice = PermissionChoice()) {
        let manifest = module.manifest
        let id = manifest.id
        desk.dropStartAsk(of: id)
        whenOpen { [weak self] store in
            guard let self else { return }
            let had = store.record(id).grants.allowed
            let told = { self.lost(had.subtracting(store.record(id).grants.allowed), module: id) }
            update(id, told: told) { record in
                record.grants.allow(manifest, choice: choice)
                if !record.grants.removed.contains(.jobs) { record.suggests = manifest.suggests }
                if !record.grants.removed.contains(.openLinks) {
                    record.hosts = manifest.linkHosts
                }
                record.allowAfresh(
                    record.grants.allowed.subtracting(had), on: self.jobTerms(manifest))
                record.dropUnansweredSettings()
            }
            let now = store.record(id)
            if now.grants.allowed.contains(.slackRead), !had.contains(.slackRead) {
                desk.drop(module: id, only: .clearData)
                storageService.dropOffer(module: id)
                if needsChannels(id) { startPicking(module) }
            }
        }
    }

    // Takes away what the user switched off in an approval of another version of a module that
    // holds it. It goes as they answer, ahead of everything that can still keep that version out,
    // so neither a save that fails nor a crash on the way leaves the module with it.
    func takeAway(_ choice: PermissionChoice, asked module: ModuleEntry) {
        let id = module.id
        let optional = Set(module.manifest.permissions.filter(\.optional).map(\.permission))
        whenOpen { [weak self] store in
            guard let self else { return }
            let off = choice.declined.intersection(optional)
                .intersection(store.record(id).grants.allowed)
            guard !off.isEmpty else { return }
            update(id, told: { self.lost(off, module: id) }) { record in
                for permission in off { record.grants.set(permission, on: false) }
            }
        }
    }

    // Removes everything Bifrost keeps for the module: its jobs end, its Discuss request and
    // channel picker go, its Reload and switch approvals are answered No, its record is deleted,
    // and each service forgets it, which deletes its storage and, once the module's jobs have
    // ended, empties its job folder, as a run empties its folder again at its end, so nothing can
    // bring it back. A call that needs the storage meanwhile waits for all of this. keepingStorage
    // leaves what the module stored, for an id whose module may have been on a list that's lost.
    package func forget(_ id: String, keepingStorage: Bool = false) async {
        await startForget(id, keepingStorage: keepingStorage).value
    }

    // The forget, started now: everything in memory goes at once, each service hears the run's
    // end in this turn, which cancels the module's jobs, and the services' forgets and the files
    // follow in the task, which ends once they've gone.
    func startForget(_ id: String, keepingStorage: Bool = false) -> Task<Void, Never> {
        for service in everyService { service.runEnded(module: id) }
        desk.drop(module: id)
        desk.refuseChanges(of: id)
        modules[id] = nil
        whenOpen { [weak self] store in self?.forgetRecord(id, in: store) }
        let previous = forgetting[id]
        let services = everyService.filter { !keepingStorage || $0 !== storageService }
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

    // What was taken from the module that heimdall.json doesn't say yet, for its row in Settings.
    package func taken(_ id: String) -> HeimdallStore.Taken? {
        _ = changes
        return store?.taken[id]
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
            model: kept.model ?? kept.suggests?.model?.choice ?? .standard,
            cap: kept.dailyCap ?? kept.suggests?.dailyCap ?? limits.dailyCap,
            usedToday: kept.usedToday(today), capInAll: inAll.cap, usedTodayInAll: inAll.used)
    }

    // How many jobs every module together has started today and the cap on them, for Settings.
    package func jobsInAll() -> (used: Int, cap: Int) {
        jobsInAll(on: JobsService.today())
    }

    // True while the cap for all modules that was last set can't be saved, for its row in Settings.
    package func capInAllUnsaved() -> Bool {
        _ = changes
        return store?.capInAllUnsaved ?? false
    }

    // False when heimdall.json couldn't be read, as then nothing's saved and nothing tried again.
    package var canSave: Bool { store?.canSave ?? true }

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
    // that's waiting, On for one the module's start is asking about already asks nothing more, and
    // nor does On for a dev module while Developer mode is off.
    @discardableResult
    package func setPermission(_ permission: ModulePermission, on: Bool, module id: String)
        -> Task<Void, Never>
    {
        guard on else {
            let told = { self.lost([permission], module: id) }
            if store == nil {
                change(id) { $0.grants.set(permission, on: false) }
                told()
            } else {
                update(id, told: told) { $0.grants.set(permission, on: false) }
            }
            return Task {}
        }
        let key = SwitchOn(module: id, permission: permission)
        if let asking = switchingOn[key] { return asking }
        if desk.asksAtStart(id), store?.record(id).grants.removed.contains(permission) == false {
            return Task {}
        }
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

    // The Slack channels the user chose for the module in Heimdall's picker, kept as Heimdall keeps
    // them (ModuleRecord.chosen), so heimdall.json never holds a name, a direct message or more
    // than 20. Only a module that's listed or running and asks for slack-read gets any, so a Save
    // that lands after a Remove, or between an install's forget and its Allow, can't leave channels
    // behind for a module that's gone or hand them to the next one with its id. They're kept under
    // the workspace whose list the user ticked them in, whichever is connected by now, so a Save
    // can't give one workspace's channels to another. In the connected one a change tells the
    // module (onChannelsChanged) and a channel it loses is let go of in the reader, so it can't
    // look up who wrote there any more, and a Save of the same channels changes nothing.
    package func setChannels(_ ids: [String], in workspace: String, module id: String) {
        guard !stopped, forgetting[id] == nil, let module = lists.entry(id) ?? modules[id],
            module.manifest.permissions.contains(where: { $0.permission == .slackRead })
        else { return }
        let chosen = ModuleRecord.chosen(ids)
        whenOpen { [weak self] store in
            guard let self else { return }
            let before = store.record(id).channels(in: workspace)
            guard before != chosen else { return }
            let lost = before.filter { !chosen.contains($0) }
            let told = {
                guard workspace == self.slackService.workspace else { return }
                self.slackService.moduleLeft(id, channels: lost)
                self.tell(id, chosen + lost)
            }
            update(id, told: told) { $0.choose(chosen, in: workspace) }
        }
    }

    // The channels slack-read reads for the module now, as ids: the ones the user chose in the
    // workspace Bifrost is connected to, and none while it isn't connected to one. Everything that
    // reads, lists or links to a channel goes by this, so another workspace's are never in force.
    package func channels(of id: String) -> [String] {
        record(id).channels(in: slackService.workspace)
    }

    // Whether the module may read the channel now, and why not. While Slack isn't connected a
    // channel chosen in any workspace says so, rather than that it was never chosen, as a module
    // would take that as an untick.
    func access(to channel: String, of id: String) -> ChannelAccess {
        guard slackService.workspace != nil else {
            return record(id).keeps(channel) ? .notConnected : .notChosen
        }
        return channels(of: id).contains(channel) ? .inForce : .notChosen
    }

    // Puts the module's channel picker on the desk, from Choose channels… on its slack-read row
    // in Settings, and gives the task that waits for the user's Save or Cancel. A second press
    // while it's on the desk gives the same task. It's for a listed module that holds slack-read
    // and may ask now, so a dev module's picker never opens while Developer mode is off. Only
    // Heimdall opens a picker, never a module.
    @discardableResult
    package func chooseChannels(for id: String) -> Task<Void, Never> {
        if let picking = choosing[id] { return picking }
        guard let module = lists.entry(id) ?? modules[id] else { return Task {} }
        return startPicking(module)
    }

    // Every public channel in the connected workspace for the module's picker, with the ones the
    // module reads there, from the slack service, which keeps the list while a picker's on the
    // desk.
    package func channelChoices(for id: String) async -> Result<ChannelChoices, SlackProblem> {
        await slackService.channelChoices(for: id)
    }

    // The channel's name for Settings while Slack's connected, from the slack service.
    package func channelName(_ id: String) -> String? {
        slackService.channelName(id)
    }

    // True while Bifrost holds a working Slack connection, from the slack service.
    package var isSlackConnected: Bool {
        slackService.isConnected
    }

    // Refuses everything after, as Bifrost quits, and each service stops too, which ends every job
    // at once.
    package func stopAll() {
        stopped = true
        for service in everyService { service.stopAll() }
    }

    // Waits until heimdall.json has opened, which makes the Modules folder.
    package func waitForOpen() async {
        _ = await openedStore()
    }

    // Waits until every forget has finished, each service has flushed, so each storage's newest
    // values are on disk, and heimdall.json holds the newest records, changes made before it
    // opened included, so a quit keeps them. One that couldn't be saved gets one more try, and a
    // change made while that goes on has a save of its own, which this waits for in turn.
    func waitForWrites() async {
        if !pending.isEmpty { _ = await openedStore() }
        for task in forgetting.values { await task.value }
        for service in everyService { await service.flush() }
        var saved: Task<Void, Never>?
        repeat {
            saved = lastSave
            await saved?.value
            await store?.retryNow()
        } while lastSave != saved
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

    // True when the user chose the target for the module, once heimdall.json is open. Only
    // slack-read has targets the user chooses, its channels, so a target of any other permission is
    // never chosen and its call is refused. A channel that only waits for Slack to be connected
    // counts, as the slack service refuses that call and says why.
    func hasTarget(_ target: CallTarget, in module: ModuleEntry) async -> Bool {
        guard target.permission == .slackRead else { return false }
        _ = await openedStore()
        return access(to: target.value, of: module.id) != .notChosen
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
        for service in everyService { service.runEnded(module: id) }
    }

    // MARK: Clearing a module's data

    // The storage service found the module has stored something after it lost the permission, so
    // the offer to clear it goes on the desk, in this turn, with the module's name and where it
    // came from. It only goes for a module that's listed and not being forgotten, with no offer
    // already, while the reason still holds: the module still doesn't hold slack-read, or Slack
    // still isn't connected. Turning slack-read back on takes it off again, and a reconnect
    // leaves it, as the data's still there. Only the user's Clear data clears anything.
    func offerClear(_ id: String, after permission: ModulePermission) {
        guard clearing[id] == nil, !stopped, forgetting[id] == nil, let module = lists.entry(id),
            !granted(permission, to: module) || !isSlackConnected
        else { return }
        let ask = ClearDataAsk(
            module: id, moduleName: module.manifest.name, source: module.source,
            permission: permission)
        // The desk can answer in this very turn, and then the task has taken the module's entry
        // away before Task.immediate hands it back, so it's only kept while it's still waiting.
        let taken = EntryTaken()
        let offering = Task.immediate { [self] in
            if await desk.offerClear(ask) { await clearData(of: id) }
            clearing[id] = nil
            taken.yes = true
        }
        if !taken.yes { clearing[id] = offering }
    }

    // Waits until every offer to clear data has been answered and its clear, if any, has ended.
    func waitForClears() async {
        while let offering = clearing.values.first { await offering.value }
    }

    // The user's Clear data. A running module ends first, so it can't write back what it still
    // holds in memory, then its storage is cleared and the Event log says so, unless the files
    // couldn't be deleted, which has a line of its own. A module that was running starts again
    // either way. Nothing happens for a module that's been removed or is being forgotten
    // meanwhile, or once Bifrost is quitting.
    private func clearData(of id: String) async {
        guard !stopped, forgetting[id] == nil, lists.entry(id) != nil else { return }
        let ran = onClearing(id)
        if await storageService.clear(module: id) { log("\(id): stored data cleared.") }
        onCleared(id, ran)
    }

    // MARK: Private

    // The approval for the module's manifest, with the terms of its jobs when it asks for them,
    // whether Slack's connected when the Allow would give slack-read to a module with nothing to
    // read yet, so the approval says what comes after the Allow only when the picker follows it,
    // and for an install or an update the version going in.
    private func approval(
        _ module: ModuleEntry, new: Set<ModulePermission>, kind: ApprovalRequest.Kind,
        update: UpdateInfo? = nil
    ) -> ApprovalRequest {
        let manifest = module.manifest
        let jobs = manifest.permissions.contains { $0.permission == .jobs }
        let reads = new.contains(.slackRead) && needsChannels(manifest.id)
        let versioned = kind == .install || kind == .update
        return ApprovalRequest(
            module: manifest.id, name: manifest.name, source: module.source, tier: manifest.tier,
            permissions: manifest.permissions, new: new, kind: kind,
            jobs: jobs ? jobTerms(manifest) : nil,
            version: versioned ? manifest.version.text : nil, fromVersion: update?.from,
            notes: update?.notes, slackConnected: reads ? isSlackConnected : nil,
            fromName: update?.fromName,
            refused: Set(manifest.permissions.filter(\.optional).map(\.permission))
                .intersection(store?.record(manifest.id).grants.removed ?? []))
    }

    // True when slack-read has nothing to read for the module until the user chooses: no channels
    // in the connected workspace, or, while Slack isn't connected, none in any. Channels kept in
    // another workspace don't count, as what the ask and the picker say is about this one.
    private func needsChannels(_ id: String) -> Bool {
        isSlackConnected ? channels(of: id).isEmpty : !record(id).keepsChannels
    }

    // Puts the module's channel picker on the desk, unless one's already there for it, and saves
    // what the user ticks under the workspace whose list they ticked it in. The picker goes up in
    // this same turn, so a switch turned off or a forget straight after takes it off again. Nothing
    // opens for a module that's being forgotten, doesn't hold slack-read or may not ask now, and a
    // Save is checked again in the same turn as it's written, as the module may have been removed,
    // lost slack-read or gone with Developer mode while the user chose. The names of the channels
    // saved stay in memory for Settings, unless Slack has started going meanwhile.
    @discardableResult
    private func startPicking(_ module: ModuleEntry) -> Task<Void, Never> {
        let id = module.id
        if let picking = choosing[id] { return picking }
        guard !stopped, forgetting[id] == nil, lists.canAsk(module.origin),
            granted(.slackRead, to: module)
        else { return Task {} }
        let pick = ChannelPick(
            module: id, moduleName: module.manifest.name, source: module.source,
            ownApp: slackService.parts?.account.app.isOwn ?? false)
        // As with an offer to clear, the desk can answer in this very turn, so the task is only
        // kept while the picker's still waiting.
        let taken = EntryTaken()
        let picking = Task.immediate { [self] in
            let picked = await desk.pick(pick)
            choosing[id] = nil
            taken.yes = true
            let list = slackService.pickerList(keeping: !choosing.isEmpty)
            guard let picked, !stopped, forgetting[id] == nil, lists.canAsk(module.origin),
                let now = lists.entry(id) ?? modules[id], granted(.slackRead, to: now)
            else { return }
            setChannels(picked.channels, in: picked.workspace, module: id)
            let saved = Set(channels(of: id))
            slackService.noteChannelNames(list.filter { saved.contains($0.id) })
        }
        if !taken.yes { choosing[id] = picking }
        return picking
    }

    // The link to a Slack message, while the module may open it: it holds slack-read, the user
    // chose the channel for it in the workspace that's connected, and that workspace's address,
    // which the link goes to, is Slack's.
    func slackLink(channel: String, ts: String, thread: String?, module: ModuleEntry)
        -> URL?
    {
        guard record(module.id).grants.has(.slackRead, in: module.manifest),
            access(to: channel, of: module.id) == .inForce,
            case .connected(let connection)? = slackService.parts?.account.state
        else { return nil }
        return LinkRule.slackURL(
            teamURL: connection.teamURL, channel: channel, ts: ts, thread: thread)
    }

    // Everything that follows from a module losing permissions, whether through a switch in
    // Settings, one in an approval or a manifest that no longer asks: what it has on the desk for
    // each goes, each service hears once, and for slack-read the module hears its channels went.
    private func lost(_ permissions: Set<ModulePermission>, module id: String) {
        for permission in permissions.sorted() {
            switch permission {
            case .discuss: desk.drop(module: id, only: .discuss)
            case .slackRead: desk.drop(module: id, only: .channels)
            case .openLinks: desk.drop(module: id, only: .link)
            case .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .jobsAuto: break
            }
            tellRevoked(permission, modules: [id])
            if permission == .slackRead { tell(id, channels(of: id)) }
        }
    }

    // Tells each service the modules lost the permission, once its grant's change is made, or
    // queued until heimdall.json opens, and its desk items have gone.
    private func tellRevoked(_ permission: ModulePermission, modules ids: [String]) {
        for id in ids {
            for service in everyService { service.revoked(permission, module: id) }
        }
    }

    // Tells the module its channels changed, when there's anything to tell. While its channels all
    // wait for another workspace it hears of the change with none named.
    private func tell(_ id: String, _ channels: [String]) {
        guard !channels.isEmpty || record(id).keepsChannels else { return }
        onChannelsChanged(id, channels)
    }

    // Applies the changes made before the store opened, in order, in the same turn as the store
    // becomes readable, so has() and record() never see it without them.
    private func opened(_ store: HeimdallStore) {
        guard self.store == nil else { return }
        self.store = store
        store.takenChanged = { [weak self, weak store] id, before in
            self?.takenChanged(id, from: before, to: store?.taken[id])
        }
        store.capInAllUnsavedChanged = { [weak self] in self?.changes += 1 }
        let waiting = pending
        pending = []
        for change in waiting { change(store) }
        changes += 1
    }

    // The job terms an approval shows for the manifest, which are what its Allow gives.
    private func jobTerms(_ manifest: ModuleManifest) -> JobTerms {
        JobTerms(manifest.suggests, standardCap: limits.dailyCap)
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

    private func update(
        _ id: String, told: () -> Void = {}, _ edit: (inout ModuleRecord) -> Void
    ) {
        guard let store else { return }
        lastSave = store.update(id, told: told, edit)
        changes += 1
    }

    // The Event log hears when something taken from a module can't be saved, when that gets
    // better or worse, and when it's saved after all.
    private func takenChanged(
        _ id: String, from before: HeimdallStore.Taken?, to now: HeimdallStore.Taken?
    ) {
        changes += 1
        guard before?.state != now?.state else { return }
        // A channel, a lower cap or another model leaves its permission on.
        let permissions = (now ?? before)?.permissions ?? []
        let on = !permissions.isEmpty && permissions.isSubset(of: record(id).grants.allowed)
        switch now?.state {
        case .unsaved, .stuck:
            saidUnsaved.insert(id)
            let text = TakenText.unsaved(on: on, afterRestart: now?.state == .stuck)
            noteUnsaved(id, text)
        case .stuckUntilQuit:
            saidUnsaved.insert(id)
            noteUnsaved(id, TakenText.unsaved(on: on, afterRestart: true, trying: false))
        case .untilQuit:
            saidUnsaved.insert(id)
            noteUnsaved(id, TakenText.untilQuit)
        case .saving: break
        case nil:
            guard saidUnsaved.remove(id) != nil else { return }
            links.records.worked(.savingPermissions(of: id))
            log("\(id): \(TakenText.saved(on: on))")
        }
    }

    private func noteUnsaved(_ id: String, _ text: String) {
        let name = modules[id]?.manifest.name ?? id
        links.records.record(
            LogRecord(
                .savingPermissions(of: id), fault: .bifrost,
                "Bifrost couldn't save the permissions of \(name).", why: text))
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
        guard store.knows(id) else { return }
        lastSave = store.forget(id)
        changes += 1
    }

    // The Allow of llm-jobs allows the job terms the approval showed too, and the Allow of
    // open-links the hosts it showed, so a higher cap or another model picked before the switch
    // went off never comes back, nor do hosts from then. A Reload or an update can bring another
    // version while the approval waits: one that doesn't ask for the permission gets nothing, and
    // one with other terms or hosts than the approval showed is asked about again.
    // slack-read back on reads the channels it kept, and the module hears so, or with none
    // chosen the picker comes up, as the approval said it would. It also takes the offer to clear
    // the module's data off the desk, and calls off a check for one, as the user wants the module
    // reading again.
    private func turnOn(_ permission: ModulePermission, module id: String) async {
        let store = await openedStore()
        guard var now = lists.entry(id) ?? modules[id], lists.canAsk(now.origin), !stopped,
            now.manifest.permissions.contains(where: { $0.permission == permission }),
            !store.record(id).grants.has(permission, in: now.manifest)
        else { return }
        var shown: ModuleManifest
        repeat {
            shown = now.manifest
            let allowed = await desk.ask(approval(now, new: [permission], kind: .switchedOn))
            // The module may have been removed, or Developer mode turned off for a dev module,
            // while the user answered.
            guard allowed, !stopped, forgetting[id] == nil,
                let next = lists.entry(id) ?? modules[id],
                lists.canAsk(next.origin),
                next.manifest.permissions.contains(where: { $0.permission == permission })
            else { return }
            now = next
        } while !hasSameTerms(permission, shown, now.manifest)
        let manifest = now.manifest
        update(id) { record in
            record.grants.set(permission, on: true)
            if permission == .jobs { record.suggests = manifest.suggests }
            if permission == .openLinks { record.hosts = manifest.linkHosts }
            record.allowAfresh([permission], on: jobTerms(manifest))
        }
        if permission == .jobsAuto { jobsService.refresh(id) }
        if permission == .slackRead {
            desk.drop(module: id, only: .clearData)
            storageService.dropOffer(module: id)
            if needsChannels(id) { startPicking(now) } else { tell(id, channels(of: id)) }
        }
    }

    // Whether the approval of the permission says the same for both manifests.
    private func hasSameTerms(
        _ permission: ModulePermission, _ one: ModuleManifest, _ other: ModuleManifest
    ) -> Bool {
        switch permission {
        case .jobs: jobTerms(one) == jobTerms(other)
        case .openLinks: one.linkHosts == other.linkHosts
        // These have no terms. A new permission has to say here whether it does.
        case .notify, .readSessions, .readUsage, .readServiceStatus, .jobsAuto, .discuss,
            .slackRead:
            true
        }
    }
}

// Whether a module may read a channel: the user chose it in the connected workspace, or chose it
// and Slack isn't connected, or never chose it there.
enum ChannelAccess: Sendable, Equatable {
    case inForce, notConnected, notChosen
}

// The Event log's lines about something taken from a module: a permission, or, while the
// permission itself is still on, a channel, part of its daily cap or the model it had.
private enum TakenText {
    // trying is false when there's no save to try again, which only the restart lines know of.
    static func unsaved(on: Bool, afterRestart: Bool, trying: Bool = true) -> String {
        let still = trying ? " Bifrost is still trying." : ""
        return switch (on, afterRestart) {
        case (false, false):
            "Bifrost couldn't save a permission that was taken away. It stays off, and Bifrost "
                + "is trying again."
        case (false, true):
            "Bifrost couldn't save a permission that was taken away, so it may be on again after a "
                + "restart.\(still)"
        case (true, false):
            "Bifrost couldn't save a change to what this module may do. It still applies, and "
                + "Bifrost is trying again."
        case (true, true):
            "Bifrost couldn't save a change to what this module may do, so it may be undone after "
                + "a restart.\(still)"
        }
    }

    // When nothing can be saved for as long as Bifrost runs.
    static let untilQuit =
        "Bifrost can't save what this module may do, so this change applies until Bifrost quits, "
        + "and then the module asks again."

    static func saved(on: Bool) -> String {
        on
            ? "The change to what this module may do is saved now."
            : "The permission that was taken away is saved now."
    }
}

// Lets the init hand the services and the desk closures that reach the core, which only exists
// once they're made.
@MainActor
private final class CoreRef {
    weak var core: HeimdallCore?
}

// Set once a task that Task.immediate started has taken its own entry out of the core's map of
// offers or pickers, which it does in the very turn it starts when the desk answers at once.
@MainActor
private final class EntryTaken {
    var yes = false
}

// One module's Settings switch for one permission.
private struct SwitchOn: Hashable {
    let module: String
    let permission: ModulePermission
}
