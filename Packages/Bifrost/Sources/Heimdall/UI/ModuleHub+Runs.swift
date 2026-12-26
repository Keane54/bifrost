import BifrostFoundation
import BifrostLayout
import Foundation
import Observation

// One module while any of its panels is open, minimised ones included: its mirror, its run and
// its notice. Each start makes a new runtime with a new relay, and the ticket goes up on every
// start and stop, so a run that a newer one has replaced can't touch the session when it ends.
@MainActor
@Observable
final class ModuleSession {
    let id: String
    let mirror = MirrorTree()
    var notice: ModuleNotice?
    // Observed, as the notice of a stopped module depends on how many there are.
    var open: Set<PanelID> = []
    @ObservationIgnored var shown: Set<PanelID> = []
    // The latest run's runtime. It stays after the run ends, as its shadow tree still holds the
    // last good screen, which a panel that shows again draws from.
    @ObservationIgnored var runtime: ModuleRuntime?
    // The locale and time zone the latest runtime handed its module.
    @ObservationIgnored var environment: HostEnvironment?
    // The start, from the code read to the end of the run, while it's going on.
    @ObservationIgnored var run: Task<Void, Never>?
    @ObservationIgnored var ticket = 0
    // The frame clock's token for the latest run's relay.
    @ObservationIgnored var token: Int?
    // True when the latest runtime sends batches to the screen, or will once its attach lands.
    // Attaches and detaches go to the runtime one after another, in the order they're asked for.
    @ObservationIgnored var attached = false
    @ObservationIgnored var screen: Task<Void, Never>?
    // When Resume was last pressed, and when the latest run's screen last fell behind, on the
    // hub's clock.
    @ObservationIgnored var lastResume: Duration?
    @ObservationIgnored var lastOverflow: Duration?
    // The channels the latest run's sample file lists, which a sample mode SourceLink to a Slack
    // message needs, as its calls do. A real run has none.
    var sampleChannels: Set<String> = []

    init(id: String) {
        self.id = id
    }
}

// Starting and stopping each module's run, and its screen while it runs.
extension ModuleHub {
    // Whether the module may start or act now: Bifrost has a host and isn't quitting, and a dev
    // module needs Developer mode on as well, as the app last set it and as the settings have it.
    func canStart(_ module: ModuleEntry) -> Bool {
        guard !stopped, isAvailable else { return false }
        return !module.isDev || (lists.developerOn == true && developerMode())
    }

    // True while the run the ticket names is the module's current one and may still act: the
    // module's listed and may start. A run's calls ask it.
    private func isCurrent(_ session: ModuleSession, ticket: Int) -> Bool {
        guard sessions[session.id] === session, session.ticket == ticket,
            let module = entry(session.id)
        else { return false }
        return canStart(module)
    }

    // Starts a module whose panel is open and that hasn't run or tried to since its first panel
    // opened or Developer mode came on. One that ended keeps its notice until Resume or Reload.
    func startIfIdle(_ session: ModuleSession) {
        guard !session.open.isEmpty, session.run == nil, session.runtime == nil,
            session.notice == nil
        else { return }
        start(session)
    }

    // Reads the module's files off the main actor, then runs it, unless something stopped the
    // start meanwhile. A dev module's folder is read once, with its sample data for sample mode,
    // and while it holds no whole build of the module the start runs the build kept from its last
    // Load or Reload (DevFolder.start). First its manifest's requires is held to the inventory, as
    // Bifrost may have gone back to a version that can't meet what a module installed or loaded
    // on a later one needs, and then nothing is read or spawned: the module keeps its record, its
    // panels say why, and it runs again on a Bifrost that has what it needs.
    func start(_ session: ModuleSession) {
        guard sessions[session.id] === session, session.run == nil,
            let hostPath = config.hostPath, let module = entry(session.id), canStart(module)
        else { return }
        if let incompatibility = config.inventory.incompatibility(of: module.manifest) {
            let refusal = LoadRefusal.needsNewerBifrost(incompatibility).logged(to: core)
            problems.set(session.id, refusal)
            session.notice = .of(refusal)
            return
        }
        core?.links.records.worked(.fitting(session.id))
        session.ticket += 1
        let ticket = session.ticket
        let (limits, callLimits, codeRead) = (config.limits, self.callLimits, self.codeRead)
        let inventory = config.inventory
        let kept = module.isDev ? dev.kept[module.id] : nil
        session.run = Task { [weak self] in
            let read: StartRead
            if module.isDev {
                read = await DevFolder.start(
                    module, kept: kept, limits: limits, callLimits: callLimits,
                    inventory: inventory)
            } else {
                switch await codeRead(module, limits) {
                case .success(let code): read = .run(code, sample: nil, keep: nil, standing: nil)
                case .failure(let refusal): read = .refused(refusal)
                }
            }
            await self?.launch(
                session, ticket: ticket, module: module, read: read, hostPath: hostPath)
        }
        if !module.sampleData { askAtStart(module) }
    }

    // Asks about any permission of the module the user has never answered, while it starts and runs
    // without it. An Allow that changes what it holds starts a run that's going afresh, as a
    // Reload's does, so the module finds out. Sample mode reaches nothing real, so it asks nothing.
    private func askAtStart(_ module: ModuleEntry) {
        guard let core else { return }
        Task { [weak self] in
            guard await core.askAtStart(module), let self, let session = self.sessions[module.id],
                session.run != nil, let now = self.entry(module.id)
            else { return }
            self.startAgain(session, as: now)
        }
    }

    private func launch(
        _ session: ModuleSession, ticket: Int, module: ModuleEntry, read: StartRead,
        hostPath: String
    ) async {
        guard session.ticket == ticket else { return }
        guard canStart(module) else {
            session.run = nil
            return
        }
        let code: ModuleCode
        var data: SampleData?
        var standing: LoadRefusal?
        do throws(LoadRefusal) {
            switch read {
            case .changed:
                // As the runtime's own check of the code says, with nothing on the row.
                problems.set(session.id, nil)
                session.notice = .codeChanged
                session.run = nil
                return
            case .refused(let refusal):
                throw refusal
            case .run(let given, let sample, let keep, let refusal):
                // A run in sample mode never starts without its file's answers, so it can't fall
                // back to the core's services.
                if module.sampleData {
                    data = try (sample ?? .failure(.sampleData(.missing))).get()
                }
                if let keep, let listed = entry(session.id), keep.isBuild(of: listed) {
                    dev.kept[session.id] = keep
                }
                code = given
                standing = refusal
            }
        } catch {
            problems.set(session.id, error.logged(to: core))
            session.notice = .of(error)
            session.run = nil
            return
        }
        // A kept build that runs in place of a whole build Bifrost refused leaves that refusal on
        // the row, as it's what the author has to put right.
        problems.set(session.id, standing)
        let runtime = makeRuntime(
            session, ticket: ticket, module: module, code: code, sample: data, hostPath: hostPath)
        let end = await runtime.run()
        reportKill(end, of: module.id, usage: runtime.hostUsage)
        guard session.ticket == ticket else { return }
        core?.runEnded(session.id)
        session.run = nil
        session.notice = notice(after: end, of: session)
    }

    // A host the watchdog killed for its memory, a hang or its processor time goes to the health
    // log as well, with the CPU time it had used by the watchdog's last read, so the kill outlives
    // a Clear of the Event log. It's reported even when a newer run has taken over, as the kill was
    // real.
    private func reportKill(_ end: RuntimeEnd, of id: String, usage: HostUsage?) {
        let why: ModuleKill
        switch end {
        case .overMemory(let footprint): why = .memory(footprint)
        case .hung: why = .hang
        case .busy: why = .busy
        default: return
        }
        config.health(.moduleStopped(module: id, why: why, cpuTime: usage?.cpuTime))
    }

    // The new run gets its own relay, added before its first attach: it counts its attaches from
    // 1 again, so batches of the old run must never land on the new tree. The mirror starts empty.
    // Every line the run logs, the host's stderr included, starts with the module's id, so the
    // Event log says which module it came from. Its calls go to Heimdall's core while the run is
    // the module's current one, and an event goes to the host as the user typed it, as handing
    // that text to the module is what a field is for (user decision, 2026-12-01). A run in sample
    // mode gets a router of its own, with the sample policy and the samples over the sample file
    // and a fresh storage in memory, and the core never makes one for it, so none of its calls
    // can reach a real service. The runtime gets the open panels before it runs, so the module
    // hears them straight after its code, in sample mode as well, and panelOpened and
    // panelClosed tell it of each change from then on.
    private func makeRuntime(
        _ session: ModuleSession, ticket: Int, module: ModuleEntry, code: ModuleCode,
        sample: SampleData?, hostPath: String
    ) -> ModuleRuntime {
        if let token = session.token { frames.remove(token) }
        session.mirror.clear()
        let relay = ScreenRelay(
            backlog: config.limits.screenBacklog, wake: Self.waker(for: frames))
        session.token = frames.add(relay, to: session.mirror) { [weak self, weak session] in
            guard let self, let session else { return }
            self.redraw(session)
        }
        let (id, log) = (module.id, log)
        let isOn: @MainActor @Sendable () -> Bool = { [weak self, weak session] in
            guard let self, let session else { return false }
            return self.isCurrent(session, ticket: ticket)
        }
        let router: any CallRouter
        if let sample {
            if let note = sample.unusedNote { log("\(id): \(note)") }
            router = HeimdallRouter(
                policy: .sample(manifest: module.manifest, data: sample, entry: module, isOn: isOn),
                services: .samples(
                    data: sample, limits: callLimits, clock: clock, log: { log("\(id): \($0)") }),
                limits: callLimits, clock: clock)
        } else {
            router = core?.router(for: module, isOn: isOn) ?? UnavailableCalls()
        }
        let environment = config.environment()
        session.environment = environment
        let runtime = ModuleRuntime(
            manifest: module.manifest, code: code, hostPath: hostPath,
            environment: environment, inventory: config.inventory,
            limits: config.limits, relay: relay, router: router, clock: clock,
            log: { log("\(id): \($0)") }, records: core?.links.records ?? .none)
        runtime.setPanels(openPanelIDs(of: session, in: module.manifest))
        if let name = focusedName(of: session, in: module.manifest) { _ = runtime.focus(name) }
        session.runtime = runtime
        session.sampleChannels = Set(sample?.chosenChannels?.map(\.id) ?? [])
        session.attached = false
        session.notice = nil
        session.lastOverflow = nil
        updateScreen(session)
        return runtime
    }

    // A relay's wake, which asks the frame clock for a frame from the main actor.
    private static func waker(for frames: FrameClock) -> @Sendable () -> Void {
        { [weak frames] in
            let target = frames
            Task { @MainActor in target?.needFrame() }
        }
    }

    // A pause within againSoon of a Resume stops the module until its last panel closes.
    private func notice(after end: RuntimeEnd, of session: ModuleSession) -> ModuleNotice? {
        let soon = session.lastResume.map { timeline.now() - $0 < config.limits.againSoon }
        return ModuleNotice.of(end, afterResume: soon ?? false)
    }

    // Kills the session's host at once, from this thread, and the run's end is ignored when it
    // comes. The new ticket stops a start that's still reading module.js, and a runtime that's
    // still spawning kills its host as soon as the spawn's done, so the run task isn't cancelled
    // as well: the kill is the one way a host ends here.
    func halt(_ session: ModuleSession) {
        session.ticket += 1
        session.run = nil
        session.runtime?.kill()
    }

    // Stops the session, tells the core its run has ended, which ends its module jobs, running or
    // waiting (user decision, 2026-12-01), and stops the Slack reader working for it, and lets go
    // of its screen and notice, as if no panel had opened yet. A run that ends by itself tells the
    // core as it ends (launch).
    func end(_ session: ModuleSession) {
        halt(session)
        core?.runEnded(session.id)
        session.runtime = nil
        session.attached = false
        session.notice = nil
        session.lastResume = nil
        if let token = session.token {
            frames.remove(token)
            session.token = nil
        }
        session.mirror.clear()
    }

    // Starts the session afresh on the module's new version. A panel the manifest no longer names
    // has nothing to draw, so it closes.
    func startAgain(_ session: ModuleSession, as module: ModuleEntry) {
        let names = Set(module.manifest.panels.map(\.id))
        let dropped = session.open.filter { panel in
            guard case .module(_, let name) = panel else { return true }
            return !names.contains(name)
        }
        end(session)
        for panel in dropped.sorted() { self.close(panel) }
        start(session)
    }

    // The time zone or the region has changed. A host gets both once, with its code, so each module
    // that runs on the old ones starts afresh, as a Reload starts it.
    func environmentChanged() {
        let now = config.environment()
        for session in sessions.values.sorted(by: { $0.id < $1.id }) where session.run != nil {
            guard let given = session.environment, given != now, let module = entry(session.id)
            else { continue }
            startAgain(session, as: module)
        }
    }

    // Hears of each change for as long as Bifrost runs.
    func followEnvironment() -> [Task<Void, Never>] {
        let changes: [Notification.Name] = [
            .NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification,
        ]
        return changes.map { name in
            let changed = NotificationCenter.default.notifications(named: name)
            return Task { [weak self] in
                for await _ in changed { self?.environmentChanged() }
            }
        }
    }

    // Stops the session and closes its panels. The canvas may close each one at once, which
    // comes back here as panelClosed.
    func closeAll(_ session: ModuleSession) {
        let panels = session.open.sorted()
        end(session)
        for panel in panels { self.close(panel) }
    }

    // Attaches the latest runtime while a panel shows in a window that shows, and detaches it
    // otherwise.
    func updateScreen(_ session: ModuleSession) {
        guard let runtime = session.runtime else { return }
        let wanted = windowShown && !session.shown.isEmpty
        guard wanted != session.attached else { return }
        session.attached = wanted
        queueScreen(session, runtime, attach: wanted)
    }

    // The relay went over its backlog and dropped what it held, so the module draws again from a
    // new attach's snapshot of the shadow tree. A second overflow within overflowAgain pauses the
    // module instead, as panels that keep falling behind would only keep drawing it again.
    private func redraw(_ session: ModuleSession) {
        guard let runtime = session.runtime, session.attached else { return }
        let now = timeline.now()
        if let last = session.lastOverflow, now - last < config.limits.overflowAgain {
            runtime.pause(.screenBacklog)
            return
        }
        session.lastOverflow = now
        queueScreen(session, runtime, attach: true)
    }

    // Attaches and detaches go to the runtime one after another, in the order they're asked for.
    // An attach resets the mirror to the runtime's snapshot, unless a newer run has taken over by
    // then.
    private func queueScreen(_ session: ModuleSession, _ runtime: ModuleRuntime, attach: Bool) {
        let previous = session.screen
        session.screen = Task {
            await previous?.value
            if attach {
                let snapshot = await runtime.attach()
                if session.runtime === runtime { session.mirror.reset(snapshot) }
            } else {
                await runtime.detach()
            }
        }
    }

    // The processes Bifrost runs for modules now, for the Performance panel: the host of each
    // module that's running, sample mode included, then the CLI of each job that runs, each under
    // its module's name. A host leaves the list once its run has ended.
    package func moduleProcesses() -> [ModuleProcess] {
        let hosts = sessions.keys.sorted().compactMap { id -> ModuleProcess? in
            guard let pid = sessions[id]?.runtime?.pid else { return nil }
            return ModuleProcess(pid: pid, module: id, name: processName(of: id), kind: .host)
        }
        let jobs = (core?.jobsService.processes() ?? []).map { job in
            ModuleProcess(
                pid: job.pid, module: job.module, name: processName(of: job.module), kind: .job)
        }
        return hosts + jobs
    }

    // The name the module shows, or its id once it's no longer listed.
    private func processName(of id: String) -> String {
        entry(id)?.manifest.name ?? id
    }
}
