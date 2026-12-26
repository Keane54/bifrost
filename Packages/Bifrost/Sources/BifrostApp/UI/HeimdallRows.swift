// How the modules' state reads in Settings > Modules and on the side bar: Slack's account, each
// module with its permissions and jobs, how a Load, an install or an update went, and a button for
// each panel. It only turns what Heimdall has into rows, and keeps and changes nothing.
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSettings
import BifrostWindows
import Heimdall

@MainActor
enum HeimdallRows {
    // MARK: Slack

    // Where the account stands, as the Slack group shows it. A sign-out, which a refresh Slack
    // turned down leaves behind, asks the user to connect again, and a Disconnect the keychain
    // stopped says so under the button, which stays so the user can try again.
    static func slackRow(_ state: SlackAccount.State, disconnectFailed: Bool = false) -> SlackRow {
        switch state {
        case .notConnected(let problem): .notConnected(problem: problem.map(slackProblem))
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
        case .noRotation: SlackRows.noRotation
        case .slack(let code): SlackRows.refused(code)
        }
    }

    // MARK: Permissions and jobs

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

    // MARK: Dev modules

    // The rows of the modules loaded from a folder, with the ones this build can't use after them.
    // Each folder loses any character that could change how the row reads, then shows the home
    // as "~".
    static func devRows(_ hub: ModuleHub, home: String) -> [DevModuleRow] {
        let rows = hub.lists.dev.map { module in
            let id = module.id
            return DevModuleRow(
                id: id, name: module.manifest.name,
                folder: ModulesRows.shortFolder(
                    withoutHiddenCharacters(module.folder), home: home),
                problem: hub.problemText(of: id), tier: module.manifest.tier.badge,
                permissions: permissionRows(module, core: hub.core),
                jobs: jobsRow(module, core: hub.core), sampleData: module.sampleData)
        }
        return rows + hub.lists.heldDev.map { heldDevRow($0, home: home) }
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
        let rows = zip(installed.modules, hub.lists.installedEntries).map { module, entry in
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
}
