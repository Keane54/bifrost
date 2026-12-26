import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

// An approval for the user to answer in Heimdall's panel: every permission the module's manifest
// asks for, with new holding the ones the user hasn't answered yet, which a Reload or a switch
// turned back on in Settings marks. The panel picks its intro by kind, and shows where the module
// came from under its heading (ModuleEntry.source). jobs is what the module's jobs run with when
// it asks for llm-jobs, which the panel shows on that permission, so an Allow covers the cap and
// model as well. slackConnected says whether Slack is connected when the Allow gives slack-read
// to a module with no channels chosen, so the panel says what comes after it, and is nil
// otherwise, as no channel picker follows then. An install and an update carry
// the version they'd put in, and an update the version it replaces and the release's notes,
// already cleaned and cut. name is what the new manifest calls the module, and an update's
// fromName is what the user installed it as, which differs when the release renames it.
package struct ApprovalRequest: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        // A Load, or a Reload whose folder now holds another id, which is a new module.
        case load
        // A Reload of the same module that asks for more.
        case reload
        // A permission the user turned back on in Settings.
        case switchedOn
        // An install from a folder or a GitHub release.
        case install
        // An update of an installed module to a newer version.
        case update
        // The start of a module on a Bifrost that knows a permission it asked for before and the
        // one that allowed it didn't.
        case newPermissions
        // The start of a module Bifrost has no saved answer for, such as the first one on a
        // version that no longer trusts what an older one saved.
        case askAgain

        // Whether it's asked as a module starts, which is Bifrost's own doing rather than the
        // answer to anything the user pressed.
        var isAtStart: Bool { self == .newPermissions || self == .askAgain }
    }

    package let module: String
    package let name: String
    package let source: String
    package let tier: ModuleTier
    package let permissions: [PermissionRequest]
    package let new: Set<ModulePermission>
    package let kind: Kind
    package var jobs: JobTerms? = nil
    package var version: String? = nil
    package var fromVersion: String? = nil
    package var notes: String? = nil
    package var slackConnected: Bool? = nil
    package var fromName: String? = nil
    // The optional permissions the user has turned off, whose switches start off, so an Allow on
    // its own never turns one back on.
    package var refused: Set<ModulePermission> = []

    // The permissions with a switch: every optional one, except in the approval of a switch in
    // Settings, which is about that one permission.
    package var switches: Set<ModulePermission> {
        guard kind != .switchedOn else { return [] }
        return Set(permissions.filter(\.optional).map(\.permission))
    }

    // The switches that show off when off holds the ones the user has left off. llm-jobs-auto only
    // starts jobs, so it goes off with llm-jobs.
    package func shownOff(_ off: Set<ModulePermission>) -> Set<ModulePermission> {
        var shown = off.intersection(switches)
        if shown.contains(.jobs), switches.contains(.jobsAuto) { shown.insert(.jobsAuto) }
        return shown
    }

    // What an Allow with those switches off comes to.
    package func choice(off: Set<ModulePermission>) -> PermissionChoice {
        let shown = shownOff(off)
        return PermissionChoice(
            declined: shown.subtracting(refused),
            restored: refused.intersection(switches).subtracting(shown))
    }

    // An install always shows, so the user sees the module's name, version and source before
    // anything of it runs, and so does every update (user decisions, 2026-12-07). Otherwise a
    // module that asks for nothing, or a Reload or switch that adds nothing, never needs the
    // user's answer (user decision, 2026-12-01).
    var asksForSomething: Bool {
        switch kind {
        case .install, .update: true
        case .load: !permissions.isEmpty
        case .reload, .switchedOn, .newPermissions, .askAgain:
            !permissions.isEmpty && !new.isEmpty
        }
    }
}

// What an update's approval shows besides the new version: the version it replaces, the
// release's notes and the name the module was installed as, so the heading names the module the
// user knows even when the release renames it.
package struct UpdateInfo: Sendable, Equatable {
    package let from: String
    package let notes: String
    package let fromName: String?

    package init(from: String, notes: String, fromName: String? = nil) {
        self.from = from
        self.notes = notes
        self.fromName = fromName
    }
}

// A module's Discuss request as Heimdall's panel shows it, with the module it came from and where
// that module came from, which the panel shows under the heading as an approval does.
package struct DiscussAsk: Sendable, Equatable {
    package let module: String
    package let moduleName: String
    package let source: String
    package let request: DiscussRequest
}

// The channel picker for a module's slack-read, which only Heimdall puts up: after an Allow that
// gives slack-read to a module with no channels chosen, and from Choose channels… in Settings,
// never at a module's ask. It doesn't say what the module reads now, as that goes by the workspace
// and comes with its list (ChannelChoices). ownApp says Slack's connected through the user's own
// app, which Slack doesn't hold to one channel a minute.
package struct ChannelPick: Sendable, Equatable {
    package let module: String
    package let moduleName: String
    package let source: String
    package let ownApp: Bool

    package init(module: String, moduleName: String, source: String, ownApp: Bool) {
        self.module = module
        self.moduleName = moduleName
        self.source = source
        self.ownApp = ownApp
    }
}

// What a Save in the picker hands back: the channels ticked, and the workspace whose list they were
// ticked in, by its team's id, as Slack can be connected to another by the time it's saved.
package struct PickedChannels: Sendable, Equatable {
    package let workspace: String
    package let channels: [String]

    package init(workspace: String, channels: [String]) {
        self.workspace = workspace
        self.channels = channels
    }
}

// The user's press of a module's SourceLink to a host it can't open straight away, as Heimdall's
// panel asks about it: the module and where it came from, which the panel shows under the
// heading, and the whole link.
package struct LinkAsk: Sendable, Equatable {
    package let module: String
    package let moduleName: String
    package let source: String
    package let url: URL

    package init(module: String, moduleName: String, source: String, url: URL) {
        self.module = module
        self.moduleName = moduleName
        self.source = source
        self.url = url
    }
}

// Heimdall's offer to clear what a module has stored, which only Heimdall puts up, after the user
// turned the module's permission off or disconnected Slack while it had stored something. It
// names the module and where it came from, as the panel shows under the heading, and the
// permission it lost.
package struct ClearDataAsk: Sendable, Equatable {
    package let module: String
    package let moduleName: String
    package let source: String
    package let permission: ModulePermission

    package init(
        module: String, moduleName: String, source: String, permission: ModulePermission
    ) {
        self.module = module
        self.moduleName = moduleName
        self.source = source
        self.permission = permission
    }
}

// The one thing Heimdall's panel shows. The view hands id back with each click, so a click that
// lands after its item has gone does nothing, even when the next item looks the same. A link is
// the confirm of a SourceLink press, linkRefused says a link wasn't opened, as it looked like it
// held a secret, and clearData is the offer to clear a module's stored data.
package struct DeskItem: Sendable, Equatable, Identifiable {
    package enum Kind: Sendable, Equatable {
        case approval(ApprovalRequest)
        case discuss(DiscussAsk)
        case channels(ChannelPick)
        case link(LinkAsk)
        case linkRefused(moduleName: String)
        case clearData(ClearDataAsk)
    }

    // The items drop takes off the desk by module. Approvals never go that way, as they're
    // questions for the user, and nor does a refused link's notice, which holds nothing of the
    // module's but its name.
    package enum Droppable: Sendable, Equatable {
        case discuss, channels, link, clearData
    }

    package let id: Int
    package let kind: Kind
}

// How an approval ended: the user's Allow with what they made of the switches, their Don't allow,
// which closing Heimdall's panel counts as, or cancelled when Bifrost took it off the desk without
// their answer, as Developer mode going off does.
enum ApprovalOutcome: Sendable, Equatable {
    case allowed(PermissionChoice)
    case denied, cancelled
}

// How a press of Start session went. A refused folder, or a start refused before the session
// launched, leaves the request open so the user can pick another folder or try again. A start
// refused after the launch closes it, as the session may still come up. noPrompt is a prompt with
// nothing in it, and nothingOpen means the request the user pressed on isn't showing.
package enum DiscussStart: Sendable, Equatable {
    case started(String)
    case folderRefused
    case refused(ActionRefusal)
    case noPrompt
    case nothingOpen
}

// Holds what Heimdall's panel shows, one item at a time. Approvals, channel pickers and offers to
// clear a module's data queue and each one answers the code that asked, and a module's Discuss
// request, a link confirm and a refused link's notice only come when nothing else shows or waits.
// The panel opens when the first item arrives, comes to the front again when the user's press adds
// one behind it or is refused because of it, and closes once the last one's gone, and current
// moves on before close is called, so the panelClosed that comes back finds nothing to answer.
//
// A Discuss session gets only what the user gave it: their prompt and the folder they picked.
// The module's title and cards never go with it, and it starts with the default model, no
// permission mode and no worktree (user decision, 2026-12-01).
@MainActor
@Observable
package final class HeimdallDesk {
    package private(set) var current: DeskItem?

    // Everything on the desk, the one that shows first.
    @ObservationIgnored private var items: [DeskItem] = []
    // The code waiting on each approval.
    @ObservationIgnored private var askers: [Int: CheckedContinuation<ApprovalOutcome, Never>] =
        [:]
    // The code waiting on each channel picker.
    @ObservationIgnored
    private var pickers: [Int: CheckedContinuation<PickedChannels?, Never>] = [:]
    // The code waiting on each offer to clear a module's data.
    @ObservationIgnored private var clearers: [Int: CheckedContinuation<Bool, Never>] = [:]
    // What runs when the user presses Open link in each link confirm.
    @ObservationIgnored private var linkOpens: [Int: @MainActor (LinkAsk) -> Void] = [:]
    @ObservationIgnored private var nextID = 0
    // When each module's last request was cancelled, on the timeline, and how long it waits
    // from then.
    @ObservationIgnored private var cancelled: [String: (at: Duration, wait: Duration)] = [:]
    // How many of each module's requests in a row the user has cancelled since they last started
    // a session from one, which doubles its wait each time.
    @ObservationIgnored private var cancels: [String: Int] = [:]
    // The Discuss start under way, from the folder check to the end of the start, and whether
    // its session has launched yet.
    @ObservationIgnored private var starting: Task<DiscussStart, Never>?
    @ObservationIgnored private var startLaunched = false

    private let limits: CallLimits
    private let timeline: Timeline
    private let roots: @MainActor () -> [URL]
    private let startSession:
        @MainActor (NewSessionSpec, _ launched: @escaping @MainActor (String) -> Void) async
            -> Result<String, ActionRefusal>
    private let recordSession: @MainActor (String) -> Void
    private let open: @MainActor () -> Void
    private let close: @MainActor () -> Void
    private let refusesFolder: @Sendable (URL, [URL]) async -> Bool

    // roots gives the folders Discuss refuses: those that hold module data and every module's
    // own. startSession starts a session and gives its id, and calls launched with the session's
    // short id the moment it launches, before it waits for the session to show, and
    // recordSession keeps that short id so no module ever lists the session, even one whose start
    // then fails. open and close show and hide Heimdall's panel.
    package convenience init(
        limits: CallLimits, clock: any Clock<Duration>, roots: @escaping @MainActor () -> [URL],
        startSession: @escaping @MainActor (
            NewSessionSpec, _ launched: @escaping @MainActor (String) -> Void
        ) async -> Result<String, ActionRefusal>,
        recordSession: @escaping @MainActor (String) -> Void,
        open: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void
    ) {
        self.init(
            limits: limits, clock: clock, roots: roots, startSession: startSession,
            recordSession: recordSession, open: open, close: close,
            refusesFolder: { await DiscussFolders.refuses($0, roots: $1) })
    }

    // The same, with a folder check a test can hold. It's internal, so nothing outside Heimdall
    // can swap the check that keeps a session out of module data.
    init(
        limits: CallLimits, clock: any Clock<Duration>, roots: @escaping @MainActor () -> [URL],
        startSession: @escaping @MainActor (
            NewSessionSpec, _ launched: @escaping @MainActor (String) -> Void
        ) async -> Result<String, ActionRefusal>,
        recordSession: @escaping @MainActor (String) -> Void,
        open: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void,
        refusesFolder: @escaping @Sendable (URL, [URL]) async -> Bool
    ) {
        self.limits = limits
        timeline = Timeline(clock)
        self.roots = roots
        self.startSession = startSession
        self.recordSession = recordSession
        self.open = open
        self.close = close
        self.refusesFolder = refusesFolder
    }

    // How many items the desk holds, the one that shows included.
    var held: Int { items.count }

    // MARK: Approvals

    // Shows the approval, or queues it behind what shows, and gives true only for the user's
    // Allow.
    package func ask(_ approval: ApprovalRequest) async -> Bool {
        if case .allowed = await outcome(of: approval) { true } else { false }
    }

    // The same, telling the user's Don't allow apart from an approval Bifrost cancelled. One with
    // nothing to ask is allowed at once without showing, and a cancel of the asking task cancels
    // it and takes it off the desk. pressed is whether the user's press asked for it, which a
    // start's ask never is.
    func outcome(of approval: ApprovalRequest, pressed: Bool = true) async -> ApprovalOutcome {
        guard approval.asksForSomething else { return .allowed(PermissionChoice()) }
        guard !Task.isCancelled else { return .cancelled }
        nextID += 1
        let id = nextID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (asker: CheckedContinuation<ApprovalOutcome, Never>) in
                askers[id] = asker
                add(
                    DeskItem(id: id, kind: .approval(approval)),
                    pressed: pressed && !approval.kind.isAtStart)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.settle(id, .cancelled) }
        }
    }

    // Answers the approval the user clicked on, if it's still the one that shows, with what they
    // made of its switches.
    package func answer(
        _ allow: Bool, choice: PermissionChoice = PermissionChoice(), item: DeskItem.ID
    ) {
        guard let current, current.id == item, case .approval = current.kind else { return }
        settle(item, allow ? .allowed(choice) : .denied)
    }

    // True while the module's start still asks, showing or queued.
    func asksAtStart(_ module: String) -> Bool {
        items.contains { item in
            guard case .approval(let approval) = item.kind else { return false }
            return approval.module == module && approval.kind.isAtStart
        }
    }

    // Cancels what the module's start asked, showing or queued, as a Reload or an update is about
    // to ask about a newer version of it.
    func dropStartAsk(of module: String) {
        for item in items {
            guard case .approval(let approval) = item.kind, approval.module == module,
                approval.kind.isAtStart
            else { continue }
            settle(item.id, .cancelled)
        }
    }

    // MARK: Channel pickers

    // Shows the module's channel picker, or queues it behind what shows, as an approval does, and
    // gives the channels the user saved and their workspace, or nil for their Cancel, a close of
    // the panel or a picker Bifrost took off the desk. A cancel of the asking task takes it off the
    // desk too.
    package func pick(_ pick: ChannelPick) async -> PickedChannels? {
        guard !Task.isCancelled else { return nil }
        nextID += 1
        let id = nextID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (picker: CheckedContinuation<PickedChannels?, Never>) in
                pickers[id] = picker
                add(DeskItem(id: id, kind: .channels(pick)), pressed: true)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endPick(id, nil) }
        }
    }

    // Save with the channels ticked, or Cancel with nil, in the picker the user clicked in, if
    // it's still the one that shows.
    package func answerPick(_ picked: PickedChannels?, item: DeskItem.ID) {
        guard let current, current.id == item, case .channels = current.kind else { return }
        endPick(item, picked)
    }

    // MARK: Clear offers

    // Offers to clear the module's stored data, or queues the offer behind what shows, as an
    // approval does, and gives true only for the user's Clear data. Keep, a close of the panel,
    // an offer Bifrost took off the desk and a cancel of the asking task all give false, so
    // nothing's cleared without the user's click.
    package func offerClear(_ ask: ClearDataAsk) async -> Bool {
        guard !Task.isCancelled else { return false }
        nextID += 1
        let id = nextID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (clearer: CheckedContinuation<Bool, Never>) in
                clearers[id] = clearer
                add(DeskItem(id: id, kind: .clearData(ask)))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endClear(id, false) }
        }
    }

    // Clear data with true, or Keep with false, in the offer the user clicked in, if it's still
    // the one that shows.
    package func answerClear(_ clear: Bool, item: DeskItem.ID) {
        guard let current, current.id == item, case .clearData = current.kind else { return }
        endClear(item, clear)
    }

    // MARK: Links

    // Shows the confirm for the user's press of a module's SourceLink, but only while nothing
    // else shows or waits and no Discuss start is under way, as a DiscussButton's press does, so
    // a press can't queue a confirm behind anything. open runs with the ask if the user presses
    // Open link while it still shows. False when the desk was busy, and then what shows comes to
    // the front.
    package func confirmLink(_ ask: LinkAsk, open: @escaping @MainActor (LinkAsk) -> Void) -> Bool {
        guard items.isEmpty, starting == nil else {
            showAgain()
            return false
        }
        nextID += 1
        linkOpens[nextID] = open
        add(DeskItem(id: nextID, kind: .link(ask)))
        return true
    }

    // Says the module's link wasn't opened, as it looked like it held a secret, while nothing
    // else shows or waits. False when the desk was busy, and then what shows comes to the front.
    package func refuseLink(moduleName: String) -> Bool {
        guard items.isEmpty, starting == nil else {
            showAgain()
            return false
        }
        nextID += 1
        add(DeskItem(id: nextID, kind: .linkRefused(moduleName: moduleName)))
        return true
    }

    // Open link with true, or Cancel with false, in the link confirm the user clicked in, if it's
    // still the one that shows, and OK, whichever is passed, in the notice of a refused link.
    // Only Open link opens anything, and the confirm has gone by then.
    package func answerLink(_ open: Bool, item: DeskItem.ID) {
        guard let current, current.id == item else { return }
        switch current.kind {
        case .link(let ask):
            let opens = linkOpens[item]
            remove(item)
            if open { opens?(ask) }
        case .linkRefused:
            remove(item)
        case .approval, .discuss, .channels, .clearData:
            return
        }
    }

    // MARK: Discuss

    // Shows a module's Discuss request, and answers at once so the module's call gets null
    // straight away. It's refused while anything shows or waits or a start is still under way,
    // and for a while after the module's last request was cancelled: discussCooldown, doubled
    // for each cancel in a row before it, up to discussCooldownMost, so a module can't keep
    // putting the same request back in front of the user. The cooldown is there to stop a
    // module asking again, so a request the user pressed a DiscussButton for skips it, but a
    // busy desk still refuses it and brings what shows to the front.
    package func discuss(_ ask: DiscussAsk, pressed: Bool = false) -> Result<Void, CallRefusal> {
        guard items.isEmpty, starting == nil else {
            if pressed { showAgain() }
            return .failure(.discussOpen)
        }
        let now = timeline.now()
        cancelled = cancelled.filter { now - $0.value.at < $0.value.wait }
        guard pressed || cancelled[ask.module] == nil else { return .failure(.discussTooSoon) }
        nextID += 1
        add(DeskItem(id: nextID, kind: .discuss(ask)))
        return .success(())
    }

    // Starts the session for the Discuss request the user pressed on, if it still shows, in the
    // folder they picked, with their cleaned prompt and a name from the module's name and that
    // prompt. The folder check reads the folder the session gets, after the session check has
    // trimmed it. The start runs in a task of its own, so a caller that goes away can't stop it.
    // A cancel or a drop during the folder check starts nothing, and after it the start goes on
    // whatever happens to the request, and the session's recorded the moment it launches.
    package func startDiscuss(prompt: String, folder: URL, item: DeskItem.ID) async
        -> DiscussStart
    {
        guard let current, current.id == item, case .discuss(let ask) = current.kind,
            starting == nil
        else { return .nothingOpen }
        guard let prompt = DiscussRules.prompt(prompt) else { return .noPrompt }
        let spec: NewSessionSpec
        switch NewSessionSpec.check(
            cwd: folder.path(percentEncoded: false),
            name: DiscussRules.sessionName(module: ask.moduleName, prompt: prompt),
            model: .standard, permissionMode: nil, prompt: prompt, worktree: false)
        {
        case .success(let checked): spec = checked
        case .failure(let refusal): return .refused(refusal)
        }
        let cwd = URL(filePath: spec.cwd, directoryHint: .isDirectory)
        let rootFolders = roots()
        let start = Task { () -> DiscussStart in
            defer { starting = nil }
            if await refusesFolder(cwd, rootFolders) { return .folderRefused }
            guard items.first?.id == item else { return .nothingOpen }
            startLaunched = false
            let result = await startSession(spec) { self.launched($0) }
            // The user started a session from the module's request, so its next cancel waits
            // discussCooldown again.
            if startLaunched || (try? result.get()) != nil { cancels[ask.module] = nil }
            switch result {
            case .success(let session):
                remove(item)
                return .started(session)
            case .failure(let refusal):
                // A start that's launched may still bring the session up, so the request goes
                // rather than inviting a second start. startGaveNoId means claude --bg ended well
                // but its id couldn't be read, so a session may be up there too.
                if startLaunched || refusal == .startGaveNoId { remove(item) }
                return .refused(refusal)
            }
        }
        starting = start
        return await start.value
    }

    // Returns once no Discuss start is under way, so any session Discuss launched has been
    // recorded. A module's session list waits on this before it reads the sessions, so it never
    // sees one in the gap between its launch and its record.
    package func waitForStart() async {
        while let start = starting { _ = await start.value }
    }

    // Closes the Discuss request the user cancelled, if it still shows, and its module has to
    // wait before it can ask again.
    package func cancelDiscuss(item: DeskItem.ID) {
        guard let current, current.id == item, case .discuss(let ask) = current.kind else {
            return
        }
        noteCancel(of: ask.module)
        remove(item)
    }

    // Takes the module's Discuss request, channel picker, link confirm and offer to clear its data
    // off the desk, or only the one named, as when its discuss, slack-read or open-links
    // permission is turned off or slack-read comes back on, and all of them as Bifrost forgets
    // it. That isn't the user's cancel, so the module doesn't have to wait, a picker taken off
    // gives nil, a link confirm opens nothing and an offer clears nothing. Its approvals stay, as
    // they're questions for the user rather than its own asks.
    package func drop(module: String, only: DeskItem.Droppable? = nil) {
        let takes = { (kind: DeskItem.Droppable) in only == nil || only == kind }
        for item in items {
            switch item.kind {
            case .approval, .linkRefused:
                break
            case .discuss(let ask):
                if ask.module == module, takes(.discuss) { remove(item.id) }
            case .channels(let pick):
                if pick.module == module, takes(.channels) { endPick(item.id, nil) }
            case .link(let ask):
                if ask.module == module, takes(.link) { remove(item.id) }
            case .clearData(let ask):
                if ask.module == module, takes(.clearData) { endClear(item.id, false) }
            }
        }
    }

    // Cancels the module's Reload, update, switch and start approvals, showing or queued, as
    // Bifrost forgets the module, so their askers hear No. A Load's or an install's approval
    // stays, as it's for a module that isn't listed yet, and the Load or the install checks the
    // list again once it's answered.
    package func refuseChanges(of module: String) {
        for item in items {
            guard case .approval(let approval) = item.kind, approval.module == module,
                approval.kind != .load, approval.kind != .install
            else { continue }
            settle(item.id, .cancelled)
        }
    }

    // Cancels the approvals and takes off the Discuss requests, channel pickers, link confirms and
    // offers to clear data that Developer mode going off ends, showing or queued, so their askers
    // hear No, nil or Keep: every Load's, as no module can load while it's off and a Load's id
    // isn't listed until it's allowed, and the Reload, switch and start approvals, Discuss
    // requests, pickers, link confirms and clear offers of the dev modules named. A refused link's
    // notice stays until the user's OK. None of it is the user's answer, so no module has to wait
    // after it and a Reload doesn't say its permissions were denied. An install's or an update's
    // approval stays, and so does anything of an installed module, as installed modules run
    // whatever Developer mode is (user decision, 2026-12-07).
    package func clear(modules: Set<String>) {
        for item in items {
            switch item.kind {
            case .approval(let approval):
                switch approval.kind {
                case .load: settle(item.id, .cancelled)
                case .reload, .switchedOn, .newPermissions, .askAgain:
                    if modules.contains(approval.module) { settle(item.id, .cancelled) }
                case .install, .update: break
                }
            case .discuss(let ask):
                if modules.contains(ask.module) { remove(item.id) }
            case .channels(let pick):
                if modules.contains(pick.module) { endPick(item.id, nil) }
            case .link(let ask):
                if modules.contains(ask.module) { remove(item.id) }
            case .linkRefused:
                break
            case .clearData(let ask):
                if modules.contains(ask.module) { endClear(item.id, false) }
            }
        }
    }

    // MARK: The panel

    // The user closed Heimdall's panel: every approval, showing or queued, is answered No, every
    // channel picker and link confirm is cancelled and so is a Discuss request, every offer to
    // clear data keeps the data, and a refused link's notice goes. What a module's start asked
    // that never got to show is cancelled instead, as No there is remembered and the user hasn't
    // seen it, so the module's next start asks. The panel's already gone, so close isn't called.
    package func panelClosed() {
        let (gone, showing) = (items, current?.id)
        items = []
        current = nil
        linkOpens = [:]
        for item in gone {
            switch item.kind {
            case .approval(let approval):
                let unseen = approval.kind.isAtStart && item.id != showing
                askers.removeValue(forKey: item.id)?
                    .resume(returning: unseen ? .cancelled : .denied)
            case .discuss(let ask): noteCancel(of: ask.module)
            case .channels: pickers.removeValue(forKey: item.id)?.resume(returning: nil)
            case .clearData: clearers.removeValue(forKey: item.id)?.resume(returning: false)
            case .link, .linkRefused: break
            }
        }
    }

    // The module's request was cancelled: it waits discussCooldown from now, doubled for each
    // cancel in a row before this one, up to discussCooldownMost.
    private func noteCancel(of module: String) {
        let before = cancels[module, default: 0]
        cancels[module] = before + 1
        var wait = limits.discussCooldown
        for _ in 0..<min(before, 32) where wait < limits.discussCooldownMost { wait *= 2 }
        cancelled[module] = (at: timeline.now(), wait: min(wait, limits.discussCooldownMost))
    }

    // A Discuss session is recorded the moment it launches, whatever happens to its start after.
    private func launched(_ shortID: String) {
        startLaunched = true
        recordSession(shortID)
    }

    // An item the user's press asked for, or one a module or a start did.
    private func add(_ item: DeskItem, pressed: Bool = false) {
        if pressed { showAgain() }
        items.append(item)
        show()
    }

    // The user pressed something while the panel shows another item, perhaps in the side bar or
    // under another panel, so it comes to the front for them to see why nothing else came up.
    private func showAgain() {
        if current != nil { open() }
    }

    private func settle(_ id: Int, _ outcome: ApprovalOutcome) {
        guard let asker = askers.removeValue(forKey: id) else { return }
        remove(id)
        asker.resume(returning: outcome)
    }

    private func endPick(_ id: Int, _ picked: PickedChannels?) {
        guard let picker = pickers.removeValue(forKey: id) else { return }
        remove(id)
        picker.resume(returning: picked)
    }

    private func endClear(_ id: Int, _ clear: Bool) {
        guard let clearer = clearers.removeValue(forKey: id) else { return }
        remove(id)
        clearer.resume(returning: clear)
    }

    private func remove(_ id: Int) {
        linkOpens[id] = nil
        items.removeAll { $0.id == id }
        show()
    }

    // Shows the first item, opening the panel for the first one and closing it once the last
    // has gone.
    private func show() {
        let was = current
        current = items.first
        if was == nil && current != nil { open() }
        if was != nil && current == nil { close() }
    }
}
