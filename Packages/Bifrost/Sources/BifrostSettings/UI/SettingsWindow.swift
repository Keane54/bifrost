// Settings, in a window of its own (docs/behaviour/settings.md, "The window"): the pages at the
// left and the page at the right, with Bifrost's own dialog over both. Everything it does is in the
// navigator, the table, the search and the model, and its look is in SettingsLook.
import AppKit
import BifrostKeyboard
import BifrostLook
import BifrostSessions
import SwiftUI

// Bifrost's own dialog over this window. The app gives it, as the dialogs are made where Settings
// can't reach.
package struct SettingsDialogs {
    // Covers the window while a dialog shows.
    package var layer: NSView
    package var isOpen: @MainActor () -> Bool
    // Who gets the focus while a dialog shows: what was asked for when it's in the dialog, else
    // what the dialog has instead. The second one has the focus now.
    package var focus: @MainActor (NSResponder?, NSResponder?) -> NSResponder?

    package init(
        layer: NSView, isOpen: @escaping @MainActor () -> Bool,
        focus: @escaping @MainActor (NSResponder?, NSResponder?) -> NSResponder?
    ) {
        self.layer = layer
        self.isOpen = isOpen
        self.focus = focus
    }
}

@MainActor
package final class SettingsWindow: NSObject, NSWindowDelegate {
    // The sidebar and a row with its control under its label still fit beside each other.
    package static let minSize = NSSize(width: 600, height: 400)
    // Until somebody makes it another size. The small Bifrost of Appearance has all its room then.
    static let firstSize = NSSize(width: 960, height: 742)

    package let model: SettingsModel
    package let window: SettingsNSWindow
    let sidebar: SettingsSidebar
    let content: SettingsContentController
    let accent = SettingsAccentLine()
    // How the window comes to the screen. The shell gives it, since a test home shows none.
    private let present: @MainActor (NSWindow) -> Void
    private var follow: Task<Void, Never>?

    // remembers: macOS keeps the place of the window and of the divider in the app's own defaults.
    package init(
        model: SettingsModel, dialogs: SettingsDialogs? = nil, remembers: Bool,
        present: @escaping @MainActor (NSWindow) -> Void
    ) {
        self.model = model
        self.present = present
        sidebar = SettingsSidebar(model: model)
        content = SettingsContentController(model: model)
        window = SettingsNSWindow(
            contentRect: NSRect(origin: .zero, size: Self.firstSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init()
        let split = NSSplitViewController()
        split.splitView = SettingsSplitView()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        let side = NSSplitViewItem(viewController: sidebar)
        side.canCollapse = false
        // A bigger window gives its room to the page.
        side.holdingPriority = .defaultLow + 1
        side.minimumThickness = 190
        side.maximumThickness = 260
        let main = NSSplitViewItem(viewController: content)
        main.minimumThickness = 380
        split.splitViewItems = [side, main]
        window.title = "Settings"
        // The strip with the title is ours. The empty toolbar is only there for macOS to put the
        // window's three buttons in the middle of it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbar = NSToolbar(identifier: "settings-window")
        window.toolbarStyle = .unifiedCompact
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.minSize = Self.minSize
        window.backgroundColor = Look.page.nsColor
        // Bifrost is dark, whatever the Mac is.
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        window.contentViewController = SettingsRootController(split, accent, dialogs?.layer)
        window.setContentSize(Self.firstSize)
        window.layoutIfNeeded()
        split.splitView.setPosition(212, ofDividerAt: 0)
        // The name brings the divider back to where somebody left it.
        if remembers { split.splitView.autosaveName = "settings-window" }
        window.center()
        if remembers { window.setFrameAutosaveName("settings-window") }
        window.dialogs = dialogs
        window.focusSearch = { [sidebar] in sidebar.focusSearch() }
        window.goBack = { [model] in
            guard model.navigator.backTitle != nil else { return false }
            model.navigator.back()
            return true
        }
        model.showWindow = { [weak self] in self?.show() }
        // The model has ended the edit and waited for the saves, so there's nothing left to ask.
        model.closeWindow = { [weak window] in window?.close() }
        model.endEditing = { [weak window] in _ = window?.makeFirstResponder(nil) }
        refresh()
        let changes = Observations { [model] in Seen(model) }
        follow = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
    }

    isolated deinit { follow?.cancel() }

    package func show() {
        model.windowOpened()
        if window.isMiniaturized { window.deminiaturize(nil) }
        refresh()
        present(window)
    }

    // What the window shows that isn't in a page. The pages follow the model by themselves.
    private struct Seen: Sendable, Equatable {
        var page: SettingsPage
        var pages: [SettingsPage]
        var query: String
        var results: [SettingsEntry]?
        var back: String?
        var changes: Int
        var listsChanges: Bool
        var warns: Bool
        var isSaving: Bool
        var scale: Int

        @MainActor
        init(_ model: SettingsModel) {
            let navigator = model.navigator
            page = navigator.page
            pages = SettingsPage.allCases.filter(model.has)
            query = navigator.query
            results = navigator.results
            back = navigator.backTitle
            changes = model.changes().count
            listsChanges = navigator.listsChanges && !navigator.isSearching
            warns = model.live.warning
            isSaving = model.isSaving
            scale = model.store.settings.interfaceScale
        }
    }

    package func refresh() {
        let seen = Seen(model)
        let style = PanelStyle(model)
        sidebar.show(
            seen.pages, selected: seen.results == nil ? seen.page : nil, warns: seen.warns,
            query: seen.query, changes: seen.changes, listsChanges: seen.listsChanges,
            isEnabled: !seen.isSaving, style: style)
        content.show(
            seen.page, results: seen.results, query: seen.query, back: seen.back, style: style)
    }

    package func windowDidBecomeKey(_ notification: Notification) { accent.isStrong = true }
    package func windowDidResignKey(_ notification: Notification) { accent.isStrong = false }

    // MARK: - The end of the window

    // The model ends the edit and waits for the saves, and then it closes the window itself. A
    // question that shows has to be answered first.
    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        if window.dialogs?.isOpen() != true { Task { await model.saveAndClose() } }
        return false
    }

    package func windowWillClose(_ notification: Notification) { model.windowClosed() }
}

// The window's content, with the accent on top and the dialogs over all of it.
private final class SettingsRootController: NSViewController {
    private let split: NSSplitViewController
    private let accent: NSView
    private let layer: NSView?

    init(_ split: NSSplitViewController, _ accent: NSView, _ layer: NSView?) {
        self.split = split
        self.accent = accent
        self.layer = layer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        addChild(split)
        view.fill(with: split.view)
        accent.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(accent)
        NSLayoutConstraint.activate([
            accent.topAnchor.constraint(equalTo: view.topAnchor),
            accent.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            accent.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            accent.heightAnchor.constraint(equalToConstant: 1),
        ])
        if let layer { view.fill(with: layer) }
    }
}

extension NSView {
    func fill(with child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor),
            child.leadingAnchor.constraint(equalTo: leadingAnchor),
            child.trailingAnchor.constraint(equalTo: trailingAnchor),
            child.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

package final class SettingsNSWindow: NSWindow {
    private static let backKey = Chord([.command], key: .character("["))

    var dialogs: SettingsDialogs?
    var focusSearch: () -> Void = {}
    // False when there's nowhere to go back to.
    var goBack: () -> Bool = { false }

    // Cmd+F, and Cmd+[ for Back. The key recorder takes every key while it records, these too, and
    // neither moves anything behind a question.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        let records = (firstResponder as? KeyRecorderView)?.isRecording ?? false
        let composes = (firstResponder as? any NSTextInputClient)?.hasMarkedText() ?? false
        if event.type == .keyDown, !records, dialogs?.isOpen() != true,
            let key = KeyEvent(event, isComposing: composes)
        {
            if SettingsSearch.isSearchShortcut(key) {
                focusSearch()
                return true
            }
            if Self.backKey.match(key) != nil, goBack() { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    // The focus stays in a dialog while it shows, as it does in the main window.
    override package func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard let dialogs, dialogs.isOpen() else { return super.makeFirstResponder(responder) }
        return super.makeFirstResponder(dialogs.focus(responder, firstResponder))
    }

    // Esc that nothing in the window wanted closes it.
    override package func cancelOperation(_ sender: Any?) { performClose(sender) }
}
