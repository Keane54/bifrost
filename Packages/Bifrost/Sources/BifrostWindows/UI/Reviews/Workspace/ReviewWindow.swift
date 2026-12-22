// The review window (docs/behaviour/review-window.md): an ordinary Mac window beside Bifrost's main
// one, with its own toolbar, panels and keys. The main window's key filter never sees one of its
// events, so nothing typed here can reach a session.
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
public final class ReviewWindow: NSObject, NSWindowDelegate {
    package static let minSize = NSSize(width: 900, height: 560)

    package let window: ReviewNSWindow
    package let page: ReviewPage
    let split: ReviewSplit
    private let toolbar: ReviewToolbar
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
    private var follow: Task<Void, Never>?

    // remembers: macOS keeps the frame, the dividers and the folds in the app's own defaults.
    package init(page: ReviewPage, show: WindowShow.Show, remembers: Bool) {
        self.page = page
        showKind = show
        split = ReviewSplit(page: page, remembers: remembers)
        window = ReviewNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        toolbar = ReviewToolbar(split: split)
        super.init()
        window.isReleasedWhenClosed = false
        // It doesn't open by itself at a start.
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenPrimary
        window.minSize = Self.minSize
        window.backgroundColor = ThemeTokens.bg.nsColor
        // Bifrost is dark, whatever the Mac is.
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = split
        window.toolbar = toolbar.toolbar
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.center()
        if remembers { window.setFrameAutosaveName("review-window") }
        window.delegate = self
        window.onKey = { [weak self] in self?.took($0) ?? false }
        toolbar.run = { [weak self] in self?.run($0) }
        showSheet = { [split] in split.presentAsSheet($0) }
        closeSheet = { [split] in split.dismiss($0) }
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
        var title: String?
        var section: ReviewSection

        @MainActor
        init(_ page: ReviewPage) {
            pr = page.pr
            title = page.row?.title
            section = page.section
        }
    }

    // Brings the window up, on the pull request it's given.
    package func show(_ pr: PRKey? = nil) {
        if let pr { page.open(pr) }
        page.start()
        if window.isMiniaturized, showKind == .normal { window.deminiaturize(nil) }
        present(window, showKind)
    }

    private func refresh() {
        let seen = Seen(page)
        window.title = seen.title ?? "Pull requests"
        window.subtitle = seen.pr.map { "\($0.repo.name) #\($0.number)" } ?? ""
        split.content.show(seen.section)
        toolbar.show(seen.section, isOpen: seen.pr != nil)
    }

    // MARK: - What it does

    package var menuState: ReviewMenuState {
        var on: Set<ReviewCommand> = []
        if page.pr != nil {
            switch page.section {
            case .overview: on.insert(.overview)
            case .files: on.insert(.files)
            case .checks: on.insert(.checks)
            }
        }
        if !split.listItem.isCollapsed { on.insert(.pullRequests) }
        if !split.notesItem.isCollapsed { on.insert(.notes) }
        var off: Set<ReviewCommand> = []
        if page.pr == nil { off = [.overview, .files, .checks, .openOnGitHub] }
        if page.pr != nil, page.section == .files {
            if !split.content.files.listItem.isCollapsed { on.insert(.fileList) }
            if split.isCodeOnly { on.insert(.codeOnly) }
        } else {
            off.formUnion([.fileList, .codeOnly])
        }
        if page.list.phase != .on || page.list.isRefreshing { off.insert(.refresh) }
        return ReviewMenuState(
            on: on, off: off, isFullScreen: window.styleMask.contains(.fullScreen),
            hasSheet: sheet != nil)
    }

    package func run(_ command: ReviewCommand) {
        guard menuState.can(command) else { return }
        switch command {
        case .overview: go(to: .overview)
        case .files: go(to: .files)
        case .checks: go(to: .checks)
        case .pullRequests: split.toggle(split.listItem)
        case .fileList: split.toggle(split.content.files.listItem)
        case .notes: split.toggle(split.notesItem)
        case .codeOnly: split.toggleCodeOnly()
        case .previousPullRequest: step(-1)
        case .nextPullRequest: step(1)
        case .search: split.focusSearch()
        case .refresh: page.links.run(.refresh)
        case .openOnGitHub:
            if let pr = page.pr { page.links.openOnGitHub(pr) }
        case .shortcuts: showShortcuts()
        }
        refresh()
    }

    private func step(_ step: Int) {
        if let pr = page.neighbour(step) { page.open(pr) }
    }

    private func go(to section: ReviewSection) {
        // Code Only belongs to Files, so its panels come back with another view.
        if section != .files, split.isCodeOnly { split.toggleCodeOnly() }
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

    private func endSheet() {
        guard let sheet else { return }
        self.sheet = nil
        closeSheet(sheet)
    }

    private func showShortcuts() {
        let sheet = NSHostingController(
            rootView: ShortcutsView { [weak self] in self?.endSheet() })
        self.sheet = sheet
        showSheet(sheet)
    }

    // MARK: - The keys

    // A key press that's the window's own. While somebody types, or a sheet is over it, none is.
    private func took(_ event: NSEvent) -> Bool {
        guard sheet == nil, window.attachedSheet == nil, !isTyping,
            let key = KeyEvent(event, isComposing: false)
        else { return false }
        if key.key == .named(.escape), split.isCodeOnly {
            split.toggleCodeOnly()
            return true
        }
        guard let command = ReviewCommand.of(key) else { return false }
        if !key.isRepeat || command.repeats { run(command) }
        return true
    }

    private var isTyping: Bool {
        guard let text = window.firstResponder as? NSTextView else { return false }
        return text.isEditable || text.hasMarkedText()
    }

    // MARK: - The window

    public func windowDidBecomeKey(_ notification: Notification) { onKey(true) }

    // With a sheet over it, it's still the window in front.
    public func windowDidResignKey(_ notification: Notification) {
        if sheet == nil { onKey(false) }
    }

    public func windowWillClose(_ notification: Notification) {
        // The panels come back, so macOS doesn't remember them all folded.
        if split.isCodeOnly { split.toggleCodeOnly() }
        page.stop()
        follow?.cancel()
        onClose()
    }
}

// The window itself. It takes its own keys before a view does, as a table or the code would
// otherwise swallow a letter.
package final class ReviewNSWindow: NSWindow {
    var onKey: (NSEvent) -> Bool = { _ in false }

    override package func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey(event) { return }
        super.sendEvent(event)
    }
}
