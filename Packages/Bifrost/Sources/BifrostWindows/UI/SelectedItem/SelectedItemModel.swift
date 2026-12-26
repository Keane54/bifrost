// The model of Selected Item (docs/behaviour/actions.md, "The Selected Item panel"): the content
// of the selected row as values, and the actions of its controls. The panel and the details of
// each Overview share one, so a draft, an open list of agents and an error are the same in both.
//
// The tests read the values and call the actions, as SwiftUI takes no synthetic click in a window
// that's never ordered front. The model reads the selected row by its ID at each change
// (SelectionModel.selectedRow), never a copy.
import AppKit
import BifrostKeyboard
import BifrostLook
import BifrostSessions
import Observation

@MainActor
@Observable
package final class SelectedItemModel {
    // The text of the panel with no selected row.
    package static let noSelection = "No session selected."

    @ObservationIgnored package let runner: ActionRunner
    @ObservationIgnored package let sendBox: SendBoxModel
    // The Overviews give the icon of the terminal app of an external row, the Row flash setting,
    // the time and the Bifrost menu of the window.
    @ObservationIgnored package let overviews: OverviewModel
    @ObservationIgnored package let look: PanelLook

    // The sessions whose agents show, those whose ended ones show too, and the picked line of each
    // list. They go when Bifrost quits.
    private var showsAgents: Set<String> = []
    private var showsEnded: Set<String> = []
    private var picked: [String: String] = [:]

    package init(runner: ActionRunner, overviews: OverviewModel, look: PanelLook) {
        self.runner = runner
        self.overviews = overviews
        self.look = look
        sendBox = SendBoxModel(runner: runner)
    }

    package var selection: SelectionModel { runner.selection }

    // The content of now.
    package var content: SelectedItemContent {
        guard let row = selection.selectedRow else {
            return .none(notice: runner.messages.notice, error: runner.messages.error)
        }
        return .details(details(row))
    }

    private func details(_ row: SessionRow) -> SelectedItemDetails {
        let line = sendBox.line(row.sessionId)
        let failed = line?.failed == true
        // The box's own line already says why this session's send failed. Its other lines are
        // under the box.
        let texts = StatusTexts.of(
            error: runner.messages.error(leavingOut: failed ? row.sessionId : nil),
            notice: runner.messages.notice,
            sendLine: failed ? line?.text : nil, sendFailed: failed)
        return .of(
            row, runner.context(row.sessionId), status: texts, appIcon: overviews.appIcon(row),
            rowFlash: overviews.rowFlash, now: overviews.nowMilliseconds,
            sharing: sharing(row), agents: agents(row))
    }

    // The other sessions that work in the same folder.
    private func sharing(_ row: SessionRow) -> [String] {
        guard !row.cwd.isEmpty, row.state != .parked else { return [] }
        return overviews.sessions.rows
            .filter { $0.cwd == row.cwd && $0.sessionId != row.sessionId && $0.state != .parked }
            .map(\.name)
    }

    // What's under the send box: why it's off, "Sending...", or that a text runs as a command. nil
    // for the keys.
    package func sendHint(_ sessionId: String) -> String? {
        guard let line = sendBox.line(sessionId), !line.failed else { return nil }
        let state = row(sessionId)?.activity.state
        let isPrompt = state == .question || state == .approval
        return isPrompt && !sendBox.state(sessionId).enabled ? PromptBox.unknownText : line.text
    }

    // MARK: - The agents

    private func agents(_ row: SessionRow) -> AgentsSection? {
        let id = row.sessionId
        return .of(
            row.activity, isOpen: showsAgents.contains(id), showsEnded: showsEnded.contains(id),
            picked: picked[id], now: overviews.nowMilliseconds)
    }

    package func hasAgents(_ sessionId: String) -> Bool {
        row(sessionId)?.activity.agents.isEmpty == false
    }

    private func row(_ sessionId: String) -> SessionRow? {
        overviews.sessions.rows.first { $0.sessionId == sessionId }
    }

    package func showsAgents(_ sessionId: String) -> Bool { showsAgents.contains(sessionId) }

    // Show or hide the agents of the session. The list opens on its first line.
    package func toggleAgents(_ sessionId: String) {
        picked[sessionId] = nil
        if showsAgents.remove(sessionId) == nil { showsAgents.insert(sessionId) }
    }

    // A click on a line: the fold opens or closes, and an agent shows its facts.
    package func pick(_ line: String, _ sessionId: String) {
        picked[sessionId] = line
        guard line == AgentsSection.Line.endedID else { return }
        if showsEnded.remove(sessionId) == nil { showsEnded.insert(sessionId) }
    }

    package func stepAgent(by step: Int) {
        guard let row = selection.selectedRow, let agents = agents(row) else { return }
        picked[row.sessionId] = agents.step(by: step)
    }

    // Enter in the list: the fold opens or closes, and any agent takes you to its session.
    package func enterAgent() {
        guard let row = selection.selectedRow, let line = agents(row)?.picked else { return }
        if line == AgentsSection.Line.endedID {
            pick(line, row.sessionId)
        } else {
            overviews.open(.row(row.sessionId))
        }
    }

    // MARK: - The actions

    // A click on a button. Add to watchlist opens its colour menu below the button (anchor), with
    // the same watch of the row as the row menu (RowMenu.show): the menu follows the row of now,
    // and it closes when the row leaves the list or Add to watchlist turns off. A press outside
    // only closes it, and a choice runs on the row of now. Send message and Run slash command go to
    // the send box in the same body as the button. Each other button runs its action on the row of
    // now.
    package func press(_ item: ActionButtonItem, sessionId: String, anchor: NSView?) {
        let plan = RunPlan.plan(item.action, row(sessionId), runner.context(sessionId), arg: nil)
        if case .focusSend(let slash) = plan, let body = SelectedItemPanel.around(anchor) {
            return body.focusSendBox(sessionId, slash: slash)
        }
        guard item.action == .watchAdd else {
            runner.run(item.action, sessionId)
            return
        }
        guard let anchor, let window = anchor.window, let menu = overviews.menu else { return }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        RowMenu.show(
            sessionId, at: .below(rect, rightEdge: false), in: window, runner: runner,
            menu: menu, make: Self.watchMenu)
    }

    // The colour menu of Add to watchlist: the items of its submenu in the row menu, so the
    // colours and the labels are the same. nil while Add to watchlist is off.
    package func watchMenu(_ sessionId: String) -> RowMenu.Menu? {
        runner.row(sessionId).flatMap { Self.watchMenu($0, runner: runner) }
    }

    private static func watchMenu(_ row: SessionRow, runner: ActionRunner) -> RowMenu.Menu? {
        let menu = RowMenu.menu(row, runner: runner)
        let entry = menu.rows.first { $0.spec?.id == ActionID.watchAdd.rawValue }
        guard let rows = entry?.submenu else { return nil }
        return RowMenu.Menu(rows: rows, choices: menu.choices)
    }

    // The close button of the error line closes the error of the actions and each failed send.
    package func closeErrors() {
        runner.messages.closeError()
    }
}
