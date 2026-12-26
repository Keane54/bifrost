import BifrostHealth
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostApp
@testable import BifrostFoundation
@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostSessions
@testable import BifrostSettings
@testable import BifrostWindows
@testable import Heimdall

// The modules on their own, with no shell and no window: what Settings > Modules reaches, what a
// module gets of Bifrost's own data, the installs and what a build with no host leaves alone. The
// services run with the fake claude in its folder, the layout is only the model, and the parts of
// the window are plain values. ShellTests has what takes the window: the focus, the quit and the
// side bar.

// The folder picker a test answers in place of the system's: it keeps the message and button it
// was given, and gives the folder, or nil as a cancelled picker does.
@MainActor
private final class Picks {
    var folder: URL?
    var asked: [String] = []

    func pick(_ message: String, _ button: String) -> URL? {
        asked = [message, button]
        return folder
    }
}

// The modules in the home of the fake. moduleHost is the module host of the start, which no test
// runs, and moduleHostProblem says why the build has none. leftJob leaves a job's folder in this
// home's job root before the modules are made, as a quit in the middle of a job would, and the job
// folders are in the fake's folder, never the real temporary folder. starting changes the start
// before the modules are made from it, as the app does to lock their files.
@MainActor
private final class ModulesScope: ModuleScope {
    let fake: FakeClaude
    let services: AppServices
    let modules: ShellModules
    let layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1200, h: 800)))
    let dialogs: DialogHost
    let parts = RecordingParts()
    let picks = Picks()
    // The folder that stands in for the per-user temporary folder.
    let temporary: URL
    // How many times the modules showed the window.
    private(set) var shows = 0

    init(
        clock: any Clock<Duration>, moduleHost: String?, moduleHostProblem: HostProblem?,
        notifier: (any Notifier)?, poller: AccountPoller?, leftJob: Bool,
        starting: @MainActor (Shell.Start, AppServices) async throws -> Shell.Start
    ) async throws {
        UITestApp.prepare()
        fake = try FakeClaude()
        services = try AppServices.make(
            StartPlan.inHome(of: fake), fake: fake, clock: clock, notifier: notifier,
            poller: poller)
        await services.openUIStores()
        temporary = URL(filePath: fake.folder.appending("tmp"), directoryHint: .isDirectory)
        if leftJob {
            let job = JobsRoot.folder(support: services.supportFolder, temporary: temporary)
                .appending(path: "ideas", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
            try Data("left".utf8).write(to: job.appending(path: "left.txt"))
        }
        dialogs = DialogHost(look: PanelLook(), clock: services.clock)
        let start = Shell.Start(
            title: "Bifrost Dev", testHome: true, headless: true, debugBuild: false,
            moduleHost: moduleHost, moduleHostProblem: moduleHostProblem,
            temporaryFolder: temporary)
        weak var scope: ModulesScope?
        modules = ShellModules(
            start: try await starting(start, services), services: services, layout: layout,
            parts: parts.moduleParts, opener: WorkspaceOpener(clock: services.clock),
            window: ShellModulesWindow(
                style: {
                    PanelStyle(metrics: CanvasMetrics(interfaceScale: 100), transparency: 0)
                },
                window: { nil }, show: { scope?.shows += 1 }, runner: { nil },
                openSettings: { _ in }, leaveSettings: {},
                pickFolder: { [picks] in picks.pick($0, $1) }, dialogs: dialogs))
        scope = self
    }

    var home: URL { fake.home }
    // This home's job root.
    var jobsRoot: URL {
        JobsRoot.folder(support: services.supportFolder, temporary: temporary)
    }

    func setDeveloperMode(_ on: Bool) { modules.hub.setDeveloperMode(on) }

    // Stops the modules and the services, and waits for their stores to open and save, as a save
    // or an open after the folder has gone would make it again.
    func finish() async {
        modules.stop()
        await modules.hub.waitForOpen()
        await modules.hub.waitForWrites()
        services.stop()
        await services.usageAlertsSave?.value
        await fake.runner.close(within: .seconds(10))
        let saved = await waitUntil { self.services.registry?.isSaving != true }
        if !saved { Issue.record("A save of the registry store did not end.") }
        await services.uiState?.saveNow()
        await services.windowState?.update()
        await services.unsentText?.saveNow()
        fake.remove()
    }
}

// Run the body with a new scope, then finish the scope, also when the body throws.
@MainActor
private func withModules(
    clock: any Clock<Duration> = ContinuousClock(), moduleHost: String? = nil,
    moduleHostProblem: HostProblem? = nil, notifier: (any Notifier)? = nil,
    poller: AccountPoller? = nil, leftJob: Bool = false,
    starting: @MainActor (Shell.Start, AppServices) async throws -> Shell.Start = { start, _ in
        start
    },
    _ body: (ModulesScope) async throws -> Void
) async throws {
    let scope = try await ModulesScope(
        clock: clock, moduleHost: moduleHost, moduleHostProblem: moduleHostProblem,
        notifier: notifier, poller: poller, leftJob: leftJob, starting: starting)
    do {
        try await body(scope)
    } catch {
        await scope.finish()
        throw error
    }
    await scope.finish()
}

@MainActor
@Suite("the shell's modules", .serialized, .testTimeLimit, .tags(.realProcess))
struct ShellModulesTests {
    // The module host of the tests, a path that names no file, so nothing ever runs.
    private static let noHost = "/nonexistent/bifrost-module-host"

    // Settings > Modules reaches the module hub through the links. With no module host the
    // section keeps its later text. With one, a module loaded from a folder in the home shows its
    // folder with "~" and without a hidden character while Developer mode is on, which the
    // settings hand the hub, and the list empties when it goes off and comes back when it's on
    // again. The host path names no file, and no panel of the module opens, so nothing starts.
    @Test func theModuleLinksFollowTheHostAndDeveloperMode() async throws {
        try await withModules { scope in
            #expect(!scope.modules.settingsLinks().available())
            #expect(!scope.modules.hub.isAvailable)
        }
        try await withModules(moduleHost: "/nonexistent/bifrost-module-host") { scope in
            let links = scope.modules.settingsLinks()
            #expect(links.available())
            let folder = scope.fake.home.appending(
                path: "code/ide\u{202E}as", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let manifest = #"{"framework":1,"id":"ideas","name":"Ideas","version":"1.0.0","#
                + #""panels":[{"id":"main","title":"Ideas"}]}"#
            try Data(manifest.utf8).write(to: folder.appending(path: "bifrost-module.json"))
            try Data("void 0;\n".utf8).write(to: folder.appending(path: "module.js"))
            scope.setDeveloperMode(true)
            #expect(await scope.modules.hub.dev.load(folder: folder) == nil)
            let row = DevModuleRow(id: "ideas", name: "Ideas", folder: "~/code/ideas")
            expectEqual(links.rows(), [row])
            scope.setDeveloperMode(false)
            #expect(links.rows().isEmpty)
            scope.setDeveloperMode(true)
            expectEqual(links.rows(), [row])
            // The section's folder check reaches the hub: a folder that's gone shows on its row.
            try FileManager.default.removeItem(at: folder)
            await links.checkFolders()
            expectEqual(links.rows().first?.problem, "Bifrost couldn't find this module's folder.")
            links.remove("ideas")
            #expect(links.rows().isEmpty)
        }
    }

    // With Notifications off in Settings, a module's notification shows nothing, whether it comes
    // through the core or straight to the modules' own link, and before the settings open it's off.
    @Test func notificationsOffShowNothing() async throws {
        let notifier = FakeNotifier()
        try await withModules(moduleHost: Self.noHost, notifier: notifier) { scope in
            let modules = scope.modules
            #expect(!modules.links.notificationsOn())
            await scope.services.start()
            let store = try #require(scope.services.settings)
            try await store.edit { $0.notifications = false }
            let module = try await scope.loadModule("ideas", asks: [("notify", "To say hello.")])
            let core = try #require(modules.core)
            #expect(!modules.links.notificationsOn())
            #expect(core.granted(.notify, to: module))
            await notify(from: module, in: core, title: "Hello", body: "")
            modules.links.notify("ideas", "Ideas: Hello", "")
            #expect(!notifier.shown.contains { $0.source == .module(id: "ideas") })
        }
    }

    // A module's session list comes from the rows of the session list, each with its short id,
    // which the core needs to leave out the sessions Discuss started. Its usage is the session
    // usage while there are no account values, and a service's times are whole milliseconds. A
    // test home checks no status page, so the list of services is empty.
    @Test func theSessionSummariesComeFromTheRows() async throws {
        try await withModules(moduleHost: Self.noHost) { scope in
            let links = scope.modules.links
            #expect(links.sessions().isEmpty)
            #expect(links.usage() == nil)
            await scope.services.start()
            await waitUntil { scope.services.sessions.rows.count == 2 }
            let rows = scope.services.sessions.rows
            let summaries = links.sessions()
            expectEqual(summaries.map(\.id), rows.map(\.sessionId))
            expectEqual(summaries.map(\.shortId), rows.map { $0.shortId?.text })
            expectEqual(Set(summaries.compactMap(\.shortId)), ["5a0e0001", "5a0e0002"])
            expectEqual(summaries.map(\.name), rows.map(\.name))
            expectEqual(summaries.map(\.state), rows.map(\.state))
            expectEqual(summaries.map(\.folder), rows.map(\.cwd))
            expectEqual(summaries.map(\.branch), rows.map(\.branch))
            expectEqual(summaries.map(\.lastActivity), rows.map(\.lastActivity))

            let registry = try #require(scope.services.registry)
            let now = Int(Date().timeIntervalSince1970 * 1000)
            let limits = RateLimits(
                fiveHour: RateWindow(usedPercent: 94.6, resetsAt: now + 3_600_000))
            registry.pushLive(
                .usage(
                    sessionId: FakeClaude.alpha.sessionId, at: now,
                    LiveUsage(rateLimits: limits)))
            await waitUntil { links.usage() != nil }
            let usage = try #require(links.usage())
            expectEqual(usage.source, "session")
            expectEqual(usage.fiveHour, UsageWindow(usedPercent: 95, resetsAt: now + 3_600_000))
            #expect(usage.sevenDay == nil)

            #expect(await links.serviceStatus().isEmpty)
            let at = Date(timeIntervalSince1970: 1_800_000_000.5)
            let status = ServiceStatus(
                id: .github, level: .minor, since: at,
                incidents: [
                    Incident(name: "Slow", impact: .minor, status: "investigating", startedAt: at)
                ], checkedAt: at)
            let incident = IncidentSummary(
                name: "Slow", impact: "minor", status: "investigating",
                startedAt: 1_800_000_000_500)
            expectEqual(
                ShellModules.serviceSummaries([status]),
                [
                    ServiceSummary(
                        id: "github", name: "GitHub", level: "minor", since: 1_800_000_000_500,
                        checkedAt: 1_800_000_000_500, incidents: [incident])
                ])
        }
    }

    // Settings > Modules reaches Heimdall's core: each row shows its tier, the permissions with
    // their reasons and whether each grant counts, and the module jobs group. A switch turned off
    // takes the grant away at once, and one turned on asks in Heimdall's panel and only counts
    // after Allow. The model and the cap reach the record. A Bifrost Dev build that names a host
    // it hasn't built says so, and has no core.
    @Test func settingsLinksReachTheCore() async throws {
        try await withModules(moduleHost: Self.noHost) { scope in
            let modules = scope.modules
            let core = try #require(modules.core)
            let links = modules.settingsLinks()
            #expect(links.hostProblem() == nil)
            _ = try await scope.loadModule(
                "ideas",
                asks: [
                    ("notify", "To say hello."), ("llm-jobs", "To sum up."),
                    ("llm-jobs-auto", "To sum up each morning."),
                ])
            #expect(scope.layout.layout.frame(of: .heimdall) == nil)
            // llm-jobs-auto only counts with llm-jobs, so its switch is off and can't change
            // while llm-jobs is off.
            func permissions(_ notify: Bool, jobs: Bool = true) -> [ModulePermissionRow] {
                [
                    ModulePermissionRow(
                        id: "notify", title: ModulePermission.notify.title,
                        reason: "To say hello.", on: notify),
                    ModulePermissionRow(
                        id: "llm-jobs", title: ModulePermission.jobs.title,
                        reason: "To sum up.", on: jobs),
                    ModulePermissionRow(
                        id: "llm-jobs-auto", title: ModulePermission.jobsAuto.title,
                        reason: "To sum up each morning.", on: jobs, enabled: jobs),
                ]
            }
            let row = try #require(links.rows().first)
            expectEqual(row.tier, "Standard")
            expectEqual(row.permissions, permissions(true))
            expectEqual(row.jobs, ModuleJobsRow(model: .standard, cap: 50, usedToday: 0))

            links.setPermission("ideas", "notify", false)
            expectEqual(links.rows().first?.permissions, permissions(false))
            links.setPermission("ideas", "notify", true)
            await waitUntil { core.desk.current != nil }
            #expect(scope.layout.layout.frame(of: .heimdall) != nil)
            let item = try #require(core.desk.current)
            guard case .approval(let approval) = item.kind else {
                Issue.record("The switch didn't ask for approval.")
                return
            }
            #expect(approval.kind == .switchedOn && approval.new == [.notify])
            expectEqual(links.rows().first?.permissions, permissions(false))
            core.desk.answer(true, item: item.id)
            await waitUntil { links.rows().first?.permissions == permissions(true) }
            #expect(scope.layout.layout.frame(of: .heimdall) == nil)

            links.setModel("ideas", .haiku)
            links.setDailyCap("ideas", 7)
            expectEqual(
                links.rows().first?.jobs, ModuleJobsRow(model: .haiku, cap: 7, usedToday: 0))

            links.setPermission("ideas", "llm-jobs", false)
            expectEqual(links.rows().first?.permissions, permissions(true, jobs: false))
        }
        for problem in [HostProblem.notBuilt, .notBundled] {
            try await withModules(moduleHostProblem: problem) { scope in
                expectEqual(scope.modules.settingsLinks().hostProblem(), problem.text)
                #expect(scope.modules.core == nil)
            }
        }
    }

    // The daily cap for all modules in Settings > Modules reaches Heimdall's core: it starts at
    // the standard 200 with nothing used, a cap from the field reaches the core, and nil puts the
    // standard back. Settings' cap fields take the same ranges as Heimdall.
    @Test func theCapInAllReachesTheCore() async throws {
        expectEqual(ModulesRows.dailyCaps, CallLimits.standard.dailyCapRange)
        expectEqual(ModulesRows.dailyCapsInAll, CallLimits.standard.dailyCapInAllRange)
        try await withModules(moduleHost: Self.noHost) { scope in
            let core = try #require(scope.modules.core)
            let links = scope.modules.settingsLinks()
            await core.waitForOpen()
            #expect(links.jobsInAll() == (used: 0, cap: 200))
            links.setDailyCapInAll(350)
            #expect(core.jobsInAll() == (used: 0, cap: 350))
            #expect(links.jobsInAll() == (used: 0, cap: 350))
            links.setDailyCapInAll(nil)
            expectEqual(links.jobsInAll().cap, 200)
            await core.waitForWrites()
            #expect(!links.capInAllUnsaved())
            let folder = scope.services.supportFolder.appending(path: "Modules")
                .path(percentEncoded: false)
            let mode = { (bits: Int) in
                try FileManager.default.setAttributes(
                    [.posixPermissions: bits], ofItemAtPath: folder)
            }
            try mode(0o500)
            defer { try? mode(0o700) }
            links.setDailyCapInAll(5)
            #expect(await waitUntil { links.capInAllUnsaved() })
        }
    }

    // Module jobs run in this support folder's own folder in the temporary folder: its name and
    // a short hash of its full path, so two homes whose support folders have the same name never
    // share one. The core empties it at the start, so a job a quit cut short leaves nothing.
    @Test func theJobRootIsThisSupportFoldersOwn() async throws {
        let temporary = URL(filePath: "/private/tmp/t", directoryHint: .isDirectory)
        let a = URL(
            filePath: "/Volumes/a/Application Support/Bifrost Native Dev",
            directoryHint: .isDirectory)
        let b = URL(
            filePath: "/Volumes/b/Application Support/Bifrost Native Dev",
            directoryHint: .isDirectory)
        let rootA = JobsRoot.folder(support: a, temporary: temporary)
        expectEqual(
            rootA.path(percentEncoded: false),
            "/private/tmp/t/bifrost-module-jobs/Bifrost Native Dev-33150c1caa46/")
        expectEqual(
            JobsRoot.folder(support: b, temporary: temporary).path(percentEncoded: false),
            "/private/tmp/t/bifrost-module-jobs/Bifrost Native Dev-dca24e3def56/")
        let noSlash = URL(filePath: "/Volumes/a/Application Support/Bifrost Native Dev")
        expectEqual(JobsRoot.folder(support: noSlash, temporary: temporary), rootA)

        try await withModules(moduleHost: Self.noHost, leftJob: true) { scope in
            let root = scope.jobsRoot.path(percentEncoded: false)
            #expect(root.hasPrefix(scope.temporary.path(percentEncoded: false)))
            await scope.modules.hub.waitForOpen()
            #expect(!FileManager.default.fileExists(atPath: root))
        }
    }

    // A build with no module host makes no Modules folder and doesn't touch the job root, even
    // with Developer mode on.
    @Test func aBuildWithNoHostMakesNoModuleFolders() async throws {
        try await withModules(leftJob: true) { scope in
            await scope.services.start()
            scope.setDeveloperMode(true)
            await scope.modules.hub.waitForOpen()
            let modules = scope.services.supportFolder.appending(path: "Modules")
            #expect(!FileManager.default.fileExists(atPath: modules.path(percentEncoded: false)))
            let left = scope.jobsRoot.appending(path: "ideas/left.txt")
            #expect(FileManager.default.fileExists(atPath: left.path(percentEncoded: false)))
        }
    }

    // Install from folder… asks for the folder with the install texts and asks in Heimdall's
    // panel, and the module it installs is listed and runs with Developer mode off, as it's
    // only for authors (user decision, 2026-12-07). Its row shows its version and its folder
    // with "~", and Remove takes it off the list.
    @Test func installedModulesNeedNoDeveloperMode() async throws {
        try await withModules(moduleHost: Self.noHost) { scope in
            let modules = scope.modules
            let core = try #require(modules.core)
            scope.setDeveloperMode(false)
            expectEqual(modules.hub.lists.developerOn, false)
            let links = modules.settingsLinks()
            let source = try scope.writeModule(moduleFiles("demo", version: "1.0.0"), to: "demo")
            let picks = scope.picks
            picks.folder = source
            let install = Task { await links.installFromFolder() }
            await waitUntil { core.desk.current != nil }
            #expect(scope.layout.layout.frame(of: .heimdall) != nil)
            let item = try #require(core.desk.current)
            core.desk.answer(true, item: item.id)
            await expectEqual(install.value, .loaded)
            let texts = [ModulesRows.installPickerMessage, ModulesRows.installPickerButton]
            expectEqual(picks.asked, texts)
            expectEqual(modules.hub.entry("demo")?.isDev, false)
            #expect(links.rows().isEmpty)
            expectEqual(
                links.installed(),
                [
                    InstalledModuleRow(
                        id: "demo", name: "Demo", version: "1.0.0", source: "~/code/demo")
                ])
            #expect(modules.hub.notice(of: "demo") == nil)
            // A refused install comes back as its text, and a cancelled picker as nothing.
            await expectEqual(
                links.installFromFolder(),
                .refused(InstallRefusal.alreadyInstalled("demo").text ?? ""))
            picks.folder = nil
            await expectEqual(links.installFromFolder(), .cancelled)
            links.remove("demo")
            #expect(await waitUntil { links.installed().isEmpty })
        }
    }

    // A build with no module host makes no installed modules, no code host and no watcher, so
    // there's nothing to check and no Modules folder, and the installed links do nothing.
    @Test func aBuildWithNoHostMakesNoInstallerAndNoCheck() async throws {
        try await withModules { scope in
            let modules = scope.modules
            #expect(modules.installed == nil)
            let links = modules.settingsLinks()
            #expect(links.installed().isEmpty)
            await expectEqual(links.installFromFolder(), .cancelled)
            await expectEqual(links.installFromGitHub(), .cancelled)
            #expect(!scope.dialogs.isOpen)
            await links.checkForUpdates()
            #expect(await links.update("demo") == nil)
            #expect(await links.goBack("demo") == nil)
            await modules.hub.waitForOpen()
            let folder = scope.services.supportFolder.appending(path: "Modules")
            #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
            #expect(scope.parts.hostsMade == 0 && scope.parts.watchers.isEmpty)
            expectEqual(scope.parts.host.calls, 0)
        }
    }

    // A second copy of Bifrost, with the first a real process of its own that holds the modules'
    // lock. After 4 s it starts with no modules, says why in Settings, and opens none of their
    // files: opening one sets the mode of its folder back, and the core empties the job folders.
    // Once the first is killed the next start gets the lock, and its files open as usual.
    @Test func aSecondCopyRunsNoModulesAndOpensNoneOfTheirFiles() async throws {
        let clock = ManualClock()
        let marks = try TemporaryFolder()
        defer { marks.remove() }
        let names = ["heimdall.json", "installed.json", "dev-modules.json"]
        let kept = Data(#"{"version":1,"modules":{}}"#.utf8)
        var (first, start): (OtherCopy?, Shell.Start?) = (nil, nil)
        try await withModules(
            clock: clock, moduleHost: Self.noHost, leftJob: true,
            starting: { asked, services in
                start = asked
                let copy = try await OtherCopy.start(
                    support: services.supportFolder, marks: marks.url)
                first = copy
                #expect(copy.pid != getpid())
                let taking = Task { await asked.holdingModules(for: services) }
                let end = TaskEnd(taking)
                await waitUntil {
                    clock.advance(by: .milliseconds(100))
                    return end.ended
                }
                let held = await taking.value
                // In a normal home it would end here, for the first copy.
                var normal = Shell.Start(
                    title: "Bifrost", testHome: false, headless: true, debugBuild: false,
                    moduleHost: Self.noHost, temporaryFolder: marks.url)
                expectEqual(normal.otherCopy(among: [getpid(), copy.pid]), nil)
                let late = Task { [normal] in await normal.holdingModules(for: services) }
                let lateEnd = TaskEnd(late)
                await waitUntil {
                    clock.advance(by: .milliseconds(100))
                    return lateEnd.ended
                }
                normal = await late.value
                expectEqual(normal.otherCopy(among: [getpid(), copy.pid]), copy.pid)
                #expect(normal.otherCopy(among: [getpid()]) == nil)
                #expect(held.otherCopy(among: [getpid(), copy.pid]) == nil)
                let folder = services.supportFolder.appending(path: "Modules")
                for name in names { try kept.write(to: folder.appending(path: name)) }
                expectEqual(chmod(folder.path(percentEncoded: false), 0), 0)
                return held
            }
        ) { scope in
            let (modules, copy) = (scope.modules, try #require(first))
            let support = scope.services.supportFolder
            let folder = support.appending(path: "Modules").path(percentEncoded: false)
            defer { chmod(folder, 0o700) }
            var info = stat()
            #expect(modules.core == nil && modules.installed == nil && modules.heimdall == nil)
            #expect(modules.slackAccount == nil && !modules.hub.isAvailable)
            let links = modules.settingsLinks()
            #expect(!links.available())
            expectEqual(links.hostProblem(), ModulesRows.otherCopyHint)
            expectEqual(
                ModulesRows.otherCopyHint,
                "Modules are in use by another copy of Bifrost. Quit that copy, then reopen this "
                    + "one.")
            // A panel from a saved layout gives the same reason rather than asking for a module
            // that's installed to be added again.
            expectEqual(modules.hub.notice(of: "ideas")?.text, ModulesRows.otherCopyHint)
            await modules.hub.waitForOpen()
            await modules.hub.waitForWrites()
            #expect(stat(folder, &info) == 0 && info.st_mode & 0o777 == 0)
            let stamps = support.appending(path: "module-grants").path(percentEncoded: false)
            #expect(!FileManager.default.fileExists(atPath: stamps))
            let left = scope.jobsRoot.appending(path: "ideas/left.txt")
            #expect(FileManager.default.fileExists(atPath: left.path(percentEncoded: false)))

            expectEqual(chmod(folder, 0o700), 0)
            await copy.kill()
            let next = try #require(await start?.holdingModules(for: scope.services))
            #expect(next.moduleHost == Self.noHost && next.moduleHostProblem == nil)
            #expect(next.modulesLock != nil)
            for name in names {
                try expectEqual(Data(contentsOf: URL(filePath: "\(folder)/\(name)")), kept)
            }
            expectEqual(chmod(folder, 0), 0)
            _ = await HeimdallStore.open(folder: support)
            #expect(stat(folder, &info) == 0 && info.st_mode & 0o777 == 0o700)
        }
    }

    // A build with no host never waits for the lock, nor makes the Modules folder to take it.
    @Test func aBuildWithNoHostTakesNoLock() async throws {
        try await withModules(starting: { await $0.holdingModules(for: $1) }) { scope in
            #expect(scope.modules.settingsLinks().hostProblem() == nil)
            let modules = scope.services.supportFolder.appending(path: "Modules")
            #expect(!FileManager.default.fileExists(atPath: modules.path(percentEncoded: false)))
        }
    }

    // A click on an installed module's notification shows the window and opens the
    // module's first panel, with Developer mode off.
    @Test func aNotificationClickOpensAnInstalledModulesPanel() async throws {
        let notifier = FakeNotifier()
        try await withModules(moduleHost: Self.noHost, notifier: notifier) { scope in
            let modules = scope.modules
            await scope.services.start()
            let store = try #require(scope.services.settings)
            try await store.edit { $0.notifications = true }
            scope.setDeveloperMode(store.settings.developerMode)
            let files = moduleFiles(
                "demo", version: "1.0.0",
                panels: [("main", "Demo", "list"), ("inbox", "Inbox", nil)],
                asks: [("notify", "To say what's due.")])
            let module = try await scope.installModule(
                "demo", from: scope.writeModule(files, to: "demo"))
            expectEqual(modules.hub.lists.developerOn, false)
            let core = try #require(modules.core)
            await notify(from: module, in: core, title: "Hello", body: "Two due today")
            let note = AlertNote(
                title: "Demo: Hello", body: "Two due today", source: .module(id: "demo"))
            let index = try #require(notifier.shown.firstIndex(of: note))
            notifier.click(index)
            expectEqual(scope.shows, 1)
            #expect(scope.layout.layout.frame(of: .module(id: "demo", panel: "main")) != nil)
            #expect(scope.layout.layout.frame(of: .module(id: "demo", panel: "inbox")) == nil)
        }
    }

    // Install from GitHub… opens the install dialog, where a refusal keeps it open with its
    // reason. A ready release closes the dialog and only then asks in Heimdall's panel, and the
    // install's outcome comes back to Settings: in, refused when the user doesn't allow it, or
    // cancelled when the dialog closes without a ready release.
    @Test func aReadyReleaseClosesTheDialogAndAsksInHeimdallsPanel() async throws {
        try await withModules(moduleHost: Self.noHost) { scope in
            let modules = scope.modules
            let core = try #require(modules.core)
            let host = scope.parts.host
            try host.serve(tag: "v1.2.0", files: moduleFiles("demo", version: "1.2.0"))
            let links = modules.settingsLinks()

            let install = Task { await links.installFromGitHub() }
            let dialog = try await Self.installDialog(scope)
            dialog.type("not a repository")
            await dialog.install()
            expectEqual(dialog.refusal, InstallRefusal.release(.notARepo).text)
            #expect(host.calls == 0 && scope.dialogs.isOpen)
            dialog.type("example-owner/demo-module")
            await dialog.install()
            #expect(!scope.dialogs.isOpen)
            await waitUntil { core.desk.current != nil }
            #expect(scope.layout.layout.frame(of: .heimdall) != nil)
            let item = try #require(core.desk.current)
            guard case .approval(let approval) = item.kind else {
                Issue.record("Heimdall's panel shows something else.")
                return
            }
            #expect(approval.kind == .install && approval.module == "demo")
            expectEqual(approval.version, "1.2.0")
            core.desk.answer(true, item: item.id)
            await expectEqual(install.value, .loaded)
            expectEqual(links.installed().map(\.source), ["example-owner/demo-module"])

            try host.serve(tag: "v1.0.0", files: moduleFiles("other", version: "1.0.0"))
            let refused = Task { await links.installFromGitHub() }
            let second = try await Self.installDialog(scope)
            second.type("example-owner/other-module")
            await second.install()
            await waitUntil { core.desk.current != nil }
            let other = try #require(core.desk.current)
            core.desk.answer(false, item: other.id)
            await expectEqual(refused.value, .refused(InstallRefusal.notAllowed.text ?? ""))

            let cancelled = Task { await links.installFromGitHub() }
            let third = try await Self.installDialog(scope)
            third.type("example-owner/demo-module")
            await third.install()
            expectEqual(third.refusal, InstallRefusal.alreadyInstalled("demo").text)
            scope.dialogs.escape()
            await expectEqual(cancelled.value, .cancelled)
            expectEqual(links.installed().map(\.id), ["demo"])
        }
    }

    // The install dialog once it shows.
    private static func installDialog(_ scope: ModulesScope) async throws
        -> InstallModuleDialogModel
    {
        await waitUntil { scope.dialogs.isOpen }
        guard case .installModule(let model) = scope.dialogs.dialog else {
            throw DialogMissing()
        }
        return model
    }

    private struct DialogMissing: Error {}

    // A module's usage is the account values while they're fresh, as the Usage HUD reads them,
    // with each window's percent rounded.
    @Test func theUsageComesFromTheAccountWhileItsFresh() async throws {
        let poller = AccountPoller(
            runner: ShellLogin(), fetcher: AccountAnswer(), clock: ManualClock(), now: Date.init,
            log: Recorder<AccountUsageEvent>())
        try await withModules(moduleHost: Self.noHost, poller: poller) { scope in
            let links = scope.modules.links
            #expect(links.usage() == nil)
            poller.start()
            await poller.pollTask?.value
            let fetchedAt = try #require(poller.value?.fetchedAt)
            expectEqual(
                links.usage(),
                UsageSummary(
                    source: "account", updatedAt: fetchedAt,
                    fiveHour: UsageWindow(usedPercent: 10, resetsAt: 4_102_444_800_000),
                    sevenDay: UsageWindow(usedPercent: 95, resetsAt: 4_102_963_200_000)))
        }
    }
}
