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
// - serviceStatus is each service as the Service status monitor last saw it.
// - a Discuss start goes through the action runner, so its chat opens as a New session's does,
//   and it's refused until the services have found claude.
// - module jobs run with the services' claude, and Bifrost has no secrets of its own for the
//   filter to look for yet.
// - Heimdall's panel opens and closes in the layout.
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
// the code host that installs, updates and checks read GitHub through, and the watcher of the
// dev modules' folders. A test hands in its own, so it never reaches GitHub, and can tell
// whether a build made either at all.
package struct ShellModuleParts {
    package var codeHost: @MainActor (AppServices) -> any CodeHost
    package var watcher: @MainActor () -> any FolderWatching

    package init(
        codeHost: @escaping @MainActor (AppServices) -> any CodeHost,
        watcher: @escaping @MainActor () -> any FolderWatching
    ) {
        self.codeHost = codeHost
        self.watcher = watcher
    }

    // GitHub over plain HTTPS first, then through the user's gh for a private repo, and an
    // FSEvents watcher. gh is read at each call, as the services only know it once they've found
    // claude, which is after the shell has made the code host (R13). Until then its login reads
    // as missing, so a private repo's refusal says to sign in.
    static var system: ShellModuleParts {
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
            }, watcher: { FolderWatcher() })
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

    static func jobsRoot(support: URL, temporary: URL) -> URL {
        var path = support.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let key = SHA256.hash(data: Data(path.utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
        return temporary.appending(path: jobsFolderName, directoryHint: .isDirectory)
            .appending(path: "\(support.lastPathComponent)-\(key)", directoryHint: .isDirectory)
    }

    static func heimdallLinks(
        services: AppServices, layout: WindowLayoutModel, shell: ShellRef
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
                serviceSummaries(services?.serviceStatus?.services ?? [])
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
            secrets: { [] },
            openHeimdall: { [weak layout] in layout?.apply(.open(.heimdall)) },
            closeHeimdall: { [weak layout] in layout?.apply(.close(.heimdall)) })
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
    // there would still leave it off.
    static func permissionRows(_ module: ModuleEntry, core: HeimdallCore?)
        -> [ModulePermissionRow]
    {
        let manifest = module.manifest
        let grants = core?.record(manifest.id).grants
        let jobs = grants?.has(.jobs, in: manifest) ?? false
        return manifest.permissions.map { asked in
            ModulePermissionRow(
                id: asked.permission.rawValue, title: asked.permission.title,
                reason: asked.reason, on: grants?.has(asked.permission, in: manifest) ?? false,
                enabled: asked.permission != .jobsAuto || jobs)
        }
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
        return zip(installed.modules, installed.entries).map { module, entry in
            let current = module.current.version.text
            return InstalledModuleRow(
                id: module.id, name: module.manifest.name, version: current,
                source: source(module.source, home: home), tier: module.manifest.tier.badge,
                problem: hub.problem(of: module.id)?.text,
                update: installed.updates[module.id].flatMap { updateRow($0, current: current) },
                goBack: module.olderVersion?.version.text,
                permissions: permissionRows(entry, core: core), jobs: jobsRow(entry, core: core))
        }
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
