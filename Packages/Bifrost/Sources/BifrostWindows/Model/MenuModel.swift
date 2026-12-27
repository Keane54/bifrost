import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostSettings

// The app menu as plain data: the menus, the items, the menu keys and the Zoom steps. MainMenu (the
// UI of the windows) builds the NSMenu from it. The app builds the menu again only after a change
// of a menu key. When the menu validates its items, the View items get their check mark from the
// display mode (isChecked), and an item that cannot act is grey (isEnabled).
//
// Close Panel (Cmd+W) closes the active panel of the main window. The items act on the window
// that's in front (FrontWindow), so in the review window the same item is Close Window. The Review
// menu is there only while that window is in front, so its keys never take one from a chat. The
// native app has no Reload item and no developer tools item.

// The steps of Zoom In, Zoom Out and Actual Size (docs/behaviour/shell.md).
public enum ZoomStep: Sendable {
    case zoomIn, zoomOut, reset
}

// The items of the Help menu. Fixed hides the side bar, so for the Event log and Performance this
// is the one way that's always there.
public enum HelpItem: Sendable, CaseIterable {
    case shortcuts, eventLog, performance, releaseNotes, introduction

    package var title: String {
        switch self {
        case .shortcuts: "Keyboard Shortcuts"
        case .eventLog: "Event Log"
        case .performance: "Performance"
        case .releaseNotes: "Release Notes"
        case .introduction: "Introduction"
        }
    }
}

public struct MenuItemModel: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        // The app menu.
        case about, checkForUpdates, settings, hide, hideOthers, showAll, quit
        // The Edit menu.
        case undo, redo, cut, copy, paste, selectAll
        // The View menu.
        case mode(DisplayMode), toggleFullScreen, zoom(ZoomStep)
        // The Window menu. zoomWindow is the Zoom item of macOS, not a step of the scale.
        case closePanel, minimize, zoomWindow
        // The Review menu.
        case review(ReviewCommand)
        // Opens the review window, or brings it to the front.
        case openReviewWindow
        // The Help menu.
        case help(HelpItem)
    }

    package var title: String
    package var action: Action
    // The key equivalent, or nil for no key.
    package var key: Chord?

    package init(title: String, action: Action, key: Chord? = nil) {
        self.title = title
        self.action = action
        self.key = key
    }
}

// The window that the menu acts on.
public enum FrontWindow: Sendable, Equatable {
    // Bifrost's main window, or none.
    case main
    case review(ReviewMenuState)
    // Another one, such as About.
    case other(closable: Bool)
}

// What the menu reads when it opens: the display mode for the check marks, and what each Bifrost
// item can act on. The Human Interface Guidelines make an item that cannot act grey.
public struct MenuState: Sendable, Equatable {
    package var mode: DisplayMode
    // The window shows, so a mode item can change its mode.
    package var windowOpen: Bool
    // A frame that is not minimised shows, with the window open and nothing over it, so Close Panel
    // has a panel to close.
    package var panelShows: Bool
    // The settings store is open, so a Zoom item can save the Interface scale.
    package var settingsOpen: Bool
    // The updater can start a check.
    package var canCheckForUpdates: Bool
    package var front: FrontWindow
    // The build that only has the review window has no Settings, and none of what Help opens.
    package var isReviewOnly: Bool

    package init(
        mode: DisplayMode, windowOpen: Bool, panelShows: Bool, settingsOpen: Bool,
        canCheckForUpdates: Bool, front: FrontWindow = .main, isReviewOnly: Bool = false
    ) {
        self.mode = mode
        self.windowOpen = windowOpen
        self.panelShows = panelShows
        self.settingsOpen = settingsOpen
        self.canCheckForUpdates = canCheckForUpdates
        self.front = front
        self.isReviewOnly = isReviewOnly
    }

    // The state of the app. With no layout (before the shell opens), no panel shows. None does
    // either while they're hidden: a dialog lies over them, or the window is minimised.
    public init(
        mode: DisplayMode, windowOpen: Bool, layout: WindowLayout?, panelsHidden: Bool = false,
        settingsOpen: Bool, canCheckForUpdates: Bool, front: FrontWindow = .main,
        isReviewOnly: Bool = false
    ) {
        self.init(
            mode: mode, windowOpen: windowOpen,
            panelShows: windowOpen && !panelsHidden && layout?.topFrame != nil,
            settingsOpen: settingsOpen, canCheckForUpdates: canCheckForUpdates, front: front,
            isReviewOnly: isReviewOnly)
    }
}

extension MenuItemModel.Action {
    // True for the View item of the display mode: it shows a check mark.
    package func isChecked(in displayMode: DisplayMode) -> Bool {
        switch self {
        case .mode(let mode): mode == displayMode
        case .toggleFullScreen: displayMode == .fullscreen
        default: false
        }
    }

    // The check mark for the window in front. The review window has a full screen of its own, and
    // the other two modes are only the main window's.
    package func isChecked(in state: MenuState) -> Bool {
        guard case .review(let review) = state.front else { return isChecked(in: state.mode) }
        return switch self {
        case .toggleFullScreen: review.isFullScreen
        case .review(let command): review.on.contains(command)
        default: false
        }
    }

    // True when the item can act. The items of macOS always can.
    package func isEnabled(in state: MenuState) -> Bool {
        switch self {
        case .checkForUpdates: state.canCheckForUpdates
        case .mode: state.front == .main && state.windowOpen
        case .toggleFullScreen:
            switch state.front {
            case .main: state.windowOpen
            case .review(let review): !review.hasSheet
            case .other: false
            }
        case .zoom:
            switch state.front {
            case .main: state.settingsOpen
            case .review(let review): !review.hasSheet
            case .other: false
            }
        case .closePanel:
            switch state.front {
            case .main: state.panelShows
            case .review: true
            case .other(let closable): closable
            }
        case .review(let command):
            if case .review(let review) = state.front { review.can(command) } else { false }
        case .settings, .help: state.settingsOpen && !state.isReviewOnly
        case .openReviewWindow: true
        case .about, .hide, .hideOthers, .showAll, .quit, .undo, .redo, .cut, .copy, .paste,
            .selectAll, .minimize, .zoomWindow:
            true
        }
    }
}

extension MenuItemModel {
    // The title for the window in front: Cmd+W closes a panel in the main window, and any other
    // window whole. An item of the review window can say why it can't act.
    package static func title(of action: Action, in state: MenuState) -> String? {
        if case .review(let command) = action, case .review(let review) = state.front {
            return review.title(command)
        }
        guard action == .closePanel else { return nil }
        return state.front == .main ? "Close Panel" : "Close Window"
    }
}

package enum MenuEntry: Sendable, Equatable {
    case item(MenuItemModel), separator
}

public struct MenuModel: Sendable, Equatable {
    package struct Menu: Sendable, Equatable {
        package var title: String
        package var entries: [MenuEntry]

        package init(title: String, entries: [MenuEntry]) {
            self.title = title
            self.entries = entries
        }
    }

    // The Interface scale of the Zoom items: a step of 10 from 80 to 150 percent
    // (CanvasMetrics.scaleChoices).
    static let scaleStep = 10, scaleMin = 80, scaleMax = 150

    // macOS puts its own search field in the menu with this title (MainMenu.install).
    package static let helpTitle = "Help"
    // And the open windows in this one.
    package static let windowTitle = "Window"

    package var menus: [Menu]

    package init(menus: [Menu]) {
        self.menus = menus
    }

    // The menu for the app name and the key map. A slot with no key gives an item with no key.
    // review: the review window is in front.
    public static func make(
        appName: String, keys: KeyMap, review: Bool = false, explains: Bool = false
    ) -> MenuModel {
        MenuModel(
            menus: [
                Menu(title: appName, entries: appEntries(appName, keys)),
                Menu(title: "Edit", entries: editEntries),
                Menu(title: "View", entries: viewEntries(keys, review: review)),
                review ? Menu(title: "Review", entries: reviewEntries(explains: explains)) : nil,
                Menu(title: windowTitle, entries: windowEntries(keys)),
                Menu(
                    title: helpTitle, entries: HelpItem.allCases.map { item($0.title, .help($0)) }),
            ].compactMap { $0 })
    }

    // The Interface scale after a Zoom item. A step stays from 80 to 150 percent. Actual Size
    // gives the default scale.
    public static func zoomStep(_ scale: Int, _ step: ZoomStep) -> Int {
        switch step {
        case .reset: Settings().interfaceScale
        case .zoomIn: min(scaleMax, max(scaleMin, scale + scaleStep))
        case .zoomOut: min(scaleMax, max(scaleMin, scale - scaleStep))
        }
    }

    // MARK: - The menus

    private static func item(
        _ title: String, _ action: MenuItemModel.Action, _ key: Chord? = nil
    ) -> MenuEntry {
        .item(MenuItemModel(title: title, action: action, key: key))
    }

    // A key with Cmd, as macOS gives it to the item of the action.
    private static func cmd(_ key: Character, _ more: KeyEvent.Modifiers = []) -> Chord {
        Chord(more.union(.command), key: .character(key))
    }

    // A menu only shows a key with Cmd: one without it would be taken from every text field.
    private static func shown(_ slot: KeySlot, _ keys: KeyMap) -> Chord? {
        keys[slot].chord.flatMap { $0.modifiers.contains(.command) ? $0 : nil }
    }

    // The app menu of macOS, with Check for Updates and Settings.
    private static func appEntries(_ name: String, _ keys: KeyMap) -> [MenuEntry] {
        [
            item("About \(name)", .about),
            item("Check for Updates…", .checkForUpdates),
            .separator,
            item("Settings…", .settings, shown(.settings, keys)),
            .separator,
            item("Hide \(name)", .hide, cmd("H")),
            item("Hide Others", .hideOthers, cmd("H", .option)),
            item("Show All", .showAll),
            .separator,
            item("Quit \(name)", .quit, cmd("Q")),
        ]
    }

    // The Edit menu of macOS, so Cmd+C and the other text keys work in each text box.
    private static let editEntries: [MenuEntry] = [
        item("Undo", .undo, cmd("Z")),
        item("Redo", .redo, cmd("Z", .shift)),
        .separator,
        item("Cut", .cut, cmd("X")),
        item("Copy", .copy, cmd("C")),
        item("Paste", .paste, cmd("V")),
        item("Select All", .selectAll, cmd("A")),
    ]

    // The three modes as radio items, then the Zoom items. Cmd+0 is a chat's in the main window.
    private static func viewEntries(_ keys: KeyMap, review: Bool) -> [MenuEntry] {
        [
            item("Window", .mode(.window)),
            item("Borderless", .mode(.borderless)),
            item("Fullscreen", .toggleFullScreen, keys[.toggleFullscreen].chord),
            .separator,
            item("Zoom In", .zoom(.zoomIn), cmd("=")),
            item("Zoom Out", .zoom(.zoomOut), cmd("-")),
            item("Actual Size", .zoom(.reset), review ? cmd("0") : nil),
        ]
    }

    // Everything the review window can do. Only a key with Cmd is here, so the menu never takes a
    // letter from a text box. The window's own list of shortcuts has them all. Explain is only
    // there with an agent.
    private static func reviewEntries(explains: Bool) -> [MenuEntry] {
        let groups: [[ReviewCommand]] = [
            [.overview, .feedback, .files, .checks],
            [.pullRequests, .allPullRequests, .fileList, .notes, .codeOnly],
            [.previousPullRequest, .nextPullRequest, .search, .refresh],
            [.previousFile, .nextFile, .previousStop, .nextStop, .previousChange, .nextChange],
            [.viewed, .toggleViewed, .hideViewed],
            [.sinceReview, .previousCommit, .nextCommit, .sideBySide],
            [.find, .nextMatch, .previousMatch],
            [.comment, .note] + (explains ? [.explain] : [])
                + [.reply, .submit, .requestReview],
            [.updateBranch, .openOnGitHub],
            [.shortcuts],
        ]
        let items = groups.map { group in group.map { item($0.title, .review($0), $0.chord) } }
        return Array(items.joined(separator: [.separator]))
    }

    private static func windowEntries(_ keys: KeyMap) -> [MenuEntry] {
        [
            item(ReviewWindowText.open, .openReviewWindow, shown(.openReviewWindow, keys)),
            .separator,
            item("Close Panel", .closePanel, keys[.closePanel].chord),
            item("Minimize", .minimize, cmd("M")),
            item("Zoom", .zoomWindow),
        ]
    }
}
