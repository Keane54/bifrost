import AppKit
import BifrostFoundation
import BifrostLook
import BifrostSessions
import Observation

// The state of the chat header in the Fixed layout's middle column: the picked session's dot, name,
// project and model, its context use, Open in terminal and Hand over, the More actions menu with
// the rest of its actions, and the toggle of the right column at the far right. With no pick, or
// with a tab in front of the chat, only the toggle shows, so the column can always come back. The
// toggle has the dot of the Usage HUD while the column, and so the HUD, is hidden.
//
// Each button runs through the runner on the row of now, so a header that shows an old row never
// acts on it, and an action that's off for the row does nothing.
@MainActor
@Observable
package final class FixedChatHeaderModel {
    // The header's buttons, in order. The rest are in the More actions menu.
    package static let actions: [ActionID] = [.openInTerminal, .handOver]

    @ObservationIgnored private let fixed: FixedLayoutModel
    @ObservationIgnored private let selection: SelectionModel
    @ObservationIgnored private let runner: @MainActor () -> ActionRunner?
    @ObservationIgnored private let menu: @MainActor () -> BifrostMenu?
    @ObservationIgnored private let dotOfUsage: @MainActor () -> SideBarDot?
    @ObservationIgnored package let look: PanelLook

    // usageDot gives the side bar's dot for the Usage HUD, as Fixed covers the side bar.
    package init(
        fixed: FixedLayoutModel, selection: SelectionModel,
        runner: @escaping @MainActor () -> ActionRunner?,
        menu: @escaping @MainActor () -> BifrostMenu?,
        usageDot: @escaping @MainActor () -> SideBarDot?, look: PanelLook
    ) {
        self.fixed = fixed
        self.selection = selection
        self.runner = runner
        self.menu = menu
        dotOfUsage = usageDot
        self.look = look
    }

    var style: PanelStyle { PanelStyle(look: look) }

    // The row of the session whose chat the middle shows, or nil with no pick or while a tab is
    // in front of the chat.
    package var row: SessionRow? {
        guard fixed.front == .chat, let session = fixed.chatSession,
            let row = selection.selectedRow, row.sessionId == session.text
        else { return nil }
        return row
    }

    package var dot: TokenColour? { row.map(FixedSessionsModel.dot) }

    // "<project> · <model>", leaving out whichever the row doesn't have.
    package var subtitle: String {
        guard let row else { return "" }
        let parts = [OverviewFormat.projectLabel(row.cwd), row.model ?? ""]
        return parts.filter { !$0.isEmpty }.joined(separator: " \u{B7} ")
    }

    // The percent as the Overview shows it, the bar's fill and the band of that shown percent, or
    // nil while the session has sent no context use.
    package var context: (text: String, fill: Double, band: ContextBand?)? {
        guard let percent = row?.usage?.contextPercent, percent.isFinite else { return nil }
        return (
            OverviewFormat.percent(percent), OverviewFormat.barFill(percent),
            OverviewFormat.shownContextBand(percent)
        )
    }

    package var contextTip: String? { context.map { FixedTexts.context($0.text) } }

    // Open in terminal and Hand over with the runner's context of now. Hand over takes the
    // warning colour when the context is nearly full.
    package var buttons: [ActionButtonItem] {
        guard let row, let runner = runner() else { return [] }
        let ctx = runner.context(row.sessionId)
        return Self.actions.compactMap { ActionButtonItem.of($0, row, ctx) }
    }

    package func run(_ action: ActionID) {
        guard let row, let runner = runner() else { return }
        runner.run(action, row.sessionId)
    }

    // More actions: the row menu below the button (its rect in screen coordinates), with its right
    // edge at the button's, following the row of now.
    package func showMenu(below button: NSRect, in window: NSWindow) {
        guard let row, let runner = runner(), let menu = menu() else { return }
        RowMenu.show(
            row.sessionId, at: .below(button, rightEdge: true), in: window, runner: runner,
            menu: menu, make: { row, runner in RowMenu.menu(row, runner: runner) })
    }

    // MARK: - The right column

    package var rightShows: Bool { fixed.rightShows }

    package var foldLabel: String { rightShows ? FixedTexts.hideRight : FixedTexts.showRight }

    // The dot of the Usage HUD while the column hides it, or nil.
    package var usageDot: SideBarDot? { rightShows ? nil : dotOfUsage() }

    // The dot's text takes the tooltip, as it does on a button of the side bar.
    package var foldTip: String { usageDot?.text ?? foldLabel }

    package func toggleRight() {
        fixed.toggleRight()
    }
}
