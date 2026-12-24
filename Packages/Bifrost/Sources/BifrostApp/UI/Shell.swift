import AppKit
import BifrostChat
import BifrostDailyUpdate
import BifrostDictation
import BifrostFoundation
import BifrostHealth
import BifrostKeyboard
import BifrostLayout
import BifrostLive
import BifrostLook
import BifrostReviews
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Heimdall

// The main window of the app and the parts that it joins: the window and its display modes, the
// canvas and the side bar, the panel bodies (the chat terminals, the Overview panels, the Overview
// Settings panels, the Event log, the Usage HUD, the Show Info panels, the
// Watchlist, the Reviews panel, the Service status panel, the Daily update (DailyUpdateHost),
// Performance (PerformanceParts), the module panels (ModulePanels) and the text of a later build
// for each other panel), the release notes dialog (ReleaseNotesHost), the window key filter and
// the key commands, the box alerts, the session input and the two UI stores.
//
// The start (docs/behaviour/shell.md, "The start order"): the delegate opens the two UI stores
// after the one-time import of the Electron data, then makes the shell, then starts the services.
// The shell:
// 1. Makes the chat terminals at once. They get the PTY manager and the session input when the
//    services find claude (attach(ptys:input:)), before the first rows.
// 2. Makes the canvas with the private backdrop blur (user decision), and the window. The window
//    gives the canvas its size, so the layout has its bounds before the start layout.
// 3. Gives each change of the layout model to the canvas, then to the chats, then to the UI store
//    (a drag holds the saves). This starts before the start layout, so a start layout that is not
//    the layout of the file (the default layout, or a load that dropped a bad frame) saves 500 ms
//    after the start.
// 4. Applies the start layout: current of ui-state.json, else the default layout (overview:1 and
//    the Selected Item).
// 5. Shows the window.
//
// The dialogs: the shell makes the dialog host of the window and gives its layer to the canvas.
// Settings has one of its own, over its window.
//
// The session actions: at the first change of the session list after the services found claude,
// the shell makes the action runner (ActionRunner) on the session commands, the session input, the
// registry, the chats (for the Take control loader), the dialogs, the installed apps and the opens
// of NSWorkspace. The keys, the side bar, the Overviews and the Watchlist (the double-click and the
// row menu of the shared OverviewModel), the clicks of the box notifications and the Selected Item
// panel then run their actions through it. Until then, their actions do nothing, and the Selected
// Item panel is empty. Show Info has the app actions of the runner (AppActions, with the installed
// apps), so its Copy session ID and its open of the PR use the same opens and the same clipboard.
// The runner reads the settings of the store at each read, so the states follow each change of the
// settings. The installed apps come from InstalledAppList, which follows the Terminal app setting
// from the open of the settings store. At the start of the runner, the files that an earlier run
// left in the run folder of Open in terminal go (TerminalLauncher.removeOldFiles).
//
// Settings (ShellSettings): when the settings store of the services opens (step 1 of their start),
// the shell makes its model with the live model and its links to the window and the services
// (settingsLinks()), and its window. An open that came before that waits for it. Then the shell
// makes the Setup dialog, which opens in the dialog layer at the first start (SetupDialog). With
// a test home, the dialog opens by itself only when the env asks for it (opensAtStart).
//
// Live details and the skills (docs/behaviour/live.md, Live details in Settings): the shell makes
// the live model (LiveModel) with the window, before the side bar, which gets the warning dot of
// the Settings button from it at its init. When the services found claude, the model gets the
// two controls and the version check of Claude Code for the minimum of Bifrost
// (AppServices.liveSources). With no claude, it gets no controls and the bundled skills folder,
// so Skills in Settings still lists the skills, and Try again looks for claude
// (AppServices.findClaudeAgain). The notice about the version of Claude Code at the top of
// Settings > General follows the version of the model. The window that becomes the key window
// lets a warning read again (LiveModel.windowFocused), and the quit stops the model.
//
// The rows: the shell observes the session list of the services (AppServices.sessions). At each
// change of the rows or of loaded, it syncs the chats. Each part of the shell reads the rows from
// that one list. The chats, the session input and the Overviews read it at each check, so they
// keep no copy.
//
// The alerts: the shell gives the rows of the list to the alert service from the first active
// poll, so the first rows only record the boxes. The service reads the alert settings and the
// focus of the window: a closed window has no focus, and a headless window counts as focused.
// The notifications go through the one notifier of the services, and a test home records each
// notification and plays no sound. A click on a notification shows the window, and then the
// shell selects the row and runs Open through the action runner (RunPlan.notifiedOpenStep). The
// open waits for the row while the session list has not loaded or the runner is not there, and
// it stops when the loaded list does not have the row. A newer click replaces a wait. The shell
// tells the service each show and each close of the window, so a click while the window is closed
// opens the session when the window shows. A refused notification gives one line in the Event log.
//
// The usage notification of the services shows also while the window has the focus. A click on
// it shows the window and opens the Usage HUD. A show of the window asks the poller for a poll
// when the Usage HUD shows in a frame, as the HUD does at its own show.
//
// Reviews (ShellReviews.swift): the Reviews panel reads the Reviews part of the services through
// its links: the snapshot of the settings and the watcher, the commands of the watcher and the
// session of a PR. The shell gives it the open of a chat through the action runner and Open
// Settings. The notifications of Reviews read the focus of the window as the box alerts do, a
// click on one shows the window and opens the Reviews panel, and a refused one gives a line in the
// Event log. The Reviews button of the side bar shows its dot while the watcher needs the user.
//
// The panels of phase 4e read the services through closures that read observed values: the
// Event log reads its model, the names of the rows and the Live details notice of the live model
// (its hint shows while the notice is not on), the Usage HUD the session usage and the account
// poller, Show Info the PR lookup after the start made it, and the Watchlist the registry for a
// move.
//
// The window delegate gives the key state of the window: the background moves only in the key
// window, and a drag of a frame turns the cursor rects on again when the window stops being the key
// window. One task follows the reduced motion setting of macOS. The chats and the session input use
// the clock of the services.
//
// A window close and a quit only detach: each chat sends SIGHUP to its attach child, and the
// sessions continue. A closed window has no chats. A reopen makes them again.
//
// Modules: the shell makes Heimdall's module hub with the window, so a saved layout's module panel
// gets its body at the start. The hub runs modules only in a build with the module host
// (Start.moduleHost: Bifrost Dev's built one, or the Release app's bundled one): installed modules
// whatever Developer mode is, and a module loaded from a folder only while Developer mode is on,
// which apply(_:) hands it on each change of the settings, and which it hears is off if the
// services stop before the settings open.
// The files of all of them are locked before the shell is made (Start.holdingModules), and a copy
// of Bifrost that doesn't get the lock starts as a build with no host does.
// A build with the host also gets Heimdall's core, which answers the modules' calls through
// the shell's links (ShellHeimdall.swift), Heimdall's own panel, where the user allows what a
// module asks for and starts the sessions it suggests, the installed modules with their installer
// and its code host, a watcher that reloads a dev module when its files change
// (ShellModuleParts), and Slack's account, which takes the sign-in links macOS hands the app
// (openURL). A build with no host makes none of these and never makes the Modules folder. The
// installed modules start checking for updates once the window shows.
//
// Settings > Modules reaches the hub through its links (moduleLinks()). Load from folder… and
// Install from folder… ask for the folder with the system's picker on the window, Install from
// GitHub… opens the install dialog, and an install's refusal comes back to the line under the
// buttons. The side bar has a button for each module panel from the hub's list, the hub hears
// which panel has the focus (the focused frame's active panel, or the front tab in Fixed) and
// whether the window is key, and the hosts' log lines reach the Event log in order. A quit stops
// the update checks with the modules, and detach() kills every host and ends every module job,
// so closing the shell never leaves a module process behind.
//
// Dictation: the chats share the dictation service of the services. The dictation key is the key of
// the settings (Off gives none). Each chat that listens gives its voice level to the canvas, which
// shows the green look on its frame. A window close and a quit stop each dictation and then the
// service at once, so the microphone closes.
//
// The Fixed layout (docs/specs/2026-11-20-fixed-layout.md): the shell makes its model at the start,
// so it follows the selection all along, and makes its view the first time the window enters
// Fixed, from Settings > General > Layout or at a start with Fixed saved in ui-state.json. While
// Fixed owns the window the canvas is suspended and hidden, the layout model asks Fixed about each
// action first, the dialogs sit over the columns and the chats follow the picked session, so the
// panel layout underneath comes back exactly as it was.

// The updater of the app (Sparkle), as the shell and Updates in Settings see it. The app target
// makes the updater before the shell, so it gives the version, the observed state of the updater
// and the closure that starts a check to Shell.init. The default has no updater: its state is off.
@MainActor
public struct UpdaterHooks {
    // The version of the app (CFBundleShortVersionString), or nil.
    let version: String?
    // What the updater does now. The app target changes it at the events of the updater.
    let state: UpdaterState
    // Start a check for updates. The updater shows its result.
    let check: @MainActor () -> Void

    public init(version: String?, state: UpdaterState, check: @escaping @MainActor () -> Void) {
        self.version = version
        self.state = state
        self.check = check
    }

    // No updater: Check now is off.
    public static let none = UpdaterHooks(version: nil, state: UpdaterState(), check: {})
}

@MainActor
public final class Shell {
    // The values of the start that the shell uses.
    public struct Start: Sendable {
        let title: String
        let testHome: Bool
        let headless: Bool
        let debugBuild: Bool
        // The env of the app. With a test home, it can ask for the Setup dialog at the start
        // (SetupDialog.opensAtStart).
        let environment: [String: String]
        // The module host that runs the modules, or nil in a build with none it can run
        // (ModuleHostPath) and in a copy that didn't get the modules' lock.
        private(set) var moduleHost: String?
        // Why there's no host, which Settings > Modules shows in place of the section. Nil keeps
        // the section's later text.
        private(set) var moduleHostProblem: HostProblem?
        // The lock on the modules' files, which the shell keeps for as long as it lives.
        private(set) var modulesLock: FileLock?
        // The per-user temporary folder, which holds the module job folders, so they're outside
        // any git work tree and their path has no user name in it.
        let temporaryFolder: URL
        // The app's identity, which names Slack's keychain item and redirect, or nil in a test
        // that doesn't give one, which then gets no Slack account.
        let identity: AppIdentity?

        public init(
            title: String, testHome: Bool, headless: Bool, debugBuild: Bool,
            environment: [String: String] = [:], moduleHost: String? = nil,
            moduleHostProblem: HostProblem? = nil, temporaryFolder: URL,
            identity: AppIdentity? = nil
        ) {
            self.title = title
            self.testHome = testHome
            self.headless = headless
            self.debugBuild = debugBuild
            self.environment = environment
            self.moduleHost = moduleHost
            self.moduleHostProblem = moduleHostProblem
            self.temporaryFolder = temporaryFolder
            self.identity = identity
        }

        // This start with the lock on the modules' files in the services' support folder, or with
        // no host and the reason when it can't have it, so the shell opens none of them. A build
        // with no host takes no lock, as it never makes the Modules folder. A lock another copy
        // holds is waited for, for 4 s at most (ModulesLock). That's before the window shows, as
        // the shell makes the hub, the core and every panel's body from this start, and a shell
        // that began without them would have to open the files and swap all of those as it runs.
        @MainActor
        public func holdingModules(for services: AppServices) async -> Start {
            guard moduleHost != nil else { return self }
            var start = self
            do throws(FileLock.Failure) {
                start.modulesLock = try await ModulesLock.take(
                    in: services.supportFolder, clock: services.clock)
            } catch {
                start.moduleHost = nil
                start.moduleHostProblem = HostProblem(error)
            }
            return start
        }
    }

    public let window: ShellWindow
    public let layout: WindowLayoutModel
    let canvas: CanvasView
    let sideBar: SideBarModel
    let selection: SelectionModel
    public let chats: ChatTerminals
    let filter: WindowKeyFilter

    let services: AppServices
    // The updater of the app, for Updates in Settings.
    private let updater: UpdaterHooks
    private let uiStore: UIStateStore
    private let windowStore: WindowStateStore
    private let content: ShellContentView
    let commands: KeyCommands
    let bodies: PanelBodiesHub
    // The model that all Overview panels and Overview Settings panels share.
    let overviews: OverviewModel
    // The box alerts: the notifications and the alert sound of the new boxes of the rows.
    let alerts: AlertMonitor
    // The bodies of the panels of phase 4e.
    let usageHUD: UsageHUDPanels
    let watchlist: WatchlistPanels
    let showInfo: ShowInfoPanels
    // The body of the Reviews panel. Its links read the Reviews part of the services
    // (ShellReviews.swift).
    let reviews: ReviewsPanels
    // The Service status panel. The services check the status pages.
    let serviceStatus: ServiceStatusPanels
    // The Daily update: its panel, its store and its service (DailyUpdateHost).
    let dailyUpdate: DailyUpdateHost
    // The Performance monitor, its panel and its side bar dot.
    let performance: PerformanceParts
    // The release notes dialog and What's new at the start.
    let releaseNotes: ReleaseNotesHost
    // The installed modules and the ones loaded from a folder in Developer mode, and the bodies
    // of their panels.
    let modules: ModuleHub
    // The installed modules' record, installs, updates and checks, only in a build with the host.
    let installed: InstalledModules?
    // Picks a folder for Load from folder… and Install from folder… with the message and button
    // it's given, or nil for the system's picker on the window. A test sets it, as nothing can
    // answer that picker.
    var pickFolder: (@MainActor (_ message: String, _ button: String) async -> URL?)?
    // Heimdall's own panel, and what its core reaches in the app (ShellHeimdall.swift). Only a
    // build with the module host has the panel.
    let heimdall: HeimdallPanels?
    let heimdallLinks: HeimdallLinks
    // Slack's account, only in a build with the module host (ShellHeimdall.swift).
    let slackAccount: SlackAccount?
    private let moduleHostProblem: HostProblem?
    // Held from before the shell opens the modules' files, and never let go by the app, whose shell
    // lives until the process ends, so it outlives the last save of a quit. Nothing reads it, but
    // the lock goes with the last reference to it, so this has to stay.
    private let modulesLock: FileLock?
    // Settings, once the settings store is open (ShellSettings).
    var settingsModel: SettingsModel?
    var settingsWindow: SettingsWindow?
    // What asked for Settings before that. It opens as soon as it can.
    var waitingSettings: WaitingSettings?
    // The dialogs of the window, in their layer over the canvas, or over the Fixed layout's
    // columns while it owns the window.
    let dialogs: DialogHost
    // The dialogs over the Settings window, so a question comes up where it was asked.
    let settingsDialogs: DialogHost
    // The Fixed layout's model, its sessions column and chat header, and its view, which is made
    // on the first entry into Fixed.
    let fixed: FixedLayoutModel
    private let fixedSessions: FixedSessionsModel
    private let fixedHeader: FixedChatHeaderModel
    private(set) var fixedView: FixedLayoutView?
    // The chat in front of Fixed's middle at its last change, so only a chat that comes to the
    // front takes the focus.
    private var fixedChatInFront: SessionID?
    // The state of Live details and of the skills: the Settings sections, the warning dot of the
    // side bar and the Setup dialog read it.
    let live: LiveModel
    // The Setup dialog, after the settings store opens. The shell keeps it, so it follows the
    // state until the quit.
    private(set) var setup: SetupDialog?
    // True when the Setup dialog can open by itself at this start.
    private let setupAtStart: Bool
    private let look = PanelLook()
    let headless: Bool
    // The installed apps of the session actions.
    private let installedApps: InstalledAppList
    // The opens and the clipboard of the session actions, and the app actions on them. The action
    // runner and Show Info share them.
    private let opener: WorkspaceOpener
    private let clipboard: WorkspaceClipboard
    private let appActions: AppActions
    // The session input and the action runner, after the services found claude.
    private(set) var input: SessionInput?
    private(set) var runner: ActionRunner?
    // The session of a clicked notification while its open waits for the row or the runner.
    private var notifiedWait: String?
    // The task that follows the rows of the session list, the task that follows the reduced
    // motion setting of macOS, the task that waits for the open of the settings store, and the task
    // that waits for the controls of Live details and of the skills.
    private var rowsFollow: Task<Void, Never>?
    private var motionFollow: Task<Void, Never>?
    private var settingsOpen: Task<Void, Never>?
    private var liveAttach: Task<Void, Never>?
    // The task that hands the log lines of the module hosts to the Event log.
    private var moduleLogFollow: Task<Void, Never>?
    private var ptysAttached = false
    // False after a close of the window and before its reopen. A closed window has no chats.
    private var windowOpen = true
    // The motion of the animated background, after the settings open. Until then the background
    // stays still.
    private var motion: BackgroundMotion?
    private var windowKey = false
    private var windowVisible = false
    // The review window while it's open (ShellReviewWindow.swift). Closed, nothing of it is left.
    var reviewWindow: ReviewWindow?
    // The session whose chat is in the review window (ShellReviewSession.swift).
    var reviewChat: SessionID? {
        didSet { services.reviews?.shownSession = reviewChat }
    }
    // Where Explain doesn't ask. Settings and the card share it.
    lazy var explain = makeExplainStore()
    // One for every review window there is, as a run that was stopped still has the folder.
    lazy var explainModel = Self.makeExplainModel(
        services, store: explain, folder: explainFolder)
    private let explainFolder: URL
    private let dailyWriterFolder: URL
    // True while it's the window in front.
    public internal(set) var isReviewFront = false
    // The review window came to the front, or left it, so the menu bar changes.
    public var onReviewFront: @MainActor (_ isFront: Bool) -> Void = { _ in }
    // The window that has the keys. A test sets it, as a test window never has them.
    var keyWindow: @MainActor () -> NSWindow? = { NSApplication.shared.keyWindow }
    // Test homes never let macOS remember a window for the real app.
    let isTestHome: Bool
    #if DEBUG
    // The motion of the background during a run of the debug bench: true counts the window as
    // focused, as a headless window does. false keeps the background still. nil gives the normal
    // rule.
    private var benchMotion: Bool?
    #endif

    // menu runs an action of the menu (the key of toggle-fullscreen). This is the app's own init,
    // with the app's own module parts, so a test has to use the one below with its own parts
    // (check_forbidden.py's app-parts rule).
    public convenience init(
        start: Start, services: AppServices, uiStore: UIStateStore,
        windowStore: WindowStateStore, keys: KeyMap, updater: UpdaterHooks = .none,
        menu: @escaping (MenuItemModel.Action) -> Void
    ) {
        self.init(
            start: start, services: services, uiStore: uiStore, windowStore: windowStore,
            keys: keys, updater: updater, moduleParts: .forTheApp, menu: menu)
    }

    // The same, with what a build with the module host makes for installed and dev modules.
    package init(
        start: Start, services: AppServices, uiStore: UIStateStore,
        windowStore: WindowStateStore, keys: KeyMap, updater: UpdaterHooks = .none,
        moduleParts: ShellModuleParts, menu: @escaping (MenuItemModel.Action) -> Void
    ) {
        self.services = services
        self.updater = updater
        self.uiStore = uiStore
        self.windowStore = windowStore
        headless = start.headless
        explainFolder = Self.jobsRoot(
            support: services.supportFolder, temporary: start.temporaryFolder,
            name: "bifrost-explain")
        dailyWriterFolder = Self.jobsRoot(
            support: services.supportFolder, temporary: start.temporaryFolder,
            name: "bifrost-daily-update")
        isTestHome = start.testHome
        setupAtStart = SetupDialog.opensAtStart(
            testHome: start.testHome || services.readsOnly, environment: start.environment)
        let installedApps = InstalledAppList(home: services.home)
        self.installedApps = installedApps
        let opener = WorkspaceOpener(clock: services.clock)
        let clipboard = WorkspaceClipboard()
        self.opener = opener
        self.clipboard = clipboard
        let appActions = AppActions(
            rows: { [weak services] in services?.registry?.rows ?? [] },
            apps: { installedApps.apps }, opener: opener, clipboard: clipboard)
        self.appActions = appActions
        layout = WindowLayoutModel(layout: WindowLayout(bounds: LayoutSize(w: 1, h: 1)))
        let vimMode = services.vimMode
        let list = services.sessions
        selection = SelectionModel(list: list)
        fixed = FixedLayoutModel(selection: selection, store: uiStore)
        let chats = ChatTerminals(
            ptys: services.ptys, sizes: services.sessionSizes, rows: { list.rows },
            clock: services.clock, links: .system, pasteboard: .general,
            renderer: TerminalRenderer.read(.standard),
            dictation: ChatDictationParts(
                service: services.dictation, vimMode: { await vimMode.vimMode() },
                openURL: { _ = NSWorkspace.shared.open($0) }))
        chats.log = services.eventLog.writer
        self.chats = chats
        // A row shows the icon of the app that shows its session (SessionIconRules.holder): the
        // icon of this app for a session in a chat window, else the icon of its terminal app.
        // The chats know their own attaches. The registry gives the terminal app of a row after
        // the start of the services, and the icons look up each terminal app one time.
        let appIcons = SessionAppIcons()
        let attachedChats = chats.attachedChats
        overviews = OverviewModel(
            store: uiStore, sessions: list, selection: selection, layout: layout,
            clock: services.clock, now: services.now,
            appIcon: { [weak services] row in
                appIcons.icon(
                    SessionIconRules.holder(
                        row, inChat: attachedChats.contains(row.sessionId),
                        terminal: services?.registry?.terminalOf(row.sessionId)))
            })
        alerts = AlertMonitor(
            notifier: services.notifier,
            sound: appAlertSound(testHome: start.testHome) { AlertSound.play() },
            settings: { [weak services] in
                let settings = services?.settings?.settings
                return AlertSettings(
                    notifications: settings?.notifications ?? false,
                    redBoxSound: settings?.redBoxSound ?? false)
            }, clock: services.clock)
        // The window makes the key filter after the parts. The rows of an Overview read it at
        // each click (the hold keys, D8).
        weak var keyFilter: WindowKeyFilter?
        let overviewPanels = OverviewPanels(
            model: overviews, look: look, filter: { keyFilter })
        let look = look
        let metrics = { @MainActor @Sendable in CanvasMetrics(interfaceScale: look.interfaceScale) }
        // The live model comes before the Event log and the side bar, which read it.
        let live = LiveModel(clock: services.clock)
        self.live = live
        // The hint of an empty Event log shows while the Live details notice is not on. The
        // notice comes from the observed status of the live model, so the hint follows it.
        let eventLog = EventLogPanels(
            model: services.eventLog, sessions: list, liveOn: { live.notice.isOn },
            metrics: metrics)
        usageHUD = UsageHUDPanels(
            usage: { [weak services] in services?.registry?.usage },
            poller: { [weak services] in services?.poller }, metrics: metrics,
            clock: services.clock, now: services.now)
        showInfo = ShowInfoPanels(
            list: list, lookup: { [weak services] in services?.prLookup }, actions: appActions,
            look: look, clock: services.clock, now: services.now, zone: .autoupdatingCurrent)
        watchlist = WatchlistPanels(
            model: overviews, registry: { [weak services] in services?.registry },
            look: look, filter: { keyFilter })
        // The row menu of the Reviews panel is the Bifrost menu of the canvas, which the shared
        // Overview model holds.
        let menuHolder = overviews
        reviews = ReviewsPanels(
            links: Self.reviewsLinks(services), opener: opener, look: look,
            menu: { [weak menuHolder] in menuHolder?.menu }, clock: services.clock,
            now: services.now)
        // The dialogs come before the Daily update: its panel asks through them.
        let dialogs = DialogHost(look: look, clock: services.clock)
        self.dialogs = dialogs
        settingsDialogs = DialogHost(look: look, clock: services.clock)
        let shellRef = ShellRef()
        serviceStatus = ServiceStatusPanels(
            monitor: services.serviceStatus, metrics: metrics, clock: services.clock,
            now: services.now)
        let dailyUpdate = DailyUpdateHost(
            layout: services.dailyLayout,
            links: DailyPanelLinks(
                confirm: { await dialogs.confirm($0, openFolder: nil, onBusy: {}) },
                openSettings: { shellRef.shell?.openSettingsFromDailyUpdate() }, opener: opener,
                clipboard: clipboard, look: look),
            clock: services.clock, now: services.now)
        self.dailyUpdate = dailyUpdate
        // The panel lists the module hub's processes, and the hub comes after these parts.
        weak var moduleHub: ModuleHub?
        let performance = PerformanceParts(
            plan: services.performancePlan,
            environment: PerformanceEnvironment(
                services, layout: layout, uiState: uiStore,
                modules: { moduleHub?.moduleProcesses() ?? [] }),
            style: { PanelStyle(metrics: metrics(), transparency: look.panelTransparency) },
            clock: services.clock)
        self.performance = performance
        releaseNotes = ReleaseNotesHost(service: services.releaseNotes)
        // The hub's frame clock follows the display of the window, which comes after the parts.
        // Its log lines go through one stream, so they reach the Event log in order and a flood
        // keeps only the newest.
        weak var shellWindow: NSWindow?
        let (moduleLines, moduleLog) = AsyncStream.makeStream(
            of: String.self, bufferingPolicy: .bufferingNewest(256))
        // Heimdall's core and its stores exist only in a build with the host. Its log lines,
        // module jobs' included, go to the Event log with the hosts' lines.
        let slackAccount = Self.slackAccount(
            start: start, services: services, parts: moduleParts.slack, opener: opener,
            log: { moduleLog.yield($0) })
        self.slackAccount = slackAccount
        let heimdallLinks = Self.heimdallLinks(
            services: services, layout: layout, shell: shellRef, opener: opener,
            slack: slackAccount)
        self.heimdallLinks = heimdallLinks
        moduleHostProblem = start.moduleHostProblem
        modulesLock = start.modulesLock
        let slackParts = Self.slackParts(
            slackAccount, parts: moduleParts.slack, services: services,
            log: { moduleLog.yield($0) })
        // Health hears of anything the modules' stores couldn't save.
        let storeLog = services.storeLog
        let core = start.moduleHost.map { _ in
            HeimdallCore(
                supportFolder: services.supportFolder,
                jobsRoot: Self.jobsRoot(
                    support: services.supportFolder, temporary: start.temporaryFolder),
                links: heimdallLinks, slack: slackParts, clock: services.clock,
                storeLog: storeLog,
                log: { moduleLog.yield($0) })
        }
        // The installed modules, with their installer and its code host, and the watcher of the
        // dev modules' folders come with the core, so a build with no host makes none of them.
        let installed = core.map { core in
            InstalledModules(
                support: services.supportFolder,
                installer: ModuleInstaller(
                    host: moduleParts.codeHost(services), limits: .standard,
                    moduleLimits: .standard),
                core: core, limits: .standard, clock: services.clock, storeLog: storeLog,
                log: { moduleLog.yield($0) })
        }
        self.installed = installed
        let modules = ModuleHub(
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
            ticker: DisplayLinkTicker(window: { shellWindow }), log: { moduleLog.yield($0) },
            core: core, installed: installed, watcher: core.map { _ in moduleParts.watcher() })
        self.modules = modules
        moduleHub = modules
        let style = { @MainActor in
            PanelStyle(metrics: metrics(), transparency: look.panelTransparency)
        }
        let modulePanels = ModulePanels(hub: modules, style: style)
        // A Discuss request's folder comes from the same picker as the New session dialog's. The
        // channel picker reads Slack through the core, and its Open Settings shows Settings >
        // Modules, where Slack connects.
        let home = services.home.path(percentEncoded: false)
        let heimdall = core.map { core in
            HeimdallPanels(
                desk: core.desk, style: style,
                chooseFolder: {
                    await DialogHost.chooseFolder(shellWindow, nil).map {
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
                        shellRef.shell?.openSettings(SettingsTarget(.modules(.slack)), from: nil)
                    }))
        }
        self.heimdall = heimdall
        var parts: [any PanelBodiesPart] = [
            chats, overviewPanels, OverviewSettingsPanels(model: overviews, look: look),
            eventLog, usageHUD, showInfo, watchlist, reviews, reviews.trust,
            serviceStatus, dailyUpdate.panels, performance.panels, modulePanels,
        ]
        if let heimdall { parts.append(heimdall) }
        bodies = PanelBodiesHub(
            parts: parts, look: look,
            rows: { [weak services] in services?.sessions.rows ?? [] },
            waiting: [.selectedItem])
        canvas = CanvasView(
            model: layout, bodies: bodies, settings: CanvasSettings(blur: .backdrop))
        canvas.overviews = overviews
        canvas.dialogLayer = dialogs.view
        // The dots of the side bar: the warning of the live model on Settings, the attention of
        // the watcher on Reviews, a recent rise of the extra usage spend on the Usage HUD, the
        // marker of the service on Daily update and the level of the monitor on Performance. Each
        // reads an observed value, so the buttons follow each change.
        sideBar = SideBarModel(
            layout: layout, store: uiStore,
            dot: { [weak services] panel in
                switch panel {
                case .settings:
                    live.warning ? SideBarDot(text: SideBarView.settingsAttention) : nil
                case .reviews:
                    services?.reviews?.attention == true
                        ? SideBarDot(text: SideBarView.reviewsAttention) : nil
                case .usageHud:
                    services?.poller?.value?.rise != nil
                        ? SideBarDot(text: SideBarView.usageAttention, colour: Look.needsYou)
                        : nil
                case .dailyUpdate:
                    dailyUpdate.marker ? SideBarDot(text: SideBarView.dailyUpdateAttention) : nil
                case .performance:
                    performance.dot
                default:
                    nil
                }
            })
        // A button for each module panel. The hub's list is observed, so the buttons follow each
        // install, Load, Remove and Developer mode change.
        sideBar.modulePanels = { [modules] in Self.sideBarPanels(modules.modules) }
        // Fixed's sessions column and chat header read the runner through the side bar, which
        // observes it, so they follow it when it comes after the start. The Settings button opens
        // Settings through the layout, which Fixed takes into its middle, and shows the side
        // bar's dot.
        let fixedRunner: @MainActor () -> ActionRunner? = { [weak sideBar] in sideBar?.runner }
        let bifrostMenu = canvas.bifrostMenu
        fixedSessions = FixedSessionsModel(
            fixed: fixed, list: list, selection: selection, runner: fixedRunner, look: look,
            menu: { bifrostMenu }, settingsDot: { [weak sideBar] in sideBar?.dot(.settings) },
            openSettings: { [layout] in layout.apply(.open(.settings)) })
        fixedHeader = FixedChatHeaderModel(
            fixed: fixed, selection: selection, runner: fixedRunner, menu: { bifrostMenu },
            usageDot: { [weak sideBar] in sideBar?.dot(.usageHud) }, look: look)
        content = ShellContentView(
            sideBar: SideBarView.host(model: sideBar, bodies: bodies), canvas: canvas)
        let placement = WindowPlacement.restore(
            windowStore.state.bounds, workAreas: ShellWindow.workAreas())
        window = ShellWindow(
            title: start.title, placement: placement, mode: windowStore.state.mode,
            show: WindowShow.show(testHome: start.testHome, headless: start.headless),
            content: content, clock: services.clock)
        shellWindow = window.window
        #if DEBUG
        if WindowShow.actsAsKey(testHome: start.testHome, debugBuild: start.debugBuild) {
            window.window.actAsKeyForTestHome()
        }
        #endif
        commands = KeyCommands(
            layout: layout, sideBar: sideBar, selection: selection, overviews: overviewPanels,
            openChat: { [layout] in layout.openChat($0) }, menu: menu)
        commands.fixedSessions = fixedSessions
        // The key map gives the filter the dictation key too.
        filter = WindowKeyFilter(
            window: window.window, commands: commands, selection: selection, keys: keys)
        keyFilter = filter
        let events = services.eventLog
        moduleLogFollow = Task {
            for await line in moduleLines { events.line(line, from: .modules) }
        }
        shellRef.shell = self
        wire()
        wireEventLog(eventLog)
        // The canvas has its size, so the start layout applies to the bounds of the area.
        layout.applyStartLayout(uiStore.state.current)
        // A start with Fixed saved enters it only now. Fixed drops .load and .setRect, so entering
        // first would leave the panel layout empty and the next save would write that over the
        // saved one.
        if uiStore.state.layoutMode == .fixed { enterFixed() }
    }

    isolated deinit {
        rowsFollow?.cancel()
        motionFollow?.cancel()
        settingsOpen?.cancel()
        liveAttach?.cancel()
        moduleLogFollow?.cancel()
    }

    // MARK: - The start

    private func wire() {
        layout.onChange = { [weak self] change in self?.layoutChanged(change) }
        layout.intercept = { [weak self] in self?.takesOpen($0) ?? false }
        fixed.onChange = { [weak self] in self?.fixedChanged() }
        fixed.onPick = { [weak self] in self?.fixedPicked() }
        // The list of now, then each change of the rows or of loaded. The shell reads the two
        // values from the list.
        let list = services.sessions
        let changes = Observations { _ = (list.rows, list.loaded) }
        rowsFollow = Task { [weak self] in
            for await _ in changes { self?.rowsChanged() }
        }
        // The file of the window state is on the disk from the start. A quit that the time limit
        // of QuitWait ends early then cannot leave the app with no file.
        Task { [windowStore] in await windowStore.update() }
        window.onBoundsChange = { [windowStore] bounds in
            Task { await windowStore.update(bounds: bounds) }
        }
        window.modes.onChange = { [windowStore] mode in
            Task { await windowStore.update(mode: mode) }
        }
        window.onVisible = { [weak self] visible in self?.visibilityChanged(visible) }
        // A closed or minimised window may not draw, so its module panels stop taking the
        // module's screen until it's back. A covered one keeps them, and a headless one counts as
        // shown, as it does for the sessions.
        window.onShown = { [weak self] shown in
            guard let self else { return }
            modules.setWindowShown(headless || shown)
        }
        window.onKeyChange = { [weak self] key in self?.keyChanged(key) }
        window.onClose = { [weak self] in self?.closed() }
        // The frame of a chat that listens shows the green look with its voice level, and the
        // review window says so.
        chats.onDictationLook = { [weak self] in
            self?.canvas.setDictation($0, level: $1)
            self?.reviewChatListens($0, $1 != nil)
        }
        chats.isActing = { [weak self] in self?.runner?.isRunning($0) == true }
        alerts.showWindow = { [weak self] in self?.showForAlert() }
        alerts.open = { [weak self] in self?.openNotified($0) }
        alerts.refused = { [weak services] in services?.notificationRefused() }
        alerts.focused = { [weak self] in self?.alertFocused ?? false }
        usageHUD.showWindow = { [weak self] in self?.showForAlert() }
        usageHUD.openPanel = { [layout] in layout.apply(.open($0)) }
        services.onUsageClick = { [weak usageHUD] in usageHUD?.notificationClicked() }
        wireReviews()
        let options = NSWorkspace.shared.notificationCenter.notifications(
            named: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        motionFollow = Task { [weak self] in
            for await _ in options { self?.reduceMotionChanged() }
        }
        // The settings of now first, then each change, until the store opens. If the services
        // stop before it does, it never will, so the module hub hears Developer mode is off and a
        // restored module panel says its module isn't loaded rather than staying blank.
        let services = services
        let opens = Observations { (services.settings, services.settingsWontOpen) }
        settingsOpen = Task { [weak self] in
            for await (store, wontOpen) in opens {
                if let store {
                    self?.attachSettings(store)
                    return
                }
                if wontOpen {
                    self?.modules.setDeveloperMode(false)
                    return
                }
            }
        }
        // The controls when the services found claude, or none when they found no claude. Only
        // the first of the two counts: with none, Try again looks for claude and gives the model
        // the controls itself.
        let found = Observations {
            (services.liveSources, services.sessions.status == .claudeNotFound)
        }
        let lookAgain: @MainActor () async -> LiveModel.Sources? = { [weak services] in
            await services?.findClaudeAgain()
        }
        liveAttach = Task { [live] in
            for await (sources, noClaude) in found {
                if let sources {
                    live.attach(sources)
                    return
                }
                if noClaude {
                    live.attach(
                        nil, skillsFolder: services.skillsSource, lookAgain: lookAgain)
                    return
                }
            }
        }
    }

    // MARK: - The window

    // Show the window: at the start, at a reopen and at a click on a notification. A reopen makes
    // the chats again. A session of a click that waits for the window opens now, and a Usage HUD
    // that shows asks for a poll. The first show starts the installed modules' update checks, a
    // minute after installed.json opens and then daily (R38), and a later show changes nothing.
    // The module hub takes the window as key until it hears otherwise, and a window that shows
    // without becoming key, such as at a start at login while the user's in another app, never
    // sends a key change, so the hub hears the real state here and no module hears focus before
    // the window has it. A headless window stays key.
    public func show() {
        windowOpen = true
        window.show()
        modules.windowKey(headless || window.window.isKeyWindow)
        syncChats()
        alerts.windowShown()
        usageHUD.windowShown()
        installed?.startChecking()
    }

    // Brings the main window to the front, and out of the Dock when it's minimised.
    public func openMainWindow() { showForAlert() }

    // The service of dictation, for the test port.
    public var dictation: DictationService { services.dictation }

    // The window closed: the session of a later click on a notification waits for the next show,
    // each chat stops its dictation and detaches, the dictation service stops, and the layout
    // and the unsent text save now.
    private func closed() {
        windowOpen = false
        alerts.windowClosed()
        // One in the review window goes on, also when you're talking to it.
        if reviewChat == nil {
            chats.detachAll()
            services.dictation.stopAll()
        } else {
            syncChats()
        }
        Task { [uiStore] in await uiStore.saveNow() }
        Task { [services] in await services.unsentText?.saveNow() }
    }

    // A quit: the normal bounds of an open window, the saves of the layout, the unsent text and the
    // session list (names, priorities), the close of the Reviews store with its last saves, the
    // close of the Daily update store with its last save, a settings write in flight, the last
    // saves of the modules (dev-modules.json, installed.json with any Remove still under way, and
    // Heimdall's records) and the save of the notified periods, for 2 s at most together
    // (QuitWait). Then done runs. detach() comes after done. The closes of Reviews and of the Daily
    // update start at once, so a slow step before them cannot use their time. The edit of the
    // settings by Reviews comes before the wait for the settings writes. The save of the periods is
    // the last one when the other waits end, so a change during those waits is in it too. The
    // modules stop first, hosts, jobs and update checks alike, so nothing a module does or a check
    // finds after the waits start is left out of the last saves.
    public func quit(_ done: @escaping @MainActor () -> Void) {
        // What's still being typed in Settings saves as when you leave the field.
        settingsModel?.endEditing()
        // Its last note of what you've seen has to be in the state before that closes.
        reviewWindow?.window.close()
        stopModules()
        let bounds = window.isOpen ? window.normalBounds : nil
        let settings = services.settings
        let reviews = services.reviews?.closeForQuit()
        let dailyUpdate = dailyUpdate
        let daily = Task { await dailyUpdate.close() }
        QuitWait.run(
            work: { [uiStore, windowStore, services, modules] in
                if let bounds { await windowStore.update(bounds: bounds) }
                await uiStore.saveNow()
                await services.unsentText?.saveNow()
                await services.registry?.waitForSave()
                await reviews?.value
                await daily.value
                await settings?.waitForWrites()
                await modules.waitForWrites()
                await services.usageAlertsSave?.value
                // Once more, for what was typed or sent during the waits.
                await services.unsentText?.saveNow()
                await services.eventLog.saveNow()
            }, done: done)
    }

    // The last step of a quit: each chat stops its dictation and detaches (SIGHUP to each attach
    // child only), the dictation service stops, the live model reads and changes nothing more,
    // the tasks of the action runner that did not end get a cancel, the Daily update and the
    // Performance monitor stop, and every module host is killed and every module job ends, so no
    // module process outlives Bifrost, and the update checks stop.
    public func detach() {
        windowOpen = false
        reviewWindow?.window.close()
        settingsWindow?.window.close()
        chats.detachAll()
        services.dictation.stopAll()
        live.stop()
        runner?.stop()
        dailyUpdate.stop()
        performance.stop()
        stopModules()
    }

    // Kills every module host, ends every module job and stops the update checks, with nothing
    // to wait for. Only a quit or a close of the shell does it, as nothing starts again after.
    private func stopModules() {
        modules.stopAll()
        installed?.stopAll()
    }

    // The end of an update cycle of the updater (the release app only). The health log gets the
    // result of the poll of the updates: ok, or failed.
    public func updateCycleEnded(ok: Bool) {
        services.health.record(.poll(.updates, ok ? .ok : .failed))
    }

    // The automatic update checks of the updater turned off (the release app only). No more
    // scheduled checks come, so the health log ends the streak of failed checks.
    public func updateChecksStopped() {
        services.health.record(.stopped(.updates))
    }

    private func visibilityChanged(_ visible: Bool) {
        services.setWindowVisible(WindowShow.seenVisible(visible, headless: headless))
        windowVisible = visible
        updateMotion()
    }

    // MARK: - The rows and the chats

    private func rowsChanged() {
        attachPTYs()
        syncChats()
        let list = services.sessions
        if list.loaded { alerts.rows(list.rows) }
        openWaitingNotified()
    }

    // The services found claude: the shell makes the session input one time, and the chats get the
    // PTY manager and the session input. Each chat owns the attach of its chat view and gives its
    // chunks and its end to the session input. The session input owns each hidden attach and gives
    // its output to a terminal model, at the session size. The request rounds of Reviews type
    // their prompts through it too. Then the shell makes the action runner.
    // The services make the PTY manager, the registry and the session commands in one step, so
    // the three are there together.
    private func attachPTYs() {
        guard !ptysAttached, let ptys = services.ptys, let registry = services.registry,
            let actions = services.actions
        else { return }
        ptysAttached = true
        let list = services.sessions
        let input = SessionInput(
            ptys: ptys, sizes: services.sessionSizes, rows: { list.rows },
            makeTerminal: { HiddenTerminalModel(size: $0) }, clock: services.clock)
        self.input = input
        services.reviews?.input = input
        chats.attach(ptys: ptys, input: input)
        attachRunner(actions: actions, input: input, registry: registry, ptys: ptys)
        if let claude = services.claudeRunner,
            let gh = services.gh(in: services.dailyLayout.runsFolder)
        {
            dailyUpdate.claudeFound(claude, gh: gh)
        }
    }

    // Make the action runner and link it to the keys, the side bar, the Overviews and the
    // Selected Item panel. The Selected Item panel of the start layout gets its body now.
    private func attachRunner(
        actions: SessionActions, input: SessionInput, registry: RegistryService, ptys: PTYManager
    ) {
        let rows = { [weak registry] in registry?.rows ?? [] }
        let installedApps = installedApps
        let terminals = TerminalLauncher(
            rows: rows, apps: { installedApps.apps },
            terminalOf: { [weak registry] in registry?.terminalOf($0) },
            claudePath: { [weak ptys] in ptys?.claudePath }, runFolder: services.runFolder,
            opener: opener, clipboard: clipboard, clock: services.clock)
        terminals.removeOldFiles()
        let services = services
        // Hand over types through the session input, and it only reads the projects folder of
        // Claude Code.
        let handOver = HandOver(
            input: input, registry: registry, projects: services.claudeProjects,
            notes: services.sharedState.handoversFolder,
            rules: services.skillsSource.appending(
                path: "skills/bifrost-hand-over/hand-over-rules.md", directoryHint: .notDirectory),
            clock: services.clock, now: services.now)
        let runner = ActionRunner(
            actions: actions, input: input, registry: registry, apps: appActions,
            terminals: terminals, layout: layout, selection: selection, chats: chats,
            dialogs: dialogs, uiState: uiStore,
            // The store is observable, so a reader of an action state follows each change of the
            // settings.
            settings: { [weak services] in
                services?.settings?.settings ?? BifrostSettings.Settings()
            },
            installedApps: { installedApps.apps }, clock: services.clock, handOver: handOver,
            unsent: services.unsentText)
        self.runner = runner
        commands.runner = runner
        sideBar.runner = runner
        performance.attach(runner)
        runner.attach(overviews, menu: canvas.bifrostMenu)
        // A New session in a folder Claude Code doesn't trust asks in the one trust panel, with
        // Watch GitHub on or off.
        reviews.trust.newSession = StartTrust(ptys: ptys, home: services.sharedHome)
        runner.askTrust = { [weak trust = reviews.trust] in await trust?.ask($0) ?? false }
        let selectedItem = SelectedItemPanels(runner: runner, overviews: overviews, look: look)
        // In Fixed the Selected Item panel is hidden, so Send message and Run slash command give
        // the keys to the picked chat's terminal rather than to its send box.
        let focusSendBox = runner.focusSendBox
        runner.focusSendBox = { [weak self] id, slash in
            guard let self, layout.router === fixed else { return focusSendBox(id, slash) }
            focusChat(fixed.chatSession)
        }
        let reloaded = bodies.add(selectedItem)
        canvas.reloadBodies(reloaded)
        // Fixed asks again only for the new bodies its columns hold.
        let held = Set(fixed.panels)
        fixedView?.reloadBodies(reloaded.filter(held.contains))
    }

    // A change of the layout model. The canvas gets it first: it moves the bodies into their
    // frames, so a chat that gets the focus has its view in the window and a module panel's body
    // has told the hub it's open before the hub hears it has the focus. Then the chats get the
    // layout, the hub the focused panel, and the UI store keeps it.
    private func layoutChanged(_ change: WindowLayoutModel.Change) {
        canvas.modelChanged(change)
        if change == .layout {
            syncChats()
            tellModuleFocus()
        }
        layout.save(change, to: uiStore)
    }

    // The panel with the focus: the focused frame's active panel in Panels, or nil after a click
    // on the canvas's background, and the front tab in Fixed, or nil while the chat is in front.
    var focusedPanel: PanelID? {
        layout.router === fixed ? fixed.topPanel : layout.layout.focusedFrame?.active
    }

    // The hub tells a module when one of its panels gets the focus. The same panel again says
    // nothing, so each change of the layout or of Fixed can hand it over.
    private func tellModuleFocus() {
        modules.panelFocused(focusedPanel)
    }

    // The chats follow the layout and the rows, while the window is open. In Fixed only the picked
    // session has a chat, shown and focused while it's in front of the middle, so a chat in a
    // hidden frame detaches until the panels come back. The review window's chat comes on top, and
    // stays when the main window closes.
    func syncChats() {
        guard windowOpen || reviewChat != nil || !chats.sessionIds.isEmpty else { return }
        let all = withReviewChat(windowOpen ? mainChats : MainChats())
        chats.sync(open: all.open, views: all.views, loaded: services.sessions.loaded)
    }

    struct MainChats {
        var open: [SessionID] = []
        var views: [String: ChatView] = [:]
    }

    private var mainChats: MainChats {
        guard layout.router === fixed else {
            return MainChats(
                open: ChatViews.openChatIds(layout.layout.frames),
                views: ChatViews.views(layout.layout))
        }
        guard let chat = fixed.chatSession else { return MainChats() }
        let front = fixed.front == .chat
        return MainChats(
            open: [chat], views: [chat.text: ChatView(visible: front, focused: front)])
    }

    // Give the keyboard focus to the chat's terminal, unless a dialog holds it, as a chat does
    // when its frame comes to the top.
    func focusChat(_ session: SessionID?) {
        guard let session, let view = chats.terminal(session.text)?.view,
            let window = view.window, KeyFocus(window.firstResponder, in: window).zone != .modal
        else { return }
        window.makeFirstResponder(view)
    }

    // MARK: - The Fixed layout

    // Switch the window between the panels and the Fixed layout, and keep the choice in
    // ui-state.json. The panel layout, the named layouts and the modules stay as they are, and a
    // switch to the layout the window already shows does nothing.
    public func setLayoutMode(_ mode: LayoutMode) {
        guard (mode == .fixed) != (layout.router === fixed) else { return }
        uiStore.change { $0.layoutMode = mode }
        // Leaving brings the middle's tabs back as panels.
        switch mode {
        case .fixed: enterFixed()
        case .panels: leaveFixed()
        }
    }

    // Fixed takes the window. The canvas stops moving bodies, and the layout model asks Fixed about
    // each action first. The dialogs move
    // over the columns, the canvas letting go of their layer first as its setter takes the old
    // one out. The view lays out before it fills, so its model knows the width, then the chats
    // follow the pick, which takes the focus when it's in front.
    private func enterFixed() {
        let view = fixedView ?? makeFixedView()
        fixedChatInFront = nil
        canvas.isSuspended = true
        layout.router = fixed
        canvas.dialogLayer = nil
        view.dialogLayer = dialogs.view
        content.showFixed(view)
        view.layoutSubtreeIfNeeded()
        view.update()
        syncChats()
        focusFixedChat()
        tellModuleFocus()
    }

    // Back to the panels. Fixed stops being the router first, so its changes from here on don't
    // reach its view. Each tab of the middle that no frame holds opens as a panel, the front one
    // last so it ends up on top, before the view lets go, so its body carries over to the canvas
    // with whatever it holds, such as an unsent review draft. Then the middle empties, the view
    // hands back every body before it leaves the window, and the dialogs go back over the canvas,
    // Fixed letting go of their layer first. One full sync of the canvas puts each body back in
    // its frame, and the chats follow the panel layout again, with the focused frame's chat
    // taking the focus.
    private func leaveFixed() {
        let front = fixed.topPanel
        let tabs = fixed.opened.filter { $0 != front } + (front.map { [$0] } ?? [])
        layout.router = nil
        // The front tab opens even when a frame holds it, which brings that frame to the top.
        for panel in tabs where panel == front || layout.layout.frame(of: panel) == nil {
            layout.apply(.open(panel))
        }
        fixed.closeAll()
        fixedView?.tearDown()
        fixedView?.dialogLayer = nil
        canvas.dialogLayer = dialogs.view
        content.showFixed(nil)
        canvas.isSuspended = false
        fixedChatInFront = nil
        syncChats()
        if case .chat(let session) = layout.layout.focusedFrame?.active { focusChat(session) }
        tellModuleFocus()
    }

    // Fixed's view, made on the first entry. Its columns borrow the bodies of the one hub, so a
    // panel never gets a second body, and a body it lets go of while a frame still holds its
    // panel goes to the canvas.
    private func makeFixedView() -> FixedLayoutView {
        let view = FixedLayoutView(
            model: fixed, bodies: bodies, layout: layout, look: look,
            sessions: FixedSessionsView.host(fixedSessions),
            chatHeader: FixedChatHeader.host(fixedHeader))
        view.handBack = { [weak canvas] panel, body in canvas?.adopt(panel, body: body) }
        fixedView = view
        return view
    }

    // A change of Fixed's model. It follows the selection in Panels too, so only a change while
    // Fixed owns the window counts: the view shows it, the chats follow, a chat that comes to
    // the front takes the focus and the hub hears which tab is in front.
    private func fixedChanged() {
        guard layout.router === fixed else { return }
        fixedView?.update()
        syncChats()
        focusFixedChat()
        tellModuleFocus()
    }

    // A pick, also of the session already picked, gives its chat the focus again, as a click on
    // a chat's frame does in Panels.
    private func fixedPicked() {
        guard layout.router === fixed else { return }
        focusChat(fixed.chatSession)
    }

    // The picked chat takes the focus when it comes to the front of the middle: on entry, a new
    // pick or a click on its tab.
    private func focusFixedChat() {
        let front = fixed.front == .chat ? fixed.chatSession : nil
        defer { fixedChatInFront = front }
        guard let front, front != fixedChatInFront else { return }
        focusChat(front)
    }

    // MARK: - Reviews

    // The links of Reviews that need the window: the open of the chat of a PR session through
    // the action runner, the confirm dialog of Discard these changes, Open Settings at
    // Settings > Pull requests, and a click on a notification of Reviews. Those notifications
    // read the focus of the window as the box alerts do.
    private func wireReviews() {
        reviews.links.openChat = { [weak self] in self?.runner?.run(.open, $0) }
        reviews.links.openPanel = { [layout] in layout.apply(.open($0)) }
        reviews.links.closePanel = { [layout] in layout.apply(.close($0)) }
        reviews.links.terminalFont = { [chats] in chats.terminalFont }
        reviews.links.confirm = { [dialogs] in
            await dialogs.confirm($0, openFolder: nil, onBusy: {})
        }
        reviews.links.openSettings = { [weak self] in self?.openSettingsFromReviews() }
        reviews.links.openReview = { [weak self] pr, place in
            guard let self else { return }
            (reviewWindow ?? newReviewWindow()).show(pr, at: place)
        }
        reviews.links.openWindow = { [weak self] pr in
            guard let self else { return }
            (reviewWindow ?? newReviewWindow()).show(pr)
        }
        reviews.links.windowKey = { [weak services] in
            // Without the spaces of the key editor, as a menu shows it.
            KeyMap(stored: services?.settings?.settings.keys)[.openReviewWindow].chord?.shown
                .replacing(" ", with: "")
        }
        sideBar.opensReviewWindow = { [weak self] in self?.reviewsOpenWindow ?? false }
        sideBar.openReviewWindow = { [weak self] in self?.openReviewWindow() }
        sideBar.menu = canvas.bifrostMenu
        services.reviewsFocused = { [weak self] in self?.alertFocused ?? false }
        services.onReviewsClose = { [weak self] in self?.reviews.reviewsStopped() }
        services.onReviewsClick = { [weak self] in self?.openAlerted($0) }
    }

    // Reviews opens in the PR Workspace. With Watch GitHub off there's nothing in there yet, and
    // the panel says how to turn it on.
    private var reviewsOpenWindow: Bool {
        guard let settings = services.settings?.settings else { return false }
        return settings.reviewsWatch && settings.reviewsButtonOpensWindow
    }

    // A click on a notification of Reviews opens the pull request it's about where the Reviews
    // button would. The agent's questions and the trust of a folder are only in the main window.
    private func openAlerted(_ notice: ReviewsNotice) {
        if reviewsOpenWindow {
            let window = { [self] in reviewWindow ?? newReviewWindow() }
            switch notice {
            case .newRequest(let pr), .ciFixHeld(let pr), .reviewAsks(let pr):
                return window().show(pr)
            case .draftReady(let pr), .reviewed(let pr): return window().show(pr, at: .findings)
            case .newRequests: return window().show()
            case .needsYou, .trustNeeded: break
            }
        }
        showForAlert()
        layout.apply(.open(.reviews))
    }

    // MARK: - The review window

    // The window the app opens with, and the one a click on the Dock icon brings back.
    public func openFirstWindow() {
        if services.readsOnly { openReviewWindow() } else { show() }
    }

    // Brings the review window up, and makes it first when it's closed.
    public func openReviewWindow() {
        (reviewWindow ?? newReviewWindow()).show()
    }

    private func newReviewWindow() -> ReviewWindow {
        let links = withMainWindow(
            Self.reviewPageLinks(
                services, clipboard: clipboard,
                openOnGitHub: { [weak self] pr in try await self?.reviews.links.openOnGitHub(pr) },
                openSettings: { [weak self] in self?.openSettingsFromReview() },
                explain: explainModel))
        links.openCISetting = { [weak self] in
            self?.openSettingsFromReview(at: SettingsTarget(.reviews(.fixCI)))
        }
        return makeReviewWindow(
            links: links, clock: services.clock,
            show: WindowShow.show(testHome: isTestHome, headless: headless))
    }

    // What the review window leaves to the main one: an agent's session when you want it there, and
    // the Event log.
    private func withMainWindow(_ links: ReviewPageLinks) -> ReviewPageLinks {
        guard !services.readsOnly else { return links }
        links.openSession = { [weak self] pr in
            guard let session = self?.reviews.links.session(pr) else { return nil }
            return {
                self?.show()
                self?.reviews.links.openChat(session.sessionId)
            }
        }
        seatSessions(links)
        links.showInLog = { [weak self] pr in
            guard self?.reviews.links.hasProblem(pr) == true else { return nil }
            return {
                self?.show()
                self?.reviews.links.showInLog(pr)
            }
        }
        return links
    }

    // MARK: - The alerts

    // A click on a notification shows the window: a minimised window comes back. A normal start
    // makes the app active, and a test home does not (WindowShow).
    func showForAlert() {
        if window.window.isMiniaturized { window.window.deminiaturize(nil) }
        show()
    }

    // The session of a clicked notification. It replaces a session that waits.
    private func openNotified(_ sessionId: String) {
        notifiedWait = sessionId
        openWaitingNotified()
    }

    // The open of the session of a clicked notification (RunPlan.notifiedOpenStep): with its row
    // and the runner, the shell selects the row and runs Open through the runner. Open does
    // nothing for a parked or an external row. While the session list has not loaded or the
    // runner is not there, the session waits for the next change of the rows. A loaded list with
    // no row of the session stops the wait.
    private func openWaitingNotified() {
        guard let sessionId = notifiedWait else { return }
        let list = services.sessions
        switch RunPlan.notifiedOpenStep(sessionId, rows: list.rows, loaded: list.loaded) {
        case .wait:
            return
        case .drop:
            notifiedWait = nil
        case .open:
            guard let runner else { return }
            notifiedWait = nil
            selection.selectedId = sessionId
            runner.run(.open, sessionId)
        }
    }

    // A module's notification goes straight to the notifier while Settings has Notifications on,
    // and shows also while the window has the focus, as the usage notification does. A click
    // shows the window and opens the module's first panel if it's still loaded, and a refusal
    // gives the Event log its one line.
    func notifyModule(_ id: String, title: String, body: String) {
        guard services.settings?.settings.notifications == true else { return }
        services.notifier.show(
            AlertNote(title: title, body: body, source: .module(id: id)),
            onClick: { [weak self] _ in self?.moduleNotificationClicked(id) },
            onFailed: { [weak self] in self?.services.notificationRefused() })
    }

    private func moduleNotificationClicked(_ id: String) {
        showForAlert()
        guard let panel = modules.entry(id)?.manifest.panels.first else { return }
        layout.apply(.open(.module(id: id, panel: panel.id)))
    }

    // True when the window has the focus. A headless window counts as focused, so the background
    // moves.
    private var windowFocused: Bool {
        WindowShow.seenFocused(windowKey, headless: headless)
    }

    // The focus input of the alert rule: the window is open and has the focus, or the review window
    // has it. A closed window can keep its last key state, so it counts as not focused. A headless
    // window counts as focused, so no alert notification shows.
    private var alertFocused: Bool {
        WindowShow.seenFocused(windowOpen && windowKey || hasReviewFocus, headless: headless)
    }

    // MARK: - The settings

    // The settings of the window: the canvas, the side bar, the tooltips, the panel bodies, the
    // Row flash of the Overviews, the terminal font, the animated background and Developer mode,
    // which starts or stops the modules loaded from a folder.
    public func apply(_ settings: BifrostSettings.Settings) {
        canvas.apply(CanvasSettings(settings, blur: .backdrop))
        sideBar.interfaceScale = settings.interfaceScale
        sideBar.panelTransparency = settings.panelTransparency
        let metrics = CanvasMetrics(interfaceScale: settings.interfaceScale)
        TooltipController.shared.metrics = metrics
        content.sideBarWidth = metrics.points(SideBarView.width)
        look.interfaceScale = settings.interfaceScale
        look.panelTransparency = settings.panelTransparency
        fixedView?.applyLook()
        overviews.rowFlash = settings.rowFlash
        chats.setFont(settings.terminalFont, metrics: metrics)
        if motion == nil {
            motion = BackgroundMotion(
                setting: settings.animatedBackground,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        } else {
            motion?.setSetting(settings.animatedBackground)
        }
        updateMotion()
        modules.setDeveloperMode(settings.developerMode)
    }

    // A new key map of the settings, with the dictation key.
    public func setKeys(_ keys: KeyMap) {
        filter.setKeys(keys)
    }

    // The settings store opened: Settings gets its model with the live model, linked to the window
    // and the services, and opens when something asked for it already. Then the Setup dialog
    // follows the state, with the dialogs of the window, and the skill export of the Daily update
    // follows the settings. Only the first store counts.
    private func attachSettings(_ store: SettingsStore) {
        guard settingsModel == nil else { return }
        installedApps.follow(store)
        let model = SettingsModel(
            store: store, live: live, links: settingsLinks(),
            navigator: makeSettingsNavigator())
        settingsModel = model
        makeSettingsWindow(model)
        let dialogs = dialogs
        setup = SetupDialog(
            settings: model, atStart: setupAtStart,
            seen: SetupSeen(folder: services.supportFolder)
        ) { [weak self] in
            self?.leaveSettings()
            return dialogs.setup($0)
        }
        releaseNotes.startWhatsNew(version: Self.appVersion, settings: store, dialogs: dialogs)
        dailyUpdate.start(
            settings: store,
            environment: DailyEnvironment(services, writerFolder: dailyWriterFolder)
        ) { [weak self] in
            self?.showForAlert()
            self?.layout.apply(.open(.dailyUpdate))
        }
    }

    // The version of the app (CFBundleShortVersionString), or nil.
    static var appVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    // The links of the model of Settings: the values of Settings > General that the
    // settings file does not keep. These are the display mode of the window, the installed apps
    // of the home, and why the last change of the login item failed, with the way to the Login
    // Items of System Settings. The display mode of the window is
    // observed, so the row follows each change. Each open of Settings reads the state of the
    // login item again, so an approval in System Settings clears the note. The Layout row reads
    // the mode in the UI store, which is observed too, and asks the shell to switch.
    //
    // The model gets the confirm dialog of the Settings window, for example for Reset all keys, and
    // the state of the dialogs of both windows. A confirmation while another one shows gives
    // false. A confirmed turn-on of the automatic comment handling, of the merge conflicts, of the
    // push of merges or of the failing CI of Reviews reaches the Reviews part (ReviewsParts.
    // autoFixConfirmed, resolveConflictsConfirmed, pushMergesConfirmed and fixCIConfirmed).
    package func settingsLinks() -> SettingsLinks {
        let (dialogs, own) = (dialogs, settingsDialogs)
        let modes = window.modes
        let home = services.home
        let services = services
        return SettingsLinks(
            confirm: { await own.confirm($0, openFolder: nil, onBusy: {}) },
            dialogShows: { dialogs.isOpen || own.isOpen }, displayMode: { modes.mode },
            requestDisplayMode: { modes.request($0) },
            layoutMode: { [uiStore] in uiStore.state.layoutMode },
            // The switch waits for the next turn, so the click on the row never lets go of the
            // body it came from.
            requestLayoutMode: { [weak self] mode in
                Task { @MainActor [weak self] in self?.setLayoutMode(mode) }
            },
            appFinder: {
                GeneralApps.find(home: home, terminal: $0, exists: ProjectApps.fileExists)
            },
            loginItemProblem: { [weak services] in services?.loginItemProblem },
            accountUsageProblem: { [weak services] in services?.poller?.problem },
            openLoginItems: { SystemLoginItem.openSystemSettings() },
            onOpen: { [weak services] in services?.readLoginItemAgain() },
            openPanel: { [weak self] in self?.layout.apply(.open($0)) },
            reviews: ReviewsLinks(
                confirmAutoFix: { [weak services] in services?.reviews?.autoFixConfirmed() },
                confirmResolveConflicts: { [weak services] in
                    services?.reviews?.resolveConflictsConfirmed()
                },
                confirmPushMerges: { [weak services] in
                    services?.reviews?.pushMergesConfirmed()
                },
                confirmFixCI: { [weak services] in services?.reviews?.fixCIConfirmed() },
                removeClones: { [weak services] in await services?.reviews?.removeAllClones() },
                copies: SavedCopiesLinks(
                    list: { [weak services] in await services?.reviews?.savedCopies() ?? [] },
                    size: { [weak services] in await services?.reviews?.sizeOfSavedCopy($0) },
                    show: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
                    delete: { [weak services] in await services?.reviews?.deleteSavedCopy($0) }),
                workflowScopeMissing: { [weak services] in
                    services?.reviews?.workflowScopeMissing ?? false
                },
                readScopes: { [weak services] in await services?.reviews?.readScopes() },
                userHome: { [weak services] in services?.reviews?.userHome },
                explain: ExplainModel.isOn ? explain : nil),
            updates: UpdatesLinks(
                version: updater.version, state: updater.state, check: updater.check,
                openReleaseNotes: { [weak self] in _ = self?.openReleaseNotes() }),
            dailyUpdate: DailyUpdateLinks(
                readInventory: { [dailyUpdate] in await dailyUpdate.readInventory() },
                unavailable: { [dailyUpdate] in dailyUpdate.unavailable },
                openPanel: { [weak self] in self?.layout.apply(.open(.dailyUpdate)) },
                pickRepository: { [weak self, dailyUpdate] in
                    await dailyUpdate.pickRepository {
                        await self?.pickModuleFolder(
                            message: "Pick a repository for your daily update.", button: "Add")
                    }
                }, suggestStyle: { [dailyUpdate] in await dailyUpdate.suggestStyle() }),
            modules: moduleLinks())
    }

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
    private func moduleLinks() -> ModulesLinks {
        let modules = modules
        let installed = installed
        let core = modules.core
        let home = services.home.path(percentEncoded: false)
        let hostProblem = moduleHostProblem?.text
        return ModulesLinks(
            available: { modules.isAvailable }, hostProblem: { hostProblem },
            rows: {
                let rows = modules.modules.filter(\.isDev).map { module in
                    let id = module.id
                    return DevModuleRow(
                        id: id, name: module.manifest.name,
                        folder: ModulesRows.shortFolder(
                            withoutHiddenCharacters(module.folder), home: home),
                        problem: modules.problemText(of: id), tier: module.manifest.tier.badge,
                        permissions: Self.permissionRows(module, core: core),
                        jobs: Self.jobsRow(module, core: core), sampleData: module.sampleData)
                }
                return rows + modules.heldDevModules.map { Self.heldDevRow($0, home: home) }
            },
            load: { [weak self] in
                let folder = await self?.pickModuleFolder(
                    message: ModulesRows.pickerMessage, button: ModulesRows.pickerButton)
                guard let folder else { return .cancelled }
                return Self.moduleLoad(await modules.load(folder: folder))
            },
            open: { modules.openPanels(of: $0) },
            reload: { Self.reloadText(await modules.reload($0)) },
            remove: { modules.remove($0) }, checkFolders: { await modules.checkFolders() },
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
            installed: { Self.installedRows(installed, hub: modules, home: home) },
            installFromFolder: { [weak self] in
                guard let installed else { return .cancelled }
                let folder = await self?.pickModuleFolder(
                    message: ModulesRows.installPickerMessage,
                    button: ModulesRows.installPickerButton)
                guard let folder else { return .cancelled }
                return Self.installLoad(await installed.installFromFolder(folder))
            },
            installFromGitHub: { [weak self] in
                guard let self, let installed else { return .cancelled }
                return await installFromGitHub(installed)
            },
            update: { await installed?.update($0)?.text },
            goBack: { await installed?.goBack($0)?.text },
            checkForUpdates: { await installed?.checkForUpdates() },
            setSampleData: { modules.setSampleData($1, for: $0) },
            chooseChannels: { _ = core?.chooseChannels(for: $0) },
            slack: Self.slackLinks(slackAccount))
    }

    // The folder picker for Load from folder… and Install from folder…, with the message and
    // button of each: the system's picker as a sheet on the window, unless a test has set its
    // own. nil when the user cancels.
    private func pickModuleFolder(message: String, button: String) async -> URL? {
        if let pickFolder { return await pickFolder(message, button) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = message
        panel.prompt = button
        guard await panel.beginSheetModal(for: settingsSheetWindow) == .OK else { return nil }
        return panel.url
    }

    // Open the release notes dialog (Updates in Settings, and the test port).
    @discardableResult
    public func openReleaseNotes() -> Bool {
        leaveSettings()
        return releaseNotes.open(in: dialogs)
    }

    // MARK: - The animated background

    // The key state of the window: the background moves only in the key window, a drag turns
    // the cursor rects on again when the window stops being the key window, the key window
    // lets a warning of Live details read again, and the hub tells the module of the focused
    // panel again when the window comes back. A headless window never changes its key state, so
    // the hub keeps taking it as key.
    private func keyChanged(_ key: Bool) {
        windowKey = key
        if key { reviewFront(false) }
        if !key { canvas.windowResignedKey() }
        // A warning of Live details can read again when the window gets the focus.
        if key { live.windowFocused() }
        updateMotion()
        modules.windowKey(key)
    }

    private func reduceMotionChanged() {
        motion?.setReduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        updateMotion()
    }

    // The fields move only with the setting on, an active window and no reduced motion. A
    // headless window counts as focused and visible.
    private func updateMotion() {
        guard var next = motion else { return }
        #if DEBUG
        let focused = benchMotion ?? windowFocused
        #else
        let focused = windowFocused
        #endif
        let visible = WindowShow.seenVisible(windowVisible, headless: headless)
        next.setWindowActive(BackgroundMotion.windowActive(focused: focused, visible: visible))
        motion = next
        content.background.apply(next)
    }

    #if DEBUG
    // MARK: - The debug bench

    // The PTY manager of the chats, after the services found claude. The bench checks its claude.
    public var ptys: PTYManager? { services.ptys }

    // The phase of the background motion (moving, paused or still), or none before the settings
    // open. The test port shows it, so a bench run shows that the background moves.
    public var backgroundPhase: String { motion.map { "\($0.phase)" } ?? "none" }

    // The parts of the window for a run of the debug bench: the window, the canvas, the layout, the
    // chats, the PTY manager, the session IDs of the rows (sorted) and the motion of the
    // background.
    public func benchStage() -> BenchStage {
        BenchStage(
            window: window.window, canvas: canvas, layout: layout, chats: chats,
            ptys: { [weak services] in services?.ptys },
            sessionIds: { [weak services] in
                Set((services?.sessions.rows ?? []).map(\.sessionId)).sorted()
            },
            setMotion: { [weak self] motion in
                self?.benchMotion = motion
                self?.updateMotion()
            })
    }

    // MARK: - The test port

    // The Overview panels of the layout for the state of the test port, in the order of the
    // frames: for each panel, its ID, the ID of the active tab, the sort column and its
    // direction, and the rows of the active tab in view order (the ID and the name of each row).
    public var overviewsState: JSONValue {
        let panels = layout.layout.frames.flatMap(\.panels).filter { $0.kind == .overview }
        return .array(
            panels.map { panel in
                let tab = overviews.config(panel).activeTab
                let rows = overviews.viewRows(panel).map { row -> JSONValue in
                    ["id": .string(row.sessionId), "name": .string(row.name)]
                }
                return [
                    "panel": .string(panel.text), "tab": .string(tab.id),
                    "sort": .string(tab.sort.column.rawValue),
                    "desc": .bool(tab.sort.descending), "rows": .array(rows),
                ]
            })
    }

    // The report of the import of this start for the state of the test port: the fields of the
    // marker file with no version. null when no import ran.
    public var importState: JSONValue {
        guard let report = services.importReport else { return .null }
        return [
            "at": .int(report.at), "imported": .array(report.imported.map(JSONValue.string)),
            "kept": .array(report.kept.map(JSONValue.string)),
            "skipped": .object(report.skipped.mapValues(JSONValue.string)),
        ]
    }

    // The saved settings for the state of the test port: the fields of settings.json. null
    // before the settings store opens.
    public var settingsState: JSONValue {
        guard let settings = services.settings?.settings,
            let fields = SettingsPatch.fields(of: settings)
        else { return .null }
        return .object(fields)
    }

    // The status of Live details for the state of the test port, as the live model has it: the
    // fields of LiveStatus. null before the first read.
    public var liveDetailsState: JSONValue {
        guard let status = live.status else { return .null }
        return [
            "plugin": .string(status.plugin.rawValue), "modCurrent": .bool(status.modCurrent),
            "oldInstall": .bool(status.oldInstall), "listening": .bool(status.listening),
            "liveSessions": .int(status.liveSessions),
            "claudeVersion": status.claudeVersion.map(JSONValue.string) ?? .null,
            "versionOk": .bool(status.versionOk),
            "error": status.error.map(JSONValue.string) ?? .null,
        ]
    }

    // The status of the skills for the state of the test port, as the live model has it: the
    // plugin, folderCurrent, the names of the skills and the error. null before the first read.
    public var skillsPluginState: JSONValue {
        guard let status = live.skillsStatus else { return .null }
        return [
            "plugin": .string(status.plugin.rawValue), "folderCurrent": .bool(status.folderCurrent),
            "skills": .array(status.skills.map { .string($0.name) }),
            "error": status.error.map(JSONValue.string) ?? .null,
        ]
    }

    // The rows of the session list for the state of the test port, in the order of the list: the
    // session ID, the state, the pid or null, and listed (SessionRow.listedActive).
    public var sessionsState: JSONValue {
        .array(
            services.sessions.rows.map { row -> JSONValue in
                [
                    "id": .string(row.sessionId), "state": .string("\(row.state)"),
                    "pid": row.pid.map { .int(Int($0)) } ?? .null,
                    "listed": .bool(row.listedActive),
                ]
            })
    }

    // Run the session command Resume on the row of the session for the test port, as the Resume
    // action does. The result is nil when the resume worked, else the text of the refusal.
    public func resumeSession(_ sessionId: String) async -> String? {
        guard let actions = services.actions else { return ActionRefusal.claudeNotFound.message }
        do throws(ActionRefusal) {
            _ = try await actions.run(.resume(sessionId))
            return nil
        } catch {
            return error.message
        }
    }

    // Run an action of Live details (skills false) or of the skills (skills true) for the test
    // port, as the button of its section does, but with no confirm for Remove. The result is nil
    // when the action worked, else the text of the failure.
    public func runPluginAction(_ action: LiveAction, skills: Bool) async -> String? {
        await live.runAction(action, skills ? .skills : .live)?.message
    }

    // Change the settings with the patch of a request of the test port, in one edit of the
    // settings store (SettingsPatch). The result is nil when the edit saved, else the reason
    // for the answer. A refused patch changes nothing.
    public func changeSettings(_ patch: [String: JSONValue]) async -> String? {
        do throws(SettingsPatchRefusal) {
            guard let store = services.settings else { throw .notOpen }
            let change = try SettingsPatch(patch, settings: store.settings)
            do throws(SettingsError) {
                try await store.edit { change.apply(to: &$0) }
            } catch {
                throw .notSaved(error)
            }
            return nil
        } catch {
            return error.message
        }
    }

    // The Event log for the state of the test port: the number of entries and the texts of the
    // newest 5 (TestPortMessage.events).
    public var eventsState: JSONValue { TestPortMessage.events(services.eventLog.entries) }

    // The Usage HUD for the state of the test port: the bars and the source line of now. The
    // values hold no token.
    public var usageState: JSONValue {
        let view = UsageView.of(
            services.registry?.usage, now: services.now().millisecondsSince1970,
            account: services.poller?.value, zone: .autoupdatingCurrent)
        return TestPortMessage.usage(bars: view.bars, source: view.source.sentence)
    }

    // The Reviews panel: the rows of both tabs, the consent of the automatic rounds and the
    // problem line (TestPortMessage.reviews).
    public var reviewsState: JSONValue {
        let snapshot = ReviewsParts.snapshot(
            settings: services.settings?.settings, parts: services.reviews,
            claudeMissing: services.sessions.status == .claudeNotFound)
        let parts = services.reviews
        return TestPortMessage.reviews(
            snapshot, consent: parts?.autoFixConsent, round: { parts?.round(of: $0) })
    }

    // The rows that the Watchlist shows, in watch order, or null while it is in no frame.
    public var watchlistState: JSONValue {
        guard let panel = watchlist.shown else { return .null }
        return TestPortMessage.rows(panel.input?.rows ?? [])
    }

    // The release notes dialog: null while it does not show (ReleaseNotesHost.testPortState).
    public var releaseNotesState: JSONValue { releaseNotes.testPortState(of: dialogs) }

    // The Daily update: null with no service (DailyUpdateHost.testPortState).
    public var dailyUpdateState: JSONValue { dailyUpdate.testPortState }

    // The level of the Performance monitor and its number of reasons.
    public var performanceState: JSONValue { performance.testPortState }

    // The daily op of the test port (DailyUpdateHost.testPortOp).
    public func runDailyTest(_ action: TestDailyAction) -> String? {
        dailyUpdate.testPortOp(action)
    }

    // The PR line of each Show Info panel in a frame: the panel ID and the PR
    // (TestPortMessage.pr).
    public var showInfoState: JSONValue {
        .array(
            showInfo.models.map { model in
                [
                    "panel": .string(PanelID.showInfo(model.session).text),
                    "pr": TestPortMessage.pr(model.pr),
                ]
            })
    }

    // Why the test port cannot sort an Overview. The message is the error text of the answer.
    public enum OverviewSortRefusal: Error, Equatable {
        // The panel is not an Overview in a frame.
        case notOpen
        // The active tab hides the column, so its header is not there to click.
        case hiddenColumn

        public var message: String {
            switch self {
            case .notOpen: "the Overview is not open"
            case .hiddenColumn: "the column is not visible in the active tab"
            }
        }
    }

    // Sort the active tab of the Overview panel by the column, as a click on its header does: a
    // new column sorts in its first direction, and the sort column changes its direction. A
    // panel that is not in a frame, or a column that the active tab hides, gives a refusal and
    // changes nothing.
    public func sortOverview(
        _ panel: PanelID, by column: OverviewColumn
    ) throws(OverviewSortRefusal) {
        guard panel.kind == .overview, overviews.isOpen(panel) else { throw .notOpen }
        let tab = overviews.config(panel).activeTab
        guard tab.columns.contains(column) else { throw .hiddenColumn }
        overviews.update(panel, .sortBy(tab.id, column))
    }

    // The session actions for the state of the test port: the selected ID, the notice line and
    // the error line of the runner, whether a dialog shows, and the IDs of the rows with an
    // action that did not end, in the order of the rows. Before the runner, the lines are null
    // and no row runs.
    public var actionsState: [String: JSONValue] {
        let rows = services.registry?.rows ?? []
        let running = runner.map { runner in rows.filter { runner.isRunning($0.sessionId) } } ?? []
        return [
            "selected": selection.selectedId.map(JSONValue.string) ?? .null,
            "notice": runner?.notice.map(JSONValue.string) ?? .null,
            "error": runner?.error.map(JSONValue.string) ?? .null,
            "dialog": .bool(dialogs.isOpen),
            "running": .array(running.map { .string($0.sessionId) }),
        ]
    }

    // Run the action of a request of the test port, with the answers to its dialogs
    // (TestActionDriver). The result is nil at the end of the run, else the reason for the
    // answer.
    public func runTestAction(_ action: TestAction) async -> String? {
        guard let runner else { return "the session actions need claude" }
        return await TestActionDriver.run(action, on: runner, clock: services.clock)
    }

    // Type the text into the session, as the send box does. The result is nil at the end of the
    // send, else the reason for the answer.
    public func sendTestText(_ session: SessionID, _ text: String) async -> String? {
        guard let runner else { return "the session actions need claude" }
        return await TestActionDriver.send(text, to: session, on: runner)
    }

    // Opens Settings at the page with this ID, for the screenshot copy. nil once it shows, else
    // why not.
    public func openTestSection(_ id: String) -> String? {
        guard let page = SettingsPage(rawValue: id) else { return "there's no such section" }
        guard let model = settingsModel else { return "the settings haven't opened yet" }
        model.open(SettingsTarget(page))
        guard model.navigator.page == page else {
            return "Settings didn't open, as a save is under way"
        }
        return nil
    }

    // Makes the window width by height points with its top left corner where it was, moved in
    // as far as it takes to stay on its screen (TestPortMessage.windowFrame), for the
    // screenshot copy. nil once it's that size, else why not.
    public func sizeTestWindow(width: Int, height: Int) -> String? {
        let shown = window.window
        guard let screen = shown.screen ?? NSScreen.main else {
            return "the window isn't on a screen"
        }
        let bounds = { (rect: NSRect) in
            WindowBounds(
                x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width),
                height: Double(rect.height))
        }
        guard
            let frame = TestPortMessage.windowFrame(
                width: width, height: height, current: bounds(shown.frame),
                visible: bounds(screen.visibleFrame))
        else { return "the window can't be \(width) by \(height) points on its screen" }
        shown.setFrame(
            NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
            display: true)
        return nil
    }

    // Moves and sizes the frame that holds the panel, as a drag would, for the screenshot copy.
    // The layout keeps the frame inside the canvas, so a rect bigger than it fills it. nil once
    // it's done, else why not.
    public func setTestFrame(_ panel: PanelID, _ rect: LayoutRect) -> String? {
        guard let frame = layout.layout.frame(of: panel) else { return "the panel isn't open" }
        guard !frame.locked, !frame.minimised else { return "the panel's frame can't move" }
        layout.apply(.setRect(frame.id, rect))
        return nil
    }
    #endif
}
