// The review window (docs/behaviour/review-window.md): an ordinary Mac window beside Bifrost's main
// one, with its own bar, panels and keys. The main window's key filter never sees one of its
// events. What you type only reaches a session while the one in here has the focus, and then all
// of it does (ReviewNSWindow).
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLook
import BifrostReviews
import BifrostWindows
import SwiftUI

// What a row of the Reviews panel, or an alert, opens the window at: the agent's review, what you
// wrote, what the agent asks and has ready on a pull request of yours, or the sheet that merges it.
package enum ReviewPlace: Sendable, Equatable { case findings, text, proposals, merge }

@MainActor
public final class ReviewWindow: NSObject, NSWindowDelegate {
    package static let minSize = NSSize(width: 900, height: 560)

    package let window: ReviewNSWindow
    package let page: ReviewPage
    let split: ReviewSplit
    private let showKind: WindowShow.Show
    // How the window comes to the screen. A test replaces it, so it never does.
    package var present: @MainActor (NSWindow, WindowShow.Show) -> Void = ShellWindow.presentWindow
    // It became the window in front, or stopped being it.
    package var onKey: @MainActor (Bool) -> Void = { _ in }
    // It closed. The shell lets go of it then, with everything in it.
    package var onClose: @MainActor () -> Void = {}
    // How a sheet comes over the window, and goes. A test replaces both, so none ever shows.
    package var showSheet: @MainActor (NSViewController) -> Void = { _ in }
    package var closeSheet: @MainActor (NSViewController) -> Void = { _ in }
    package private(set) var sheet: NSViewController?
    // Also one that a page put up itself.
    var hasSheet: Bool { sheet != nil || window.attachedSheet != nil }
    // What the sheet submits, while that one is up.
    package private(set) var submission: SubmitModel?
    // The sheet waits for what it's about. A test waits for it as well.
    package private(set) var submitting: Task<Void, Never>?
    // The sheet of Update branch, and its first read. A test waits for that.
    package private(set) var update: UpdateModel?
    package private(set) var updating: Task<Void, Never>?
    // The same for the sheet of Ready for review, and for the one of Merge.
    package private(set) var ready: ReadyModel?
    package private(set) var readyRead: Task<Void, Never>?
    package internal(set) var merge: MergeModel?
    package internal(set) var mergeRead: Task<Void, Never>?
    // What the sheet of Apply all sends, while that one is up.
    package private(set) var applyAll: ApplyAllModel?
    private var follow: Task<Void, Never>?
    private var isShown = false
    // When the last key came that was still meant for a session that has ended.
    var strayKey: TimeInterval?
    // macOS can offer a key with Cmd to a window that isn't in front. A test has none that is.
    lazy var hasKeys: () -> Bool = { [window] in window.isKeyWindow }

    // remembers: macOS keeps the frame, the dividers and the folds in the app's own defaults.
    package init(page: ReviewPage, show: WindowShow.Show, remembers: Bool) {
        self.page = page
        showKind = show
        split = ReviewSplit(page: page, remembers: remembers)
        window = ReviewNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        // It doesn't open by itself at a start.
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenPrimary
        window.minSize = Self.minSize
        window.backgroundColor = SoftLook.page.nsColor
        // Bifrost is dark, whatever the Mac is.
        window.appearance = NSAppearance(named: .darkAqua)
        // Before the content, as the first view that asks for an undo manager would otherwise get
        // one of the window's own, and the window keeps that.
        window.delegate = self
        window.contentViewController = split
        // The bar is Bifrost's own. The empty toolbar is only there for macOS to put the window's
        // three buttons in the middle of it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbar = NSToolbar(identifier: "review-window")
        window.toolbarStyle = .unifiedCompact
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.center()
        if remembers { window.setFrameAutosaveName("review-window") }
        page.sheetRoom.follow(window.frame.size)
        window.onKey = { [weak self] in self?.took($0) ?? false }
        window.onSend = { [weak self] in self?.sendsExplain() ?? false }
        window.onClick = { [weak self] in self?.strayKey = nil }
        split.onSessionEnded = { [weak self] in
            self?.strayKey = ProcessInfo.processInfo.systemUptime
        }
        split.bar.run = { [weak self] in self?.run($0) }
        split.bar.addNote = { [weak self] in self?.addNote() }
        split.bar.doubleClicked = { [weak self] in self?.doubleClicked() }
        page.submitReview = { [weak self] in self?.run(.submit) }
        page.requestReview = { [weak self] in self?.run(.requestReview) }
        showSheet = { [split] in split.presentAsSheet($0) }
        closeSheet = { [split] in split.dismiss($0) }
        page.applyAll = { [weak self] in self?.showApplyAll() }
        page.updateBranch = { [weak self] in self?.run(.updateBranch) }
        page.makeReady = { [weak self] in self?.makeReady() }
        page.mergePR = { [weak self] in self?.showMerge($0) }
        page.showSession = { [weak self] in self?.refresh() }
        page.focusSession = { [weak split] in split?.session.pane.focus() }
        window.dictationKey = { [page] in page.links.seat?.dictationKey() }
        refresh()
        // The title and the picked view follow the page. The list follows it by itself.
        let changes = Observations { [page] in Seen(page) }
        follow = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
    }

    isolated deinit { follow?.cancel() }

    private struct Seen: Sendable, Equatable {
        var pr: PRKey?
        var session: SessionID?
        var title: String?
        var section: ReviewSection
        var showsPage: Bool
        var showsTable: Bool
        var isSideBySide: Bool
        // Something can be opened, now that the list is there.
        var hasRows: Bool
        var lastPoll: Date?
        var account: String?

        @MainActor
        init(_ page: ReviewPage) {
            pr = page.pr
            session = page.session?.id
            title = page.row?.title
            section = page.section
            showsPage = page.isPageOpen
            showsTable = page.showsTable
            isSideBySide = page.files.choices.sideBySide
            let list = page.list
            hasRows = !list.queue.rows.isEmpty
            lastPoll = list.lastPoll
            account = list.account
        }
    }

    // Brings the window up from a row of the Reviews panel, with what you clicked there in view.
    package func show(_ pr: PRKey, at place: ReviewPlace) {
        open(pr)
        page.section = .overview
        switch place {
        case .findings: page.showInFeedback(.findings)
        // The page has it all when the pull request isn't in the list.
        case .text where page.row != nil: page.showWritten()
        case .text, .merge: break
        case .proposals: page.showProposals()
        }
        show(pr)
        // A sheet needs its window up first.
        if place == .merge { showMerge(pr) }
    }

    // Brings the window up, on the pull request it's given.
    package func show(_ pr: PRKey? = nil) {
        let isNew = !isShown
        isShown = true
        if let pr { open(pr) }
        page.openFirst()
        page.start()
        // It comes up as it's going to be, and not with what was there before.
        refresh()
        if window.isMiniaturized, showKind == .normal { window.deminiaturize(nil) }
        present(window, showKind)
        // macOS gives a new window's focus to its first text box, the search, and the first key you
        // press would be typed into it.
        if isNew { window.makeFirstResponder(nil) }
    }

    // A sheet is about the pull request it was opened on, so it closes before another one shows.
    // Submit would otherwise list this one's comments and send the other one's.
    func open(_ pr: PRKey) {
        if pr != page.pr { endSheet() }
        page.open(pr)
    }

    private func refresh() {
        if isShown {
            page.openFirst()
            page.facts.follow()
            page.proposals.renew()
        }
        let seen = Seen(page)
        // It isn't drawn, but it's what the Window menu and the Dock list it by.
        window.title = ReviewWindowText.title(
            seen.title, number: seen.pr.map { "\($0.repo.name) #\($0.number)" })
        split.content.show(seen.section, isPage: seen.showsPage)
        split.main.show(table: seen.showsTable)
        split.arrange()
    }

    // What the Mac does at a double-click on a title bar, as you've set it there.
    private func doubleClicked() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": window.performMiniaturize(nil)
        default: window.performZoom(nil)
        }
    }

    // MARK: - What it does

    package var menuState: ReviewMenuState {
        var on: Set<ReviewCommand> = []
        if page.pr != nil {
            switch page.section {
            case .overview: on.insert(.overview)
            case .feedback: on.insert(.feedback)
            case .files: on.insert(.files)
            case .checks: on.insert(.checks)
            }
        }
        if !split.listItem.isCollapsed { on.insert(.pullRequests) }
        if page.showsTable { on.insert(.allPullRequests) }
        if !split.notesItem.isCollapsed { on.insert(.notes) }
        var off: Set<ReviewCommand> = []
        if page.pr == nil { off = [.overview, .feedback, .files, .checks, .notes] }
        // The one that's open is behind the table, where you can't see what you'd act on.
        if page.showsTable {
            off.formUnion([
                .pullRequests, .submit, .requestReview, .updateBranch, .openOnGitHub,
            ])
        }
        // With nothing open it's up already, and there's nothing to go back to.
        if page.pr == nil || page.list.queue.rows.isEmpty { off.insert(.allPullRequests) }
        if page.pr == nil || page.links.openOnGitHub == nil { off.insert(.openOnGitHub) }
        if !page.canExplain { off.insert(.explain) }
        if page.showsTable || page.walk.stops.isEmpty {
            off.formUnion([.previousStop, .nextStop])
        }
        var why: [ReviewCommand: String] = [:]
        if let hold = page.whyNoSubmit {
            off.insert(.submit)
            why[.submit] = hold
        }
        if let hold = page.askOffer.why {
            off.insert(.requestReview)
            why[.requestReview] = hold
        }
        if page.branchOffer != .offered {
            off.insert(.updateBranch)
            why[.updateBranch] = page.branchOffer?.why
        }
        // The panel at the right is only there beside the code.
        if page.showsTable || !(page.showsFiles || page.steps.isOpen) { off.insert(.notes) }
        if page.pr != nil, page.showsFiles {
            if !split.content.files.listItem.isCollapsed { on.insert(.fileList) }
        } else {
            off.insert(.fileList)
        }
        if split.isCodeOnly { on.insert(.codeOnly) }
        if page.pr == nil || page.showsTable || !(page.showsFiles || page.isPageOpen) {
            off.insert(.codeOnly)
        }
        let files = page.files
        if page.pr == nil || !page.showsFiles || files.changes != .shown {
            off.formUnion(ReviewCommand.allCases.filter(\.isOfFiles))
            if page.steps.isOpen, !page.showsTable {
                off.subtract([.previousFile, .nextFile, .previousCommit, .nextCommit, .sideBySide])
                if files.choices.sideBySide { on.insert(.sideBySide) }
                for command in ReviewCommand.allCases where command.isOfWhole {
                    why[command] = CommitText.isOpen
                }
            }
        } else {
            if files.choices.sideBySide { on.insert(.sideBySide) }
            if files.hidesViewed { on.insert(.hideViewed) }
            if files.isSince { on.insert(.sinceReview) }
            if !files.isSince, !files.canCompareWithReview { off.insert(.sinceReview) }
            let row = files.current.flatMap(files.row)
            if row?.viewed == .yes { on.insert(.toggleViewed) }
            if row == nil { off.formUnion([.viewed, .toggleViewed]) }
            if files.finder.find == nil { off.formUnion([.nextMatch, .previousMatch]) }
        }
        let stepsTalks = page.stepsTalks
        if stepsTalks { off.subtract([.previousFile, .nextFile]) }
        if page.steps.neighbour(-1) == nil { off.insert(.previousCommit) }
        if page.steps.neighbour(1) == nil { off.insert(.nextCommit) }
        if page.list.phase != .on || page.list.isRefreshing { off.insert(.refresh) }
        return ReviewMenuState(
            on: on, off: off, why: why, isFullScreen: window.styleMask.contains(.fullScreen),
            hasSheet: hasSheet, stepsTalks: stepsTalks)
    }

    package func run(_ command: ReviewCommand) {
        if page.steps.isOpen, !page.showsTable, !hasSheet, command.isOfWhole {
            return page.steps.refuse()
        }
        guard menuState.can(command) else { return }
        switch command {
        case .overview: go(to: .overview)
        case .feedback: go(to: .feedback)
        case .files: go(to: .files)
        case .checks: go(to: .checks)
        case .pullRequests: split.toggle(split.listItem)
        case .allPullRequests: page.wantsTable.toggle()
        case .fileList: split.toggle(split.content.files.listItem)
        case .notes: split.toggle(split.notesItem)
        case .codeOnly: split.toggleCodeOnly()
        case .previousPullRequest: step(-1)
        case .nextPullRequest: step(1)
        case .search: split.focusSearch()
        case .refresh: page.links.run(.refresh)
        case .previousFile: nextFile(-1)
        case .nextFile: nextFile(1)
        case .previousCommit: nextCommit(-1)
        case .nextCommit: nextCommit(1)
        case .previousStop: page.goToStop(-1)
        case .nextStop: page.goToStop(1)
        case .previousChange: page.files.nextChange(-1)
        case .nextChange: page.files.nextChange(1)
        case .viewed: page.files.markAndGoOn()
        case .toggleViewed:
            if let file = page.files.current { page.files.toggleViewed(file, goes: true) }
        case .hideViewed: page.files.hidesViewed.toggle()
        case .sinceReview: page.files.toggleScope()
        case .sideBySide: page.files.choices.sideBySide.toggle()
        case .find: page.files.finder.open()
        case .nextMatch: page.files.finder.nextMatch(1)
        case .previousMatch: page.files.finder.nextMatch(-1)
        case .comment: page.writing.comment()
        case .note: page.notes.write()
        case .explain: page.explainLines()
        case .reply: page.writing.reply()
        case .submit: submit()
        case .requestReview: submit(toAsk: true)
        case .updateBranch: updateBranch()
        case .openOnGitHub:
            if let pr = page.pr { page.links.openOnGitHub?(pr) }
        case .shortcuts: showShortcuts()
        }
        refresh()
    }

    private func step(_ step: Int) {
        if let pr = page.neighbour(step) { page.open(pr) }
    }

    private func nextFile(_ step: Int) {
        if page.stepsTalks { return page.stepTalk(step) }
        if page.steps.isOpen { page.steps.code.nextFile(step) } else { page.files.nextFile(step) }
    }

    private func nextCommit(_ step: Int) {
        if let next = page.steps.neighbour(step) { page.show(commit: next) }
    }

    private func go(to section: ReviewSection) {
        page.wantsTable = false
        page.section = section
    }

    // An action of the menu bar while this window is in front. False for one that isn't its own.
    package func run(_ action: MenuItemModel.Action) -> Bool {
        switch action {
        case .closePanel: closeFront()
        case .toggleFullScreen: window.toggleFullScreen(nil)
        case .zoom(let step): page.zoom(step)
        case .minimize: window.performMiniaturize(nil)
        case .zoomWindow: window.performZoom(nil)
        case .review(let command): run(command)
        case .mode: break
        default: return false
        }
        return true
    }

    // Cmd+W closes what's in front: a sheet first, then the window.
    private func closeFront() {
        if sheet == nil { window.performClose(nil) } else { endSheet() }
    }

    func put(_ content: some View) {
        let sheet = NSHostingController(rootView: content.environment(page.sheetRoom))
        self.sheet = sheet
        showSheet(sheet)
    }

    func endSheet() {
        guard let sheet else { return }
        self.sheet = nil
        // Closing it takes back a click that still waits for its turn.
        submission?.stopWaiting()
        if submission?.hasAsked == true { page.facts.read() }
        submission = nil
        update?.closed()
        update = nil
        ready?.closed()
        ready = nil
        merge?.closed()
        merge = nil
        // One that runs goes on, and each item says on the page how it went.
        applyAll = nil
        closeSheet(sheet)
        refresh()
    }

    // Where you are while Submit waits.
    private struct Spot: Equatable {
        var section: ReviewSection
        var isPageOpen: Bool
        var showsTable: Bool
        // What you're typing in, and the box that's opening.
        var box: ObjectIdentifier?
        var opening: UUID?
    }

    private var spot: Spot {
        let box = isTyping || window.chat != nil ? window.firstResponder : nil
        return Spot(
            section: page.section, isPageOpen: page.isPageOpen, showsTable: page.showsTable,
            box: box.map { ObjectIdentifier($0) }, opening: page.writing.focus)
    }

    // You've gone on with something else since, and the sheet would come up over that.
    private func hasMoved(since old: Spot) -> Bool {
        let now = spot
        if now.box != nil, now.box != old.box { return true }
        if now.opening != nil, now.opening != old.opening { return true }
        return now.section != old.section || now.isPageOpen != old.isPageOpen
            || now.showsTable != old.showsTable
    }

    // Opens the sheet once the comparison and the conversations are there. When one of them can't
    // be had, you go to where it says why.
    private func submit(toAsk: Bool = false) {
        guard let pr = page.pr, !hasSheet else { return }
        submitting?.cancel()
        // Somebody's asked about the newest commit, also when Files is still at an older one.
        if toAsk, page.files.changes == .shown,
            page.files.now?.head != page.facts.talk?.value?.headSHA
        {
            page.files.load(latest: true)
            go(to: .files)
        }
        submitting = Task { [weak self, page] in
            // It can take a while, and there you see how it goes.
            if page.files.changes != .shown { self?.go(to: .files) }
            if page.files.changes == .failed { page.files.load() }
            let start = self?.spot
            // Another scope starts another one in its place.
            var done: Task<Void, Never>?
            while let loading = page.files.loading, loading != done {
                await loading.value
                done = loading
            }
            await page.facts.talkRead?.value
            guard !Task.isCancelled, let self, let start, page.pr == pr, !hasSheet,
                !hasMoved(since: start)
            else { return }
            guard let model = page.submission() else {
                return go(to: page.files.changes == .shown ? .overview : .files)
            }
            model.isToAsk = toAsk
            model.sent = { [weak self, weak model] in
                // It can be another one by now.
                if let self, submission === model { endSheet() }
            }
            submission = model
            page.writing.closeSummary()
            put(SubmitView(model: model, page: page) { [weak self] in self?.endSheet() })
        }
    }

    private func updateBranch() {
        guard let pr = page.pr, !hasSheet, let flow = page.links.updater?() else { return }
        let model = UpdateModel(pr: pr, flow: flow)
        update = model
        updating = Task { await model.open() }
        put(UpdateSheet(model: model, page: page) { [weak self] in self?.endSheet() })
    }

    private func makeReady() {
        guard let pr = page.pr, !hasSheet, let changes = page.links.ownChanges?() else { return }
        let model = ReadyModel(pr: pr, known: page.ready.draft, changes: changes)
        ready = model
        model.made = { [weak self, weak model] in
            // It can be another one by now.
            if let self, ready === model { endSheet() }
        }
        readyRead = Task { await model.open() }
        put(
            ReadySheet(model: model, account: page.list.account) { [weak self] in
                self?.endSheet()
            })
    }

    // Only a click on the agent's card gets here.
    private func showApplyAll() {
        guard !hasSheet, let model = ApplyAllModel(page: page) else { return }
        applyAll = model
        model.finished = { [weak self, weak model] in
            // It can be another one by now.
            if let self, applyAll === model { endSheet() }
        }
        put(
            ApplyAllSheet(model: model, page: page) { [weak self, page] item in
                self?.endSheet()
                if let item { page.show(card: item) }
            })
    }

    // About the whole pull request. In Files the panel has the notes, and anywhere else Feedback.
    private func addNote() {
        guard page.pr != nil, !page.showsTable, !hasSheet else { return }
        guard page.showsFiles else {
            // It goes there first, as a box only takes the keyboard where you can see it.
            page.go(.notes)
            return page.notes.writeOnAll(in: .feedback)
        }
        page.notes.writeOnAll(in: .panel)
        page.panelTab = .mine
        if split.notesItem.isCollapsed { split.toggle(split.notesItem) }
    }

    private func showShortcuts() {
        put(ShortcutsView(explains: page.canExplain) { [weak self] in self?.endSheet() })
    }

    // MARK: - The keys

    // A key press that's the window's own. While somebody types, or a sheet is over it, none is.
    private func took(_ event: NSEvent) -> Bool {
        guard !hasSheet, !isTyping,
            let key = KeyEvent(event, isComposing: false)
        else { return false }
        // You were typing to a session that has ended, and the rest of that sentence isn't for the
        // window. It ends when you stop for a second, or click.
        if let last = strayKey, key.modifiers.isDisjoint(with: [.command, .control]) {
            if event.timestamp - last < 1 {
                strayKey = event.timestamp
                return true
            }
            strayKey = nil
        }
        // A box is opening, and what you type already is meant for that.
        let isOpening = page.writing.focus != nil || page.fixes.focus != nil
        if isOpening, key.modifiers.isDisjoint(with: [.command, .control]) {
            if key.key == .named(.escape) {
                page.writing.dropFocus()
                page.fixes.dropFocus()
            }
            return true
        }
        // From nowhere in particular Tab goes to what the agent asks.
        if key.key == .named(.tab), key.modifiers.isEmpty, window.firstResponder === window,
            let first = window.contentView.map(KeyTargetView.all)?.first
        {
            return window.makeFirstResponder(first)
        }
        if key.key == .named(.escape), page.showsTable, page.pr != nil {
            page.wantsTable = false
            refresh()
            return true
        }
        if key.key == .named(.escape), page.isPageOpen {
            page.closePage()
            return true
        }
        if key.key == .named(.escape), page.showsFiles,
            let code = split.content.files.code?.enclosingScrollView as? CodeView,
            code.closeMenu()
        {
            return true
        }
        if key.key == .named(.escape), page.writing.refused != nil {
            page.writing.dismissRefusal()
            return true
        }
        if key.key == .named(.escape), page.showsFiles, page.files.finder.find != nil {
            page.files.finder.close()
            return true
        }
        if key.key == .named(.escape), page.showsFiles, isInCode,
            page.links.explain?.card != nil
        {
            page.closeExplain()
            return true
        }
        if key.key == .named(.escape), split.isCodeOnly {
            split.toggleCodeOnly()
            return true
        }
        guard let command = ReviewCommand.of(key), command != .explain || page.canExplain
        else { return false }
        if !key.isRepeat || command.repeats { run(command) }
        return true
    }

    // Cmd+Return. In a box it's the box's.
    private func sendsExplain() -> Bool {
        guard hasKeys(), !hasSheet, !isTyping, window.chat == nil,
            page.writing.focus == nil
        else { return false }
        return page.sendExplain(
            in: split.content.files.code?.enclosingScrollView as? CodeView)
    }

    // The focus is in the code, or in a card there.
    private var isInCode: Bool {
        guard let code = split.content.files.code, let view = window.firstResponder as? NSView
        else { return false }
        return view.isDescendant(of: code)
    }

    private var isTyping: Bool {
        guard let text = window.firstResponder as? NSTextView else { return false }
        return text.isEditable || text.hasMarkedText()
    }

    // MARK: - The window

    // Cmd+Z takes back what you've marked. A text box keeps its own.
    public func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        page.files.undo
    }

    public func windowDidResize(_ notification: Notification) {
        page.sheetRoom.follow(window.frame.size)
        split.windowResized()
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        split.bar.isFullScreen = true
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        split.bar.isFullScreen = false
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        page.isFront = true
        onKey(true)
    }

    // With a sheet over it, it's still the window in front.
    public func windowDidResignKey(_ notification: Notification) {
        guard !hasSheet else { return }
        page.isFront = false
        onKey(false)
    }

    public func windowWillClose(_ notification: Notification) {
        // macOS remembers what you chose, and not what there was room for.
        split.restore()
        submitting?.cancel()
        page.stop()
        follow?.cancel()
        onClose()
    }
}

// The window itself. It takes its own keys before a view does, as a table or the code would
// otherwise swallow a letter. While the session has the focus the keys are the session's, and only
// the menu bar still has its own.
package final class ReviewNSWindow: NSWindow {
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onSend: () -> Bool = { false }
    var onClick: () -> Void = {}
    var dictationKey: () -> KeyCode? = { nil }

    // The session, while the focus is in there.
    var chat: (any ChatKeyTarget)? { KeyFocus(firstResponder, in: self).chat }

    // Where macOS asks for a key with Cmd first.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, event.specialKey == .carriageReturn, !event.isARepeat, onSend() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override package func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onClick() }
        if [.keyDown, .keyUp, .flagsChanged].contains(event.type), let chat {
            // A key alone, such as Shift, goes on to the terminal as well.
            if let key = KeyEvent(event, isComposing: chat.isComposing),
                chat.chatKey(key, dictationKey: dictationKey()), event.type != .flagsChanged
            {
                return
            }
        } else if event.type == .keyDown, onKey(event) {
            return
        }
        super.sendEvent(event)
    }

    // A key that nothing here uses does nothing, as in the main window. AppKit would play the alert
    // sound.
    override package func noResponder(for eventSelector: Selector) {}

    // A chat stops listening when it loses the keys, so it hears of each change.
    @discardableResult
    override package func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let before = chat
        let done = super.makeFirstResponder(responder)
        let now = chat
        if before !== now {
            before?.chatFocus(false, dictationKey: dictationKey())
            now?.chatFocus(true, dictationKey: dictationKey())
        }
        return done
    }

    override package func becomeKey() {
        super.becomeKey()
        chat?.chatFocus(true, dictationKey: dictationKey())
    }

    override package func resignKey() {
        super.resignKey()
        chat?.chatFocus(false, dictationKey: dictationKey())
    }
}
