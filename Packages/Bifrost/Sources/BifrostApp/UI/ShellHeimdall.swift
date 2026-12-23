import AppKit
import BifrostFoundation
import BifrostHealth
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostSettings
import BifrostWindows
import CryptoKit
import Foundation
import Heimdall

// Heimdall's links to the rest of the app. Only a build with the module host has Heimdall's core,
// which the shell makes with the window and hands the module hub, so every run's calls go
// through it. The links hand a module only what Bifrost already shows, and the core checks the
// module's permission first and passes every answer but storage through the secret filter:
//
// - notify goes to the notifier while Settings has Notifications on (Shell.notifyModule).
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
// keychain. A URL at Bifrost's own scheme goes to the account (openURL), and the Slack group at
// the top of Settings > Modules shows and changes it through its links (slackLinks). The reader
// that reads channels for the modules comes with the account (slackParts).
//
// Module jobs run in this support folder's own folder in the per-user temporary folder. Its name
// is the support folder's name and a short hash of its full path, so Bifrost Dev and Bifrost
// never share one, and neither does a test home whose support folder has the same name, which
// would otherwise empty the real one's job folders at its start.

// The shell, for the links that are made before it exists. Shell.init sets it once it can.
@MainActor
final class ShellRef {
    weak var shell: Shell?
}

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

extension Shell {
    // The folder under the temporary folder that holds every support folder's job folders.
    static let jobsFolderName = "bifrost-module-jobs"

    static func jobsRoot(
        support: URL, temporary: URL, name: String = Shell.jobsFolderName
    ) -> URL {
        var path = support.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let key = SHA256.hash(data: Data(path.utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
        return temporary.appending(path: name, directoryHint: .isDirectory)
            .appending(path: "\(support.lastPathComponent)-\(key)", directoryHint: .isDirectory)
    }

    static func heimdallLinks(
        services: AppServices, layout: WindowLayoutModel, shell: ShellRef,
        opener: WorkspaceOpener, slack: SlackAccount?
    ) -> HeimdallLinks {
        HeimdallLinks(
            notificationsOn: { [weak services] in
                services?.settings?.settings.notifications ?? false
            },
            notify: { module, title, body in
                shell.shell?.notifyModule(module, title: title, body: body)
            },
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
                guard let runner = shell.shell?.runner else { return .failure(.claudeNotFound) }
                do throws(ActionRefusal) {
                    return .success(try await runner.startAndOpen(spec, launched: launched))
                } catch {
                    return .failure(error)
                }
            },
            claude: { [weak services] in services?.claudeRunner },
            secrets: { slack?.secrets() ?? [] },
            openHeimdall: { [weak layout] in layout?.apply(.open(.heimdall)) },
            closeHeimdall: { [weak layout] in layout?.apply(.close(.heimdall)) },
            openInBrowser: { await Self.openInBrowser($0, with: opener) },
            records: services.eventLog.writer)
    }

    // Slack's account, in a build with the host whose identity the start knows and whose module
    // parts can reach Slack.
    static func slackAccount(
        start: Start, services: AppServices, parts: ShellSlackParts?, opener: WorkspaceOpener,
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
    static func slackParts(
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

    // A URL macOS hands Bifrost at its own scheme, which only Slack's sign-in uses. The account
    // takes it only when it's the callback of the sign-in that's waiting, and then the window
    // comes forward so the user sees Slack connect.
    public func openURL(_ url: URL) -> Bool {
        guard let slackAccount, slackAccount.handle(url) else { return false }
        show()
        return true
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
            row: { Self.slackRow(account.state, disconnectFailed: account.disconnectFailed) },
            connect: { Task { await account.connect() } },
            cancel: { account.cancel() },
            disconnect: { Task { await account.disconnect() } },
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

    // Where the account stands, as the Slack group shows it. A sign-out, which a refresh Slack
    // turned down leaves behind, asks the user to connect again, and a Disconnect the keychain
    // stopped says so under the button, which stays so the user can try again.
    static func slackRow(_ state: SlackAccount.State, disconnectFailed: Bool = false) -> SlackRow {
        switch state {
        case .notConnected(let problem): .notConnected(problem: problem.map(Self.slackProblem))
        case .waiting: .waiting
        case .connected(let connection):
            .connected(
                workspace: connection.teamName,
                problem: disconnectFailed ? SlackRows.disconnectFailed : nil)
        case .needsConnect: .signedOut
        }
    }

    // Why the last Connect didn't work, as the group says it under its button.
    static func slackProblem(_ problem: SignInProblem) -> String {
        switch problem {
        case .denied: SlackRows.denied
        case .timedOut: SlackRows.timedOut
        case .offline: SlackRows.offline
        case .unexpectedScopes: SlackRows.tooMuchAccess
        case .keychain: SlackRows.keychain
        case .slack(let code): SlackRows.refused(code)
        }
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

    // The permissions of a module's row in Settings > Modules, in the order the approval lists
    // them, each switch on only while the grant counts right now. llm-jobs-auto only counts with
    // llm-jobs, so its switch is off and can't be changed while llm-jobs is off, as an Allow
    // there would still leave it off. slack-read and open-links say what they reach, and
    // slack-read has Choose channels… while it's on.
    static func permissionRows(_ module: ModuleEntry, core: HeimdallCore?)
        -> [ModulePermissionRow]
    {
        let manifest = module.manifest
        // With no core nothing's granted, as an empty record allows nothing.
        let record = core?.record(manifest.id) ?? ModuleRecord()
        let jobs = record.grants.has(.jobs, in: manifest)
        let taken = core?.taken(manifest.id)
        return manifest.permissions.map { asked in
            let on = record.grants.has(asked.permission, in: manifest)
            let unsaved = taken?.permissions.contains(asked.permission) == true
            return ModulePermissionRow(
                id: asked.permission.rawValue, title: asked.permission.title,
                reason: asked.reason, on: on, enabled: asked.permission != .jobsAuto || jobs,
                detail: permissionDetail(asked, record: record, manifest: manifest, core: core),
                action: asked.permission == .slackRead && on ? ModulesRows.chooseChannels : nil,
                optional: asked.optional,
                warning: unsaved ? unsavedWarning(taken?.state, on: on) : nil)
        }
    }

    private static func unsavedWarning(_ state: HeimdallStore.Taken.State?, on: Bool) -> String? {
        switch state {
        case nil, .saving: nil
        case .unsaved: ModulesRows.unsaved(on: on, afterRestart: false)
        case .untilQuit: ModulesRows.unsavedUntilQuit
        case .stuck: ModulesRows.unsaved(on: on, afterRestart: true)
        case .stuckUntilQuit: ModulesRows.unsaved(on: on, afterRestart: true, trying: false)
        }
    }

    // The line under a permission's reason. slack-read lists its channels in the connected
    // workspace, by name once the user has saved them in the picker this run, and by id otherwise,
    // as heimdall.json keeps only ids and names are never stored. With none there, it says so when
    // channels are kept for another workspace, or for when Slack's connected again. open-links
    // names the hosts whose links open straight away: those the user allowed while it's on, and
    // those an Allow would give while it's off.
    private static func permissionDetail(
        _ asked: PermissionRequest, record: ModuleRecord, manifest: ModuleManifest,
        core: HeimdallCore?
    ) -> String? {
        switch asked.permission {
        case .slackRead:
            slackDetail(record, channels: core?.channels(of: manifest.id) ?? [], core: core)
        case .openLinks: PermissionNotes.links(record.allowedHosts(in: manifest) ?? asked.hosts)
        case .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .jobsAuto, .discuss:
            nil
        }
    }

    private static func slackDetail(
        _ record: ModuleRecord, channels: [String], core: HeimdallCore?
    ) -> String {
        guard channels.isEmpty, record.keepsChannels, let core else {
            return ModulesRows.channels(channels.map { core?.channelName($0) ?? $0 })
        }
        return core.isSlackConnected ? ModulesRows.channelsElsewhere : ModulesRows.channelsWaiting
    }

    // The module jobs group of the row, only for a module that asks for them: the model and cap
    // its jobs run with and how many it's started today.
    static func jobsRow(_ module: ModuleEntry, core: HeimdallCore?) -> ModuleJobsRow? {
        guard let core, module.manifest.permissions.contains(where: { $0.permission == .jobs })
        else { return nil }
        let policy = core.policy(module)
        return ModuleJobsRow(model: policy.model, cap: policy.cap, usedToday: policy.usedToday)
    }

    // How a Load from folder… ended, as Settings shows it. A Load that Bifrost cancelled, as
    // Developer mode going off does, shows nothing, the same as a picker the user closed.
    static func moduleLoad(_ refusal: LoadRefusal?) -> ModuleLoad {
        switch refusal {
        case nil: .loaded
        case .cancelled?: .cancelled
        case let refusal?: .refused(refusal.text)
        }
    }

    // What a Reload says, or nil when it worked or Bifrost cancelled it, which says nothing.
    static func reloadText(_ refusal: LoadRefusal?) -> String? {
        refusal == .cancelled ? nil : refusal?.text
    }

    // MARK: Installed modules

    // How an install ended, as Settings shows it under its buttons. One Bifrost or the user
    // called off, which has no text, shows nothing, the same as a closed picker or dialog.
    static func installLoad(_ refusal: InstallRefusal?) -> ModuleLoad {
        guard let refusal else { return .loaded }
        return refusal.text.map(ModuleLoad.refused) ?? .cancelled
    }

    // The install dialog's line for each step of getting the release ready.
    nonisolated static func installStep(_ step: ReleaseStep) -> InstallStep {
        switch step {
        case .lookingForRelease: .lookingForRelease
        case .downloading: .downloading
        }
    }

    // The installed modules' rows in Settings > Modules, in the order they were installed. Each
    // reads the observed record, update states, problems and grants, so the section follows
    // every install, check, update, going back and Remove.
    static func installedRows(_ installed: InstalledModules?, hub: ModuleHub, home: String)
        -> [InstalledModuleRow]
    {
        guard let installed else { return [] }
        let core = hub.core
        let rows = zip(installed.modules, installed.entries).map { module, entry in
            let current = module.current.version.text
            return InstalledModuleRow(
                id: module.id, name: module.manifest.name, version: current,
                source: source(module.source, home: home), tier: module.manifest.tier.badge,
                problem: hub.problemText(of: module.id),
                update: installed.updates[module.id].flatMap { updateRow($0, current: current) },
                goBack: module.olderVersion?.version.text,
                permissions: permissionRows(entry, core: core), jobs: jobsRow(entry, core: core))
        }
        return rows + installed.held.map(heldRow)
    }

    // The row of an installed entry this build can't use, after the ones it can. It goes by its id
    // when the entry gives no name Bifrost would show.
    static func heldRow(_ held: HeldModule) -> InstalledModuleRow {
        InstalledModuleRow(
            id: held.id, name: held.name ?? held.id, version: held.version ?? "", source: "",
            tier: "", problem: ModulesRows.held, held: true)
    }

    // The same for a dev entry, with the folder it was loaded from when it names one.
    static func heldDevRow(_ held: HeldModule, home: String) -> DevModuleRow {
        let folder = held.folder.map {
            ModulesRows.shortFolder(withoutHiddenCharacters($0), home: home)
        }
        return DevModuleRow(
            id: held.id, name: held.name ?? held.id, folder: folder ?? "",
            problem: ModulesRows.held, tier: "", held: true)
    }

    // Where an installed module came from, as its row shows it: the repo's owner/name, or the
    // folder without any character that could change how the row reads and with the home as
    // "~".
    static func source(_ source: InstallSource, home: String) -> String {
        switch source {
        case .github(let repo): repo.path
        case .folder(let path): ModulesRows.shortFolder(withoutHiddenCharacters(path), home: home)
        }
    }

    // Where the module stands with its updates, as its row says it, with current the installed
    // version that a version asking for more leaves running. A refusal with no text, which only
    // a cancel has, says nothing.
    static func updateRow(_ state: UpdateState, current: String) -> UpdateRow? {
        switch state {
        case .checking: .checking
        case .upToDate: .upToDate
        case .available(let version): .available(version)
        case .needsAllow(let version, let count):
            .needsAllow(ModulesRows.needsAllow(version: version, count: count, current: current))
        case .refused(let refusal), .failed(let refusal): refusal.text.map(UpdateRow.problem)
        case .retry(let refusal, let offer):
            retryRow(refusal.text, offer: offer, current: current)
        }
    }

    // A failed update or check whose offer stays: Update to… or Review… with why it didn't go
    // ahead.
    private static func retryRow(_ problem: String?, offer: UpdateState, current: String)
        -> UpdateRow?
    {
        guard let problem else { return updateRow(offer, current: current) }
        switch offer {
        case .available(let version):
            return .retry(version: version, needsAllow: nil, problem: problem)
        case .needsAllow(let version, let count):
            let line = ModulesRows.needsAllow(version: version, count: count, current: current)
            return .retry(version: version, needsAllow: line, problem: problem)
        default:
            return .problem(problem)
        }
    }

    // One side bar button for each panel of each listed module, installed modules first and each
    // module's panels in its manifest's order, with the panel's icon, or the puzzle for one that
    // names none.
    static func sideBarPanels(_ modules: [ModuleEntry]) -> [SideBarModulePanel] {
        modules.flatMap { module in
            module.manifest.panels.map { panel in
                SideBarModulePanel(
                    panel: .module(id: module.id, panel: panel.id),
                    tip: SideBarModulePanel.tip(title: panel.title, module: module.manifest.name),
                    icon: panel.icon ?? IconName.puzzle.rawValue, dev: module.isDev)
            }
        }
    }

    // Install from GitHub…: the install dialog asks for the repo and gets its latest release
    // ready, and once it has, the dialog closes and the install asks in Heimdall's panel. It ends
    // cancelled when the dialog closes without a ready release, or when another dialog shows so
    // it can't open, and otherwise with the install's own outcome, so a refusal reaches the
    // Settings line under the buttons (R36).
    func installFromGitHub(_ installed: InstalledModules) async -> ModuleLoad {
        leaveSettings()
        let ready = ReadyRelease()
        return await withCheckedContinuation { finish in
            let opened = dialogs.openInstallModule(
                fetch: { input, step in
                    let result = await installed.prepareFromRelease(input) {
                        step(Self.installStep($0))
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
                        finish.resume(returning: Self.installLoad(refusal))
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

#if DEBUG
// How a test port's install ended, once it has: nil inside means it's in.
@MainActor
private final class TestInstallEnd {
    var refusal: InstallRefusal??
}

// The test port's ops for the screenshot copy, which only a test home takes
// (TestPortRequest.needsTestHome). They press what the user would press, so Heimdall's panel
// still asks and still waits for an item to settle before a press counts.
extension Shell {
    // Install from folder… with the folder in place of the picker. The install asks in
    // Heimdall's panel as usual, so this waits up to 10 s for that and answers nil once the
    // approval shows, or with why the install ended first. The install itself goes on until the
    // approval's answered.
    public func installTestModule(_ path: String) async -> String? {
        guard let installed, let desk = heimdall?.desk else {
            return "this build has no module host"
        }
        let end = TestInstallEnd()
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        Task { end.refusal = .some(await installed.installFromFolder(folder)) }
        for _ in 0..<100 {
            if let refusal = end.refusal {
                return refusal.map { $0.text ?? "the install was called off" }
            }
            if case .approval(let request)? = desk.current?.kind, request.kind == .install {
                return nil
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return "the install didn't ask in Heimdall's panel within 10 s"
    }

    // Allow, Save or Cancel in Heimdall's panel, through the panel as its buttons go, so a press
    // before the item has shown for the settle time does nothing and says so, and ticks in the
    // channel picker by name. nil once it's done, else why not.
    public func runHeimdallTest(_ action: TestHeimdallAction) -> String? {
        guard let panels = heimdall else { return "this build has no module host" }
        guard let item = panels.desk.current else { return "Heimdall's panel shows nothing" }
        switch (action, item.kind) {
        case (.allow, .approval): panels.answer(true, item: item.id)
        case (.save, .channels): panels.savePick(item: item.id)
        case (.cancel, .channels): panels.cancelPick(item: item.id)
        case (.cancel, .link), (.cancel, .linkRefused): panels.answerLink(false, item: item.id)
        case (.cancel, .discuss): panels.cancel(item: item.id)
        case (.tick(let names), .channels): return tickTestChannels(names, panels: panels)
        default: return "Heimdall's panel has no such button for what it shows"
        }
        guard panels.desk.current?.id != item.id else {
            return "Heimdall's panel didn't take it, as it hasn't shown long enough or can't yet"
        }
        return nil
    }

    // Ticks the channels with these names in the picker that shows, leaving any already ticked
    // as they are. A name the list doesn't have ticks nothing.
    private func tickTestChannels(_ names: [String], panels: HeimdallPanels) -> String? {
        guard let picker = panels.pickerForTest else { return "the picker's list hasn't loaded" }
        guard let ids = TestPortMessage.channelIDs(named: names, in: picker.channels) else {
            return "the picker doesn't list one of those channels"
        }
        for id in ids where !picker.ticked.contains(id) { panels.toggle(id, item: picker.item) }
        let ticked = panels.pickerForTest?.ticked ?? []
        return ids.allSatisfy(ticked.contains) ? nil : "the picker can't tick that many channels"
    }

    // Connect Slack or Disconnect, as the buttons in Settings > Modules do. Each waits on the
    // browser or Slack, so it runs in its own task and the state shows how it went.
    public func runSlackTest(_ action: TestSlackAction) -> String? {
        guard slackAccount != nil else { return "this build has no Slack account" }
        let links = Self.slackLinks(slackAccount)
        switch action {
        case .connect: links.connect()
        case .disconnect: links.disconnect()
        }
        return nil
    }

    // The fields a test home's state adds (TestPortMessage.testHomeFields), and none without a
    // test home.
    public func testHomeState(testHome: URL?) async -> [String: JSONValue] {
        guard testHome != nil else { return TestPortMessage.testHomeFields(nil) }
        var parts = TestHomeParts(
            windowNumber: window.window.windowNumber, hasHeimdall: heimdall != nil,
            shows: heimdall?.desk.current.map { Self.testPanelItem($0.kind) },
            channelsLoaded: heimdall?.channelsLoaded ?? false)
        if let slackAccount {
            parts.slack = Self.testSlackStatus(slackAccount.state)
            if let core = modules.core, let reader = core.slackService.parts?.reader {
                let channels = Set(modules.modules.flatMap { core.channels(of: $0.id) })
                for channel in channels {
                    parts.cached[channel] = await reader.cachedCount(channel)
                }
            }
        }
        return TestPortMessage.testHomeFields(parts)
    }

    private static func testPanelItem(_ kind: DeskItem.Kind) -> TestPanelItem {
        switch kind {
        case .approval: .approval
        case .channels: .channels
        case .link, .linkRefused: .link
        case .discuss: .discuss
        case .clearData: .clearData
        }
    }

    private static func testSlackStatus(_ state: SlackAccount.State) -> TestSlackStatus {
        switch state {
        case .notConnected: .notConnected
        case .waiting: .waiting
        case .connected: .connected
        case .needsConnect: .signedOut
        }
    }
}
#endif
