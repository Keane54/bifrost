import BifrostFoundation
import BifrostLayout

// Where a window action goes while the window shows the Fixed layout. The panel layout stays as
// it was under the columns, so an action that would edit it is dropped, and only the actions it
// still needs (the window size, a close of a panel that isn't in the middle) pass through to it.
package enum FixedRoute: Sendable, Equatable {
    // Show the session's chat in the middle, or the chat of the selected item's session.
    case pick(SessionID), pickSelected
    // Unfold the right column, which holds Reviews, the Usage HUD and Service status.
    case showRight
    // Open or close a tab in the middle, after the chat tab.
    case openInMiddle(PanelID), closeInMiddle(PanelID)
    // Add a tab in the middle and leave the front one in front.
    case addToMiddle(PanelID)
    // Close the front tab of the middle.
    case closeFront
    case drop, passThrough
}

package enum FixedRouting {
    // opened is the panels open as tabs in the middle now.
    package static func route(_ action: WindowAction, opened: [PanelID]) -> FixedRoute {
        switch action {
        case .open(let panel): open(panel)
        case .show(let panel): show(panel)
        case .close(let panel): opened.contains(panel) ? .closeInMiddle(panel) : .passThrough
        // A session has only one place here, the middle.
        case .tab(let chat, _), .beside(let chat, _), .ownPanel(let chat, _): open(chat)
        case .replace, .bounds, .list: .passThrough
        case .closeActive: .closeFront
        case .load, .focus, .setRect, .stack, .unstack, .activate, .minimise, .restore, .lock,
            .dropFocus, .focusList, .sizeTiles:
            .drop
        }
    }

    // The sessions column already lists the session and shows the error line, so only a tab of the
    // middle has something to add.
    private static func show(_ panel: PanelID) -> FixedRoute {
        if case .openInMiddle(let panel) = open(panel) { return .addToMiddle(panel) }
        return .drop
    }

    // The switch names every case, so a new panel kind can't land anywhere without a decision.
    // Show Info, the Event log, Trust, the Daily update, Performance, Heimdall's approval panel and
    // a module's panels open as tabs in the middle, and the front module tab shows its badges and
    // actions at the end of the tab strip, as a tab has no title bar (user decision, 2026-12-07).
    // The Overview and the Watchlist are hidden in Fixed, and Settings has a window
    // of its own.
    private static func open(_ panel: PanelID) -> FixedRoute {
        switch panel {
        case .chat(let session): .pick(session)
        case .selectedItem: .pickSelected
        case .reviews, .usageHud, .serviceStatus: .showRight
        case .showInfo, .eventLog, .trust, .dailyUpdate, .performance, .heimdall, .module:
            .openInMiddle(panel)
        case .overview, .watchlist, .settings: .drop
        }
    }
}
