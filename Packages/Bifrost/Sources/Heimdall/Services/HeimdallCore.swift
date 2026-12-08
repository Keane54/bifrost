import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation
import Observation

// Heimdall's side of every module call: it owns heimdall.json, each module's storage, the job
// queue and the desk, and gives each run a router bound to its own module. Only a build with the
// host makes one, and it opens heimdall.json in the background as soon as it's made, after
// emptying the job root, so nothing a job left behind at the last quit survives. Every call waits
// for the store.
//
// A service checks the module's grant again from the in-memory record in the same main-actor
// turn as its side effect, so a permission switched off while a call waited lets nothing
// through.
@MainActor
@Observable
package final class HeimdallCore {
    package let desk: HeimdallDesk
    package let jobs: ModuleJobs

    // Goes up on every change to a record, so a view that reads one redraws when it changes.
    private var changes = 0

    @ObservationIgnored private let supportFolder: URL
    @ObservationIgnored private let jobsRoot: URL
    @ObservationIgnored private let links: HeimdallLinks
    // The caps on every module's calls, which a sample mode run's router keeps as well.
    @ObservationIgnored let limits: CallLimits
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let opening: Task<HeimdallStore, Never>
    @ObservationIgnored private var store: HeimdallStore?
    // The newest module each router was made for, which the job queue reads its policy from.
    @ObservationIgnored private var modules: [String: ModuleEntry] = [:]
    // One storage per module for as long as the app runs, so a Reload never has two writing the
    // same file. forget closes and drops it.
    @ObservationIgnored private var storages: [String: ModuleStorage] = [:]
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
        clock: any Clock<Duration>, log: @escaping @Sendable (String) -> Void
    ) {
        let me = CoreRef()
        let modulesFolder = supportFolder.appending(path: "Modules", directoryHint: .isDirectory)
        self.supportFolder = supportFolder
        self.jobsRoot = jobsRoot
        self.links = links
        self.limits = limits
        self.clock = clock
        // The 10-minute wait for a turn counts the time the Mac sleeps, so it's on the
        // continuous clock rather than the app's.
        jobs = ModuleJobs(
            limits: limits, clock: ContinuousClock(),
            policy: { me.core?.jobPolicy($0) },
            count: { me.core?.countJob($0) },
            run: { [links, jobsRoot] request, module, model in
                guard let claude = await links.claude() else { return .failure(.jobFailed) }
                return await HeimdallCore.runJob(
                    request, module: module, model: model, claude: claude, root: jobsRoot,
                    limits: limits, secrets: links.secrets, log: log)
            })
        // A module's own folder is its author's, and a CLAUDE.md, settings or hooks there would
        // steer a session, so Discuss refuses every module's folder as well as module data.
        desk = HeimdallDesk(
            limits: limits, clock: clock,
            roots: { [modulesFolder, jobsRoot] in
                [modulesFolder, jobsRoot] + (me.core?.moduleFolders() ?? [])
            },
            // The row id a start gives is kept as well as the short id, so the row hides by
            // either.
            startSession: { [links] spec, launched in
                let result = await links.startSession(spec, launched)
                if case .success(let row) = result { me.core?.recordDiscuss(row) }
                return result
            },
            recordSession: { me.core?.recordDiscuss($0) },
            open: links.openHeimdall, close: links.closeHeimdall)
        let opening = Task {
            await HeimdallCore.remove(jobsRoot)
            return await HeimdallStore.open(folder: supportFolder)
        }
        self.opening = opening
        me.core = self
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
        allow(entry.manifest)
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
    // with llm-jobs, unless they've turned llm-jobs off, when the module asked them nothing about
    // it and the switch's own approval takes the suggestion once they turn it back on.
    func allow(_ manifest: ModuleManifest) {
        change(manifest.id) { record in
            record.grants.allow(manifest)
            if !record.grants.removed.contains(.jobs) { record.suggests = manifest.suggests }
        }
    }

    // Removes everything Bifrost keeps for the module: its jobs end, its Discuss request goes,
    // its Reload and switch approvals are answered No, its record and storage are deleted and
    // its job folder is emptied. The storage is closed before its folder goes, and the job
    // folder only goes once the module's jobs have ended, as a run empties its folder again at
    // its end, so nothing can bring either back. A call that needs the storage meanwhile waits
    // for all of this.
    package func forget(_ id: String) async {
        await startForget(id).value
    }

    // The forget, started now: everything in memory goes at once and the files follow in the
    // task, which ends once they've gone.
    func startForget(_ id: String) -> Task<Void, Never> {
        jobs.cancel(id)
        let runs = jobs.runs(of: id)
        desk.drop(module: id)
        desk.refuseChanges(of: id)
        modules[id] = nil
        let storage = storages.removeValue(forKey: id)
        whenOpen { [weak self] store in self?.forgetRecord(id, in: store) }
        let previous = forgetting[id]
        let (support, root) = (supportFolder, jobsRoot)
        let work = Task {
            await previous?.value
            // The newest save holds the forget, whether it ran now or once the store opened.
            _ = await openedStore()
            await lastSave?.value
            await storage?.close()
            if let folder = ModuleStorage.folder(for: id, in: support) {
                await ModuleStorage.remove(folder: folder)
            }
            for run in runs { _ = await run.value }
            if ModuleManifest.isValidID(id) {
                await Self.remove(root.appending(path: id, directoryHint: .isDirectory))
            }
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
    // else the manifest's suggestion the user last allowed, else the standard, and the jobs it's
    // started today.
    package func policy(_ entry: ModuleEntry) -> JobPolicy {
        let manifest = entry.manifest
        let kept = record(manifest.id)
        return JobPolicy(
            allowed: kept.grants.has(.jobs, in: manifest),
            auto: kept.grants.has(.jobsAuto, in: manifest),
            model: kept.model ?? kept.suggests?.model ?? .standard,
            cap: kept.dailyCap ?? kept.suggests?.dailyCap ?? limits.dailyCap,
            usedToday: kept.usedToday(Self.today()))
    }

    // A Settings switch. Off takes the permission away at once, ends the module's jobs for
    // llm-jobs and its Discuss request for discuss. On asks first, with the permission marked
    // New, and only Allow turns it back on, as only the user's Allow in Heimdall's panel ever
    // gives a module a permission. llm-jobs-auto turned on lets a waiting job start at once. A
    // second On for the same switch while it still asks gives back the ask that's waiting, and
    // On for a dev module while Developer mode is off asks nothing.
    @discardableResult
    package func setPermission(_ permission: ModulePermission, on: Bool, module id: String)
        -> Task<Void, Never>
    {
        guard on else {
            change(id) { $0.grants.set(permission, on: false) }
            switch permission {
            case .jobs: jobs.cancel(id)
            case .discuss: desk.drop(module: id)
            case .notify, .readSessions, .readUsage, .readServiceStatus, .jobsAuto: break
            }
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

    // A press of the module's DiscussButton, which goes straight to the desk and never through
    // the module. It needs the discuss grant, like the call, and only the user's press gets
    // here, so it skips the cooldown after a cancel. A desk that's busy still refuses it, and
    // then the press does nothing.
    package func discussFromButton(_ request: DiscussRequest, module: ModuleEntry) {
        let id = module.id
        guard !stopped, forgetting[id] == nil, granted(.discuss, to: module) else { return }
        _ = desk.discuss(
            DiscussAsk(
                module: id, moduleName: module.manifest.name, source: module.source,
                request: request),
            pressed: true)
    }

    // Ends every job at once and refuses everything after, as Bifrost quits.
    package func stopAll() {
        stopped = true
        jobs.stopAll()
    }

    // Waits until heimdall.json has opened, which makes the Modules folder.
    package func waitForOpen() async {
        _ = await openedStore()
    }

    // Waits until every forget has finished, each storage's newest values are on disk and
    // heimdall.json holds the newest records, changes made before it opened included, so a quit
    // keeps them.
    func waitForWrites() async {
        if !pending.isEmpty { _ = await openedStore() }
        for task in forgetting.values { await task.value }
        for storage in storages.values { await storage.flush() }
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

    // The module's storage. A call that comes while the module's being forgotten waits for that
    // to finish, and then gets nothing unless the module's on again.
    func storage(for id: String, while isOn: @MainActor () -> Bool) async -> ModuleStorage? {
        if let pending = forgetting[id] {
            await pending.value
            guard isOn() else { return nil }
        }
        if let storage = storages[id] { return storage }
        guard let folder = ModuleStorage.folder(for: id, in: supportFolder) else { return nil }
        let storage = ModuleStorage(folder: folder, limits: limits, clock: clock)
        storages[id] = storage
        return storage
    }

    // A notification goes out with the module's name in front of its title, and only while
    // Settings has Notifications on. The module gets null either way.
    func notify(from module: ModuleEntry, title: String, body: String) {
        guard links.notificationsOn() else { return }
        links.notify(module.id, "\(module.manifest.name): \(title)", body)
    }

    // Bifrost's sessions apart from the ones Discuss started, matched by row id and by short id,
    // as a session's recorded by its short id the moment it launches, before it has a row.
    func listedSessions() -> [SessionSummary] {
        let hidden = Set(store?.discussSessions ?? [])
        return links.sessions().filter { row in
            !hidden.contains(row.id) && !(row.shortId.map { hidden.contains($0) } ?? false)
        }
    }

    func usage() -> UsageSummary? { links.usage() }

    func serviceStatus() -> [ServiceSummary] { links.serviceStatus() }

    // MARK: Private

    // The approval for the module's manifest, with the terms of its jobs when it asks for them,
    // and for an install or an update the version going in.
    private func approval(
        _ module: ModuleEntry, new: Set<ModulePermission>, kind: ApprovalRequest.Kind,
        update: UpdateInfo? = nil
    ) -> ApprovalRequest {
        let manifest = module.manifest
        let jobs = manifest.permissions.contains { $0.permission == .jobs }
        let versioned = kind == .install || kind == .update
        return ApprovalRequest(
            module: manifest.id, name: manifest.name, source: module.source, tier: manifest.tier,
            permissions: manifest.permissions, new: new, kind: kind,
            jobs: jobs ? JobTerms(manifest.suggests, standardCap: limits.dailyCap) : nil,
            version: versioned ? manifest.version.text : nil, fromVersion: update?.from,
            notes: update?.notes)
    }

    // The folders Discuss refuses besides module data: every listed module's, and the folder of
    // each module a router was made for, so a module that's still running counts as well.
    private func moduleFolders() -> [URL] {
        Set(listedFolders() + modules.values.map(\.folder)).sorted()
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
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

    // Drops the record, and only saves when there was one, as every Load forgets its id first.
    private func forgetRecord(_ id: String, in store: HeimdallStore) {
        guard store.records[id] != nil else { return }
        lastSave = store.forget(id)
        changes += 1
    }

    // The Allow of llm-jobs allows the job terms the approval showed too.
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
        }
        if permission == .jobsAuto { jobs.refresh(id) }
    }

    // nil for a module no router has been made for, which refuses its jobs.
    private func jobPolicy(_ id: String) -> JobPolicy? {
        guard store != nil, let module = modules[id] else { return nil }
        return policy(module)
    }

    // A job started: it counts against today's cap from now on.
    private func countJob(_ id: String) {
        let today = Self.today()
        update(id) { record in
            if record.jobDay != today {
                record.jobDay = today
                record.jobsToday = 0
            }
            record.jobsToday += 1
        }
    }

    // A Discuss session, kept by its short id. A request only reaches the desk through the
    // discuss grant, which needs heimdall.json open, so the store is there.
    private func recordDiscuss(_ shortID: String) {
        guard let store else { return }
        lastSave = store.addDiscussSession(shortID)
    }

    // Reads Bifrost's secrets off the main actor, as they can take a moment, then runs the job.
    // Its log lines go to the Event log, each with the module's id in front.
    @concurrent
    private static func runJob(
        _ request: JobRequest, module: String, model: ModelChoice, claude: ClaudeRunner,
        root: URL, limits: CallLimits, secrets: @Sendable () -> [String],
        log: @escaping @Sendable (String) -> Void
    ) async -> Result<WireValue, CallRefusal> {
        let run = JobRun(claude: claude, root: root, limits: limits) { log("\(module): \($0)") }
        return await run.run(request, module: module, model: model, secrets: secrets())
    }

    // Takes a folder away with whatever it holds. A link in its place goes as a link.
    @concurrent
    private static func remove(_ folder: URL) async {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    // Today as yyyy-MM-dd in the Mac's time zone, the day a job counts against.
    private static func today() -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = calendar.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

// Lets the init hand the queue and the desk closures that reach the core, which only exists once
// they're made.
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

    @MainActor private func allows(_ permission: ModulePermission) -> Bool {
        isOn() && core.granted(permission, to: module)
    }

    @MainActor func storageGet(_ key: String) async -> WireValue {
        guard let storage = await core.storage(for: id, while: isOn) else { return .null }
        return await storage.get(key)
    }

    @MainActor func storageSet(_ key: String, _ value: WireValue) async
        -> Result<Void, CallRefusal>
    {
        guard let storage = await core.storage(for: id, while: isOn) else {
            return .failure(.moduleOff)
        }
        return await storage.set(key, value)
    }

    @MainActor func notify(title: String, body: String) async {
        guard allows(.notify) else { return }
        core.notify(from: module, title: title, body: body)
    }

    // A Discuss start that's under way is waited for, so its session is recorded before the
    // rows are read and never shows here.
    @MainActor func sessions() async -> Result<[SessionSummary], CallRefusal> {
        await core.desk.waitForStart()
        guard allows(.readSessions) else { return .success([]) }
        return .success(core.listedSessions())
    }

    @MainActor func usage() async -> Result<UsageSummary?, CallRefusal> {
        .success(allows(.readUsage) ? core.usage() : nil)
    }

    @MainActor func serviceStatus() async -> Result<[ServiceSummary], CallRefusal> {
        .success(allows(.readServiceStatus) ? core.serviceStatus() : [])
    }

    @MainActor func job(_ request: JobRequest) async -> Result<WireValue, CallRefusal> {
        guard allows(.jobs) else { return .failure(.notAllowed) }
        return await core.jobs.submit(request, module: id)
    }

    @MainActor func discuss(_ request: DiscussRequest) async -> Result<Void, CallRefusal> {
        guard allows(.discuss) else { return .failure(.notAllowed) }
        return core.desk.discuss(
            DiscussAsk(
                module: id, moduleName: module.manifest.name, source: module.source,
                request: request))
    }

    func secrets() async -> [String] { readSecrets() }
}
