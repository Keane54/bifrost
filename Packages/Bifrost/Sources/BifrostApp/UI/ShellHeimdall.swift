import BifrostHealth
import BifrostLayout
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
    static func permissionRows(_ module: DevModule, core: HeimdallCore?) -> [ModulePermissionRow] {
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
    static func jobsRow(_ module: DevModule, core: HeimdallCore?) -> ModuleJobsRow? {
        guard let core, module.manifest.permissions.contains(where: { $0.permission == .jobs })
        else { return nil }
        let policy = core.policy(module)
        return ModuleJobsRow(model: policy.model, cap: policy.cap, usedToday: policy.usedToday)
    }
}
