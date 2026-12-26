import AppKit
import BifrostFoundation
import BifrostHealth
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Foundation
import Heimdall

// The modules in the window: Heimdall's module hub with the panels of the modules, the installed
// modules, Heimdall's core and its own panel, and Slack's account. The shell makes them with the
// window, so a saved layout's module panel gets its body at the start.
//
// The hub runs modules only in a build with the module host (Start.moduleHost: Bifrost Dev's built
// one, or the Release app's bundled one): installed modules whatever Developer mode is, and a
// module loaded from a folder only while Developer mode is on, which the shell hands it on each
// change of the settings, and which it hears is off if the services stop before the settings open.
// The files of all of them are locked before the shell is made (Start.holdingModules), and a copy
// of Bifrost that doesn't get the lock starts as a build with no host does. Only a build with the
// host gets the core, Heimdall's own panel, where the user allows what a module asks for and starts
// the sessions it suggests, the installed modules with their installer and its code host, a watcher
// that reloads a dev module when its files change, and Slack's account. A build with no host makes
// none of these and never makes the Modules folder.
//
// Settings > Modules reaches all of it through settingsLinks(). Load from folder… and Install
// from folder… ask for the folder with the system's picker on the window, Install from GitHub…
// opens the install dialog, and an install's refusal comes back to the line under the buttons.
//
// The core hands the hub's runs what their calls ask for, and gets that through its links. They
// hand a module only what Bifrost already shows, and the core checks the module's permission first
// and passes every answer but storage through the secret filter:
//
// - notify goes to the notifier while Settings has Notifications on (notify).
// - sessions are the session list's rows, each with its short id, as the core leaves out the
//   sessions Discuss started by either id.
// - usage is the account poller's values while they're fresh, else the session usage, the same
//   choice the Usage HUD and the usage notification make (UsageSource.pick).
// - serviceStatus is each service from a check of the last minute (ServiceStatusMonitor.fresh).
// - a Discuss start goes through the action runner, so its chat opens as a New session's does,
//   and it's refused until the services have found claude.
// - module jobs run with the services' claude, and the secret filter looks for Slack's tokens
//   while the account holds them.
// - Heimdall's panel opens and closes in the layout, and a link opens in the default browser.
//
// Slack's account comes with the core, in a build whose identity the start knows. Its keychain
// item is named after the bundle id, plus the test home's own suffix in a test home
// (SecretService), so a test copy never touches the real item. The Release app keeps it in the
// data protection keychain with a logged fallback, and Bifrost Dev, signed ad hoc, in the login
// keychain. A URL at Bifrost's own scheme goes to the account (Shell.openURL), and the Slack group
// at the top of Settings > Modules shows and changes it through its links (slackLinks). The reader
// that reads channels for the modules comes with the account (slackParts).

// What a build with the module host makes for installed modules and for reloading dev modules:
// the code host that installs, updates and checks read GitHub through, the watcher of the dev
// modules' folders, and Slack's keychain item and way to Slack. A test hands in its own, so it
// never reaches GitHub, and can tell whether a build made either at all. A test that hands in no
// Slack parts gets no Slack account, so it can't touch the keychain or Slack either.
package struct ShellModuleParts {
    package var codeHost: @MainActor (AppServices) -> any CodeHost
    package var watcher: @MainActor () -> any FolderWatching
    package var slack: ShellSlackParts?

    package init(
        codeHost: @escaping @MainActor (AppServices) -> any CodeHost,
        watcher: @escaping @MainActor () -> any FolderWatching, slack: ShellSlackParts? = nil
    ) {
        self.codeHost = codeHost
        self.watcher = watcher
        self.slack = slack
    }

    // GitHub over plain HTTPS first, then through the user's gh for a private repo, and an
    // FSEvents watcher. gh is read at each call, as the services only know it once they've found
    // claude, which is after the shell has made the code host (R13). Until then its login reads
    // as missing, so a private repo's refusal says to sign in. These are the app's own parts, with
    // Slack's real keychain, so check_forbidden.py's app-parts rule keeps the name out of every
    // test, and the shell's public init, which hands them in, out of the tests too.
    static var forTheApp: ShellModuleParts {
        ShellModuleParts(
            codeHost: { services in
                let limits = InstallLimits.standard
                let support = services.supportFolder
                let cli = GitHubCLI(
                    gh: { @MainActor [weak services] in services?.gh(in: support) },
                    limits: limits)
                return GitHubReleases(
                    web: GitHubWeb(get: GuardedGet(), limits: limits), cli: cli,
                    login: { await cli.login() })
            }, watcher: { FolderWatcher() }, slack: .forTheApp)
    }
}

// Slack's keychain item for a service and a build, and the way to Slack.
package struct ShellSlackParts {
    package var store:
        @MainActor (
            _ service: String, _ variant: AppVariant, _ log: @escaping @Sendable (String) -> Void
        ) -> any SecretStore
    package var web: @MainActor () -> any SlackWeb

    package init(
        store: @escaping @MainActor (
            String, AppVariant, @escaping @Sendable (String) -> Void
        ) -> any SecretStore,
        web: @escaping @MainActor () -> any SlackWeb
    ) {
        self.store = store
        self.web = web
    }

    // The real keychain, the data protection one with a logged fallback in the Release app, and
    // Slack over HTTPS. Only the app's own parts use them (the app-parts rule).
    static var forTheApp: ShellSlackParts {
        ShellSlackParts(
            store: { service, variant, log in
                SystemKeychain(
                    service: service, dataProtection: variant == .release,
                    fallback: variant == .release, log: log)
            }, web: { SlackHTTP(get: GuardedGet()) })
    }
}

// The release one install dialog's last good fetch got ready, which only that dialog's done
// installs. Each dialog has its own, so a fetch a closed dialog called off can't finish into a
// later dialog's install, and nothing is kept once the dialog has closed.
@MainActor
private final class ReadyRelease {
    var prepared: PreparedInstall?
    var closed = false
}

// What the modules reach in the window: how a panel looks, the window itself, the action runner
// once the services have found claude, Settings, the folder picker and the dialogs. The shell gives
// them, and as the modules come before the window does, each is read when it's needed.
@MainActor
struct ShellModulesWindow {
    let style: @MainActor () -> PanelStyle
    let window: @MainActor () -> NSWindow?
    // Shows the window, also from the Dock, as a click on a notification does.
    let show: @MainActor () -> Void
    let runner: @MainActor () -> ActionRunner?
    let openSettings: @MainActor (SettingsTarget) -> Void
    // Brings the main window up for a dialog that Settings asked for.
    let leaveSettings: @MainActor () -> Void
    // Asks for a folder with a message and the text of its button, or nil when the user cancels.
    let pickFolder: @MainActor (_ message: String, _ button: String) async -> URL?
    let dialogs: DialogHost
}

// The modules of the window, with everything only they need. The shell makes one with the window
// and holds it for as long as it lives.
@MainActor
final class ShellModules {
    // The installed modules and the ones loaded from a folder in Developer mode.
    let hub: ModuleHub
    // The bodies of the module panels.
    let panels: ModulePanels
    // The installed modules' record, installs, updates and checks, only in a build with the host.
    let installed: InstalledModules?
    // Heimdall's own panel, only in a build with the host, and what its core reaches in the app.
    let heimdall: HeimdallPanels?
    let links: HeimdallLinks
    // Slack's account, only in a build with the module host.
    let slackAccount: SlackAccount?
    private let services: AppServices
    private let layout: WindowLayoutModel
    private let window: ShellModulesWindow
    // The home's path, which a row shows as "~".
    private let home: String
    private let hostProblem: String?
    // Held from before the shell opens the modules' files, and never let go by the app, whose shell
    // lives until the process ends, so it outlives the last save of a quit. Nothing reads it, but
    // the lock goes with the last reference to it, so this has to stay.
    private let lock: FileLock?
    // The task that hands the log lines of the module hosts to the Event log.
    private var logFollow: Task<Void, Never>?

    var core: HeimdallCore? { hub.core }

    init(
        start: Shell.Start, services: AppServices, layout: WindowLayoutModel,
        parts: ShellModuleParts, opener: WorkspaceOpener, window: ShellModulesWindow
    ) {
        self.services = services
        self.layout = layout
        self.window = window
        // The hub's frame clock follows the display of the window, which comes after the parts.
        // Its log lines go through one stream, so they reach the Event log in order and a flood
        // keeps only the newest.
        let (moduleLines, moduleLog) = AsyncStream.makeStream(
            of: String.self, bufferingPolicy: .bufferingNewest(256))
        // Heimdall's core and its stores exist only in a build with the host. Its log lines,
        // module jobs' included, go to the Event log with the hosts' lines.
        let slackAccount = Self.slackAccount(
            start: start, services: services, parts: parts.slack, opener: opener,
            log: { moduleLog.yield($0) })
        self.slackAccount = slackAccount
        // A notification's click needs the hub, which comes after the core that notifies.
        weak var made: ShellModules?
        let links = Self.heimdallLinks(
            services: services, layout: layout, opener: opener, slack: slackAccount,
            runner: window.runner, notify: { made?.notify($0, title: $1, body: $2) })
        self.links = links
        hostProblem = start.moduleHostProblem?.text
        lock = start.modulesLock
        let slackParts = Self.slackParts(
            slackAccount, parts: parts.slack, services: services,
            log: { moduleLog.yield($0) })
        // Health hears of anything the modules' stores couldn't save.
        let storeLog = services.storeLog
        let core = start.moduleHost.map { _ in
            HeimdallCore(
                supportFolder: services.supportFolder,
                jobsRoot: JobsRoot.folder(
                    support: services.supportFolder, temporary: start.temporaryFolder),
                links: links, slack: slackParts, clock: services.clock,
                storeLog: storeLog,
                log: { moduleLog.yield($0) })
        }
        // The installed modules, with their installer and its code host, and the watcher of the
        // dev modules' folders come with the core, so a build with no host makes none of them.
        let installed = core.map { core in
            InstalledModules(
                support: services.supportFolder,
                installer: ModuleInstaller(
                    host: parts.codeHost(services), limits: .standard,
                    moduleLimits: .standard),
                core: core, limits: .standard, clock: services.clock, storeLog: storeLog,
                log: { moduleLog.yield($0) })
        }
        self.installed = installed
        let hub = ModuleHub(
            config: ModuleHubConfig(
                hostPath: start.moduleHost, hostProblem: start.moduleHostProblem?.text,
                storeFolder: services.supportFolder,
                health: { [health = services.health] in health.record($0) },
                storeLog: storeLog),
            developerMode: { [weak services] in
                services?.settings?.settings.developerMode ?? false
            },
            open: { [layout] in layout.apply(.open($0)) },
            close: { [layout] in layout.apply(.close($0)) }, clock: services.clock,
            ticker: DisplayLinkTicker(window: window.window), log: { moduleLog.yield($0) },
            core: core, installed: installed, watcher: core.map { _ in parts.watcher() })
        self.hub = hub
        panels = ModulePanels(hub: hub, style: window.style)
        // A Discuss request's folder comes from the same picker as the New session dialog's. The
        // channel picker reads Slack through the core, and its Open Settings shows Settings >
        // Modules, where Slack connects.
        let home = services.home.path(percentEncoded: false)
        self.home = home
        heimdall = core.map { core in
            HeimdallPanels(
                desk: core.desk, style: window.style,
                chooseFolder: {
                    await DialogHost.chooseFolder(window.window(), nil).map {
                        URL(filePath: $0, directoryHint: .isDirectory)
                    }
                }, home: home,
                channels: ChannelPickerLinks(
                    connected: { [weak core] in core?.isSlackConnected ?? false },
                    channels: { [weak core] module in
                        await core?.channelChoices(for: module) ?? .failure(.notConnected)
                    },
                    openSettings: {
                        // The picker needs Slack, which is a row of its own.
                        window.openSettings(SettingsTarget(.modules(.slack)))
                    }))
        }
        let events = services.eventLog
        logFollow = Task {
            for await line in moduleLines { events.line(line, from: .modules) }
        }
        made = self
    }

    isolated deinit {
        logFollow?.cancel()
    }

    // Kills every module host, ends every module job and stops the update checks, with nothing
    // to wait for. Only a quit or a close of the shell does it, as nothing starts again after.
    func stop() {
        hub.stopAll()
        installed?.stopAll()
    }

    // MARK: What the core reaches

    // A module's notification goes straight to the notifier while Settings has Notifications on,
    // and shows also while the window has the focus, as the usage notification does. A click
    // shows the window and opens the module's first panel if it's still loaded, and a refusal
    // gives the Event log its one line.
    private func notify(_ id: String, title: String, body: String) {
        guard services.settings?.settings.notifications == true else { return }
        services.notifier.show(
            AlertNote(title: title, body: body, source: .module(id: id)),
            onClick: { [weak self] _ in self?.notificationClicked(id) },
            onFailed: { [weak self] in self?.services.notificationRefused() })
    }

    private func notificationClicked(_ id: String) {
        window.show()
        guard let panel = hub.entry(id)?.manifest.panels.first else { return }
        layout.apply(.open(.module(id: id, panel: panel.id)))
    }

    private static func heimdallLinks(
        services: AppServices, layout: WindowLayoutModel, opener: WorkspaceOpener,
        slack: SlackAccount?, runner: @escaping @MainActor () -> ActionRunner?,
        notify: @escaping @MainActor @Sendable (String, String, String) -> Void
    ) -> HeimdallLinks {
        HeimdallLinks(
            notificationsOn: { [weak services] in
                services?.settings?.settings.notifications ?? false
            },
            notify: notify,
            sessions: { [weak services] in sessionSummaries(services?.sessions.rows ?? []) },
            usage: { [weak services] in
                guard let services else { return nil }
                return usage(
                    session: services.registry?.usage, account: services.poller?.value,
                    now: services.now().millisecondsSince1970)
            },
            serviceStatus: { [weak services] in
                serviceSummaries(await services?.serviceStatus?.fresh() ?? [])
            },
            startSession: { spec, launched in
                guard let runner = runner() else { return .failure(.claudeNotFound) }
                do throws(ActionRefusal) {
                    return .success(try await runner.starter.startAndOpen(spec, launched: launched))
                } catch {
                    return .failure(error)
                }
            },
            claude: { [weak services] in services?.claudeRunner },
            claudeSearch: { [weak services] in await services?.claudeSearch() },
            secrets: { slack?.secrets() ?? [] },
            openHeimdall: { [weak layout] in layout?.apply(.open(.heimdall)) },
            closeHeimdall: { [weak layout] in layout?.apply(.close(.heimdall)) },
            openInBrowser: { await Self.openInBrowser($0, with: opener) },
            records: services.eventLog.writer)
    }

    // Slack's account, in a build with the host whose identity the start knows and whose module
    // parts can reach Slack.
    private static func slackAccount(
        start: Shell.Start, services: AppServices, parts: ShellSlackParts?, opener: WorkspaceOpener,
        log: @escaping @Sendable (String) -> Void
    ) -> SlackAccount? {
        guard start.moduleHost != nil, let identity = start.identity, let parts else { return nil }
        let service = SecretService.name(
            bundleID: identity.bundleID, testHome: start.testHome ? services.home : nil)
        return SlackAccount(
            variant: identity.variant, support: services.supportFolder,
            store: parts.store(service, identity.variant, log), web: parts.web(),
            openInBrowser: { url in
                do throws(ActionRefusal) {
                    try await opener.openInBrowser(url)
                    return Self.signInOpened(nil)
                } catch {
                    return Self.signInOpened(error)
                }
            }, clock: services.clock, now: services.now, log: log,
            records: services.eventLog.writer)
    }

    // Slack's parts for Heimdall's core: the account, and a reader that reads with its tokens on
    // a way to Slack of its own. The core's Slack service has the reader drop every message it
    // holds at a Disconnect or a sign-out, before Settings hears Slack has gone.
    private static func slackParts(
        _ account: SlackAccount?, parts: ShellSlackParts?, services: AppServices,
        log: @escaping @Sendable (String) -> Void
    ) -> SlackParts? {
        guard let account, let parts else { return nil }
        let reader = SlackReader(
            tokens: account, web: parts.web(), clock: services.clock, now: services.now, log: log,
            records: services.eventLog.writer)
        return SlackParts(account: account, reader: reader)
    }

    // Whether the sign-in's page went to the browser, from how the open ended. Only an open macOS
    // turned down ends the sign-in. One that ran past the opener's time limit, as a browser that's
    // slow to start does, may still bring Slack's page up, so the sign-in keeps waiting its usual
    // 10 minutes for the callback.
    static func signInOpened(_ refusal: ActionRefusal?) -> Bool {
        guard let refusal else { return true }
        return refusal == .openFailed(WorkspaceOpener.tooSlow)
    }

    private static func openInBrowser(_ url: URL, with opener: WorkspaceOpener) async -> Bool {
        do {
            try await opener.openInBrowser(url)
            return true
        } catch {
            return false
        }
    }

    // The links of the Slack group in Settings > Modules. The row reads the account's observed
    // state, so the group follows each sign-in, Cancel, sign-out and Disconnect. Connect waits on
    // the browser and Disconnect on Slack, so each runs in its own task and the group hears how it
    // went from the state. The own app's client ID reads the account's observed app, and a change
    // of app is waited for, as the group keeps its buttons off until it's done. With no account,
    // which only a test that leaves Slack out has, the buttons do nothing and there's no own app.
    static func slackLinks(_ account: SlackAccount?) -> SlackLinks {
        guard let account else { return .none }
        return SlackLinks(
            row: {
                HeimdallRows.slackRow(account.state, disconnectFailed: account.disconnectFailed)
            },
            connect: { Task { await account.connect() } },
            cancel: { account.cancel() },
            disconnect: { Task { await account.disconnect() } },
            isDisconnecting: { account.disconnecting },
            ownClientID: { account.app.isOwn ? account.app.clientID : nil },
            setOwnClientID: { await Self.useApp($0, on: account) },
            isBifrostsApp: { SlackApp.own($0) == .bifrost }, redirect: account.redirect)
    }

    // The user's own Slack app with the client ID, or Bifrost's app for nil. An ID that isn't two
    // numbers with a dot between them changes nothing and says why.
    static func useApp(_ clientID: String?, on account: SlackAccount) async -> String? {
        guard let clientID else {
            await account.useApp(.bifrost)
            return nil
        }
        guard let app = SlackApp.own(clientID) else { return SlackRows.notAClientID }
        await account.useApp(app)
        return nil
    }

    // The rows as sessions.list reads them. The short id has to come along, or the sessions
    // Discuss started would show while they wait for their rows' full ids.
    static func sessionSummaries(_ rows: [SessionRow]) -> [SessionSummary] {
        rows.map { row in
            SessionSummary(
                id: row.sessionId, shortId: row.shortId?.text, name: row.name, state: row.state,
                folder: row.cwd, branch: row.branch, lastActivity: row.lastActivity)
        }
    }

    // The usage as usage.get reads it: the account values while they're fresh, else the session
    // usage, with each window's percent rounded as the HUD rounds it. A window whose percent
    // isn't a number is left out, as Bifrost doesn't know it.
    static func usage(session: UsageSnapshot?, account: AccountUsage?, now: Int) -> UsageSummary? {
        switch UsageSource.pick(session, now: now, account) {
        case .account(let account)?:
            UsageSummary(
                source: "account", updatedAt: account.fetchedAt,
                fiveHour: usageWindow(account.limits.fiveHour),
                sevenDay: usageWindow(account.limits.sevenDay))
        case .session(let snapshot)?:
            UsageSummary(
                source: "session", updatedAt: snapshot.updatedAt,
                fiveHour: usageWindow(snapshot.limits.fiveHour),
                sevenDay: usageWindow(snapshot.limits.sevenDay))
        case nil:
            nil
        }
    }

    private static func usageWindow(_ window: RateWindow?) -> UsageWindow? {
        guard let window, window.usedPercent.isFinite else { return nil }
        let percent = Int(min(100, max(0, window.usedPercent)).rounded())
        return UsageWindow(usedPercent: percent, resetsAt: window.resetsAt)
    }

    // Each service as serviceStatus.get reads it, with its times in whole milliseconds.
    static func serviceSummaries(_ services: [ServiceStatus]) -> [ServiceSummary] {
        services.map { service in
            ServiceSummary(
                id: service.id.rawValue, name: service.id.name, level: service.level.rawValue,
                since: service.since?.millisecondsSince1970,
                checkedAt: service.checkedAt?.millisecondsSince1970,
                incidents: service.incidents.map { incident in
                    IncidentSummary(
                        name: incident.name, impact: incident.impact.rawValue,
                        status: incident.status,
                        startedAt: incident.startedAt?.millisecondsSince1970)
                })
        }
    }

    // MARK: Settings > Modules

    // The links of Settings > Modules to the module hub, the installed modules and Heimdall's
    // core. The rows read the hub's observed list and problems, the installed modules' observed
    // record and update states and the core's observed records, so the section follows each
    // load, install, check, update, going back and removal and each grant, model, cap and job,
    // the cap for all modules and the day's count of every module's jobs among them.
    // Each folder loses any character that could change how the row reads, then shows the home
    // as "~". A switch turned off takes the permission away at once, and one turned on asks in
    // Heimdall's panel first, so it only shows On once the user has allowed it there. Choose
    // channels… puts the module's channel picker up in Heimdall's panel. Open and Remove go
    // through the hub for either kind of module. With no host there are no installed modules,
    // and the installed links do nothing.
    func settingsLinks() -> ModulesLinks {
        let (hub, installed, core) = (hub, installed, hub.core)
        let (home, hostProblem) = (home, hostProblem)
        let pickFolder = window.pickFolder
        return ModulesLinks(
            available: { hub.isAvailable }, hostProblem: { hostProblem },
            rows: { HeimdallRows.devRows(hub, home: home) },
            load: {
                let folder = await pickFolder(
                    ModulesRows.pickerMessage, ModulesRows.pickerButton)
                guard let folder else { return .cancelled }
                return HeimdallRows.moduleLoad(await hub.dev.load(folder: folder))
            },
            open: { hub.openPanels(of: $0) },
            reload: { HeimdallRows.reloadText(await hub.dev.reload($0)) },
            remove: { hub.remove($0) }, checkFolders: { await hub.dev.checkFolders() },
            setPermission: { id, permission, on in
                guard let permission = ModulePermission(rawValue: permission) else { return }
                core?.setPermission(permission, on: on, module: id)
            },
            setModel: { core?.setModel($1, module: $0) },
            setDailyCap: { core?.setDailyCap($1, module: $0) },
            setDailyCapInAll: { core?.setDailyCapInAll($0) },
            jobsInAll: { core?.jobsInAll() ?? (used: 0, cap: CallLimits.standard.dailyCapInAll) },
            capInAllUnsaved: { core?.capInAllUnsaved() ?? false },
            canSave: { core?.canSave ?? true },
            installed: { HeimdallRows.installedRows(installed, hub: hub, home: home) },
            installFromFolder: {
                guard let installed else { return .cancelled }
                let folder = await pickFolder(
                    ModulesRows.installPickerMessage, ModulesRows.installPickerButton)
                guard let folder else { return .cancelled }
                return HeimdallRows.installLoad(await installed.installFromFolder(folder))
            },
            installFromGitHub: { [weak self] in
                guard let self, let installed else { return .cancelled }
                return await installFromGitHub(installed)
            },
            update: { await installed?.update($0)?.text },
            goBack: { await installed?.goBack($0)?.text },
            checkForUpdates: { await installed?.checkForUpdates() },
            setSampleData: { hub.dev.setSampleData($1, for: $0) },
            chooseChannels: { _ = core?.chooseChannels(for: $0) },
            slack: Self.slackLinks(slackAccount))
    }

    // Install from GitHub…: the install dialog asks for the repo and gets its latest release
    // ready, and once it has, the dialog closes and the install asks in Heimdall's panel. It ends
    // cancelled when the dialog closes without a ready release, or when another dialog shows so
    // it can't open, and otherwise with the install's own outcome, so a refusal reaches the
    // Settings line under the buttons (R36).
    private func installFromGitHub(_ installed: InstalledModules) async -> ModuleLoad {
        window.leaveSettings()
        let ready = ReadyRelease()
        return await withCheckedContinuation { finish in
            let opened = window.dialogs.openInstallModule(
                fetch: { input, step in
                    let result = await installed.prepareFromRelease(input) {
                        step(HeimdallRows.installStep($0))
                    }
                    switch result {
                    case .success(let prepared):
                        if !ready.closed { ready.prepared = prepared }
                        return nil
                    case .failure(let refusal):
                        if !ready.closed { ready.prepared = nil }
                        // Only a cancelled fetch has no text, and the dialog that called it off
                        // has closed, so the line never shows.
                        return refusal.text ?? ""
                    }
                },
                done: {
                    ready.closed = true
                    guard let prepared = ready.prepared else {
                        finish.resume(returning: .cancelled)
                        return
                    }
                    ready.prepared = nil
                    Task {
                        let refusal = await installed.install(prepared)
                        finish.resume(returning: HeimdallRows.installLoad(refusal))
                    }
                },
                cancelled: {
                    ready.closed = true
                    ready.prepared = nil
                    finish.resume(returning: .cancelled)
                })
            if !opened { finish.resume(returning: .cancelled) }
        }
    }
}
