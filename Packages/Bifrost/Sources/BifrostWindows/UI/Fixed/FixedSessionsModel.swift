import AppKit
import BifrostLook
import BifrostSessions
import Foundation
import Observation

// One line of the sessions column: a session's row, or a New session start that isn't listed yet.
// sessionId is nil for a start, which can't be picked and has no menu.
package struct FixedSessionLine: Equatable, Identifiable {
    package var id: String
    package var sessionId: String?
    package var name: String
    package var subtitle: String
    package var dot: TokenColour
    // The terminal app of a session in another terminal, as a small tag after the name.
    package var app: String?
}

// The state of the Fixed layout's sessions column (docs/behaviour/windows.md, "The fixed layout"):
// New session at the top, the sessions in their groups, then the runner's notice and error and the
// Settings button with the side bar's dot at the bottom.
//
// The runner, the Bifrost menu and the dot come as closures since the shell has them only after
// the start, and until the runner is there New session is off and no start shows. A click picks
// the session through the Fixed layout's model, so its chat comes to the front.
@MainActor
@Observable
package final class FixedSessionsModel {
    // The Settings button's label and its tip without the dot, as the side bar has them.
    package static let settingsLabel = "Settings"

    @ObservationIgnored private let fixed: FixedLayoutModel
    @ObservationIgnored private let list: SessionListModel
    @ObservationIgnored private let selection: SelectionModel
    @ObservationIgnored private let runner: @MainActor () -> ActionRunner?
    @ObservationIgnored package let look: PanelLook
    @ObservationIgnored private let menu: @MainActor () -> BifrostMenu?
    @ObservationIgnored private let dot: @MainActor () -> SideBarDot?
    @ObservationIgnored private let settings: @MainActor () -> Void
    @ObservationIgnored private let now: () -> Date

    package init(
        fixed: FixedLayoutModel, list: SessionListModel, selection: SelectionModel,
        runner: @escaping @MainActor () -> ActionRunner?, look: PanelLook,
        menu: @escaping @MainActor () -> BifrostMenu?,
        settingsDot: @escaping @MainActor () -> SideBarDot?,
        openSettings: @escaping @MainActor () -> Void, now: @escaping () -> Date = { Date() }
    ) {
        self.fixed = fixed
        self.list = list
        self.selection = selection
        self.runner = runner
        self.look = look
        self.menu = menu
        dot = settingsDot
        settings = openSettings
        self.now = now
    }

    var style: PanelStyle { PanelStyle(look: look) }

    // The groups in their order, each with the rows of the list and, in Working, the starts that
    // the list doesn't have yet.
    package var groups: [FixedSessionGroup] {
        FixedSessionGroups.groups(list.rows, starting: runner()?.starter.starting ?? [])
    }

    // "No sessions yet." shows only once the list has loaded with nothing in it, so a start doesn't
    // flash it before the first poll, and a list with a problem shows that instead.
    package var saysNoSessions: Bool { list.status == .ready && groups.isEmpty }

    // The list's own problem as the Overview's error line words it: the error of the last update,
    // or claude not found. nil while the list starts or is fine.
    package var listError: String? {
        switch list.status {
        case .failed(let error): error.message
        case .claudeNotFound: AgentListError.claudeNotFound.message
        case .starting, .ready: nil
        }
    }

    // The session IDs of the rows in the order the column shows them, for the row menu.
    package var sessionIds: [String] {
        groups.flatMap(\.items).compactMap { item in
            if case .row(let row) = item { return row.sessionId }
            return nil
        }
    }

    package var selectedId: String? { selection.selectedId }

    // True for the picked session's line. A start has no id, so it's never the picked line, not
    // even while nothing is picked.
    package func isPicked(_ line: FixedSessionLine) -> Bool {
        line.sessionId != nil && line.sessionId == selectedId
    }

    // A start shows the Overview's Starting text in the dim colour, or its Requires trust text in
    // the colour of a session that needs you.
    package func line(_ item: FixedItem) -> FixedSessionLine {
        switch item {
        case .row(let row):
            let app = row.kind == .external ? row.terminalApp : nil
            return FixedSessionLine(
                id: row.sessionId, sessionId: row.sessionId, name: row.name,
                subtitle: FixedSessionGroups.subtitle(row, now: now().millisecondsSince1970),
                dot: Self.dot(row),
                app: app?.isEmpty == false ? app : nil)
        case .starting(let start):
            return FixedSessionLine(
                id: "starting-\(start.id)", sessionId: nil, name: start.name,
                subtitle: start.refused == nil ? CellContent.startingText : CellContent.trustText,
                dot: start.refused == nil ? ThemeTokens.textDim : ThemeTokens.boxRed, app: nil)
        }
    }

    // The colour of a session's state dot, here and in the chat header. It's that of its state in
    // the Overview, but one that asks is red before its box is there too, one that ended in the
    // middle of a turn is as red as any error, and one that waits for its agents still works.
    package static func dot(_ row: SessionRow) -> TokenColour {
        let tone: Tone =
            switch row.activity.state {
            case .question, .approval, .error: .red
            case .waitingForAgents: .active
            default: OverviewFormat.stateTone(row)
            }
        return CellContent("", .tone(tone)).textColour(parked: false)
    }

    // MARK: - New session

    package var newSessionLabel: String { ActionID.newSession.label }

    package var newSessionTip: String {
        let state = ActionState(enabled: newSessionEnabled, reason: nil)
        return ActionModel.buttonTip(.newSession, state)
    }

    // Off with no runner, and while a dialog shows, as the side bar's button is, so a second click
    // doesn't start anything under the dialog.
    package var newSessionEnabled: Bool {
        guard let runner = runner() else { return false }
        return !runner.dialogs.isOpen
    }

    package func newSession() {
        guard newSessionEnabled, let runner = runner() else { return }
        runner.runGlobal(.newSession)
    }

    // MARK: - The bottom

    package var notice: String? { runner()?.messages.notice }
    package var error: String? { runner()?.messages.error }

    package func closeError() {
        runner()?.messages.closeError()
    }

    package var settingsDot: SideBarDot? { dot() }
    package var settingsTip: String { settingsDot?.text ?? Self.settingsLabel }

    package func openSettings() {
        settings()
    }

    // MARK: - The rows

    package func click(_ sessionId: String) {
        fixed.pick(sessionId)
    }

    // The row menu at the point (screen coordinates), following the row of now as the Overview's
    // does. A right-click doesn't pick the session.
    package func showMenu(_ sessionId: String, at screen: NSPoint, in window: NSWindow) {
        guard let runner = runner(), let menu = menu() else { return }
        RowMenu.show(
            sessionId, at: .point(screen), in: window, runner: runner, menu: menu,
            make: { row, runner in RowMenu.menu(row, runner: runner) })
    }
}
