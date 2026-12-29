// The model of Selected Item (docs/behaviour/actions.md, "The Selected Item panel"): the content
// of the selected row as values, and the actions of its controls. The panel and the details of
// each Overview share one, so a draft, the chosen tab and an error are the same in both.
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
    // The Overviews give the sessions, what happened while the user was away, the keys, the time
    // and the Bifrost menu of the window.
    @ObservationIgnored package let overviews: OverviewModel
    @ObservationIgnored package let look: PanelLook

    // The tab somebody chose. It stays when they pick another session, and one that's empty there
    // makes way for the first that isn't.
    package var tab = SelectedItemTab.response
    // The agents whose line is open and the picked one, for each session. They go when Bifrost
    // quits.
    private var open: [String: Set<String>] = [:]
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
        // The box's own line already says why this session's send failed.
        let failure = runner.messages.sendFailure(row.sessionId)
        let texts = StatusTexts.of(
            error: runner.messages.error(leavingOut: failure == nil ? nil : row.sessionId),
            notice: runner.messages.notice, sendFailure: failure)
        return .of(
            row, runner.context(row.sessionId), status: texts, now: overviews.nowMilliseconds,
            key: { overviews.shownKey($0) }, sharing: sharing(row), activity: activity(row))
    }

    // The other sessions that work in the same folder.
    private func sharing(_ row: SessionRow) -> [String] {
        guard !row.cwd.isEmpty, row.state != .parked else { return [] }
        return overviews.sessions.rows
            .filter { $0.cwd == row.cwd && $0.sessionId != row.sessionId && $0.state != .parked }
            .map(\.name)
    }

    // MARK: - The Activity tab

    private func activity(_ row: SessionRow) -> ActivityPart {
        let id = row.sessionId
        return ActivityPart(
            row.activity, recent: overviews.sessions.recent, session: id, open: open[id] ?? [],
            picked: picked[id], now: overviews.nowMilliseconds)
    }

    // The key of the tab: show it, or go back to the last response. The result is true when it
    // shows, and nil when the session has no activity.
    package func toggleActivity(_ sessionId: String) -> Bool? {
        let rows = overviews.sessions.rows
        guard let row = rows.first(where: { $0.sessionId == sessionId }), !activity(row).isEmpty
        else { return nil }
        tab = tab == .activity ? .response : .activity
        return tab == .activity
    }

    // A click on an agent's line, which opens or closes it.
    package func toggleAgent(_ agent: String, _ sessionId: String) {
        picked[sessionId] = agent
        if open[sessionId]?.remove(agent) == nil { open[sessionId, default: []].insert(agent) }
    }

    package func stepAgent(by step: Int) {
        guard let row = selection.selectedRow else { return }
        picked[row.sessionId] = activity(row).step(by: step)
    }

    // Enter in the list does what a click does.
    package func enterAgent() {
        guard let row = selection.selectedRow, let agent = activity(row).picked else { return }
        toggleAgent(agent, row.sessionId)
    }

    // MARK: - The actions

    // A button of the header, on the session it was drawn for.
    package func press(_ button: HeaderButton, _ sessionId: String) {
        press(button.action, sessionId)
    }

    package func press(_ action: ActionID, _ sessionId: String) {
        runner.run(action, sessionId)
    }

    // What the button for Dismiss, Restore or Mark as read says, with its key.
    func markTip(_ mark: ActionID) -> String {
        [mark.label, overviews.shownKey(.dismiss)].compactMap(\.self).joined(separator: "  ")
    }

    // The menu of the row, under its button. Send message and Run slash command go to the message
    // box in the same body as the button.
    func more(_ sessionId: String, from anchor: NSView?) {
        guard let anchor, let window = anchor.window, let menu = overviews.menu else { return }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let body = SelectedItemPanel.around(anchor)
        RowMenu.show(
            sessionId, at: .below(rect, rightEdge: true), in: window, runner: runner, menu: menu,
            focusSend: { [weak body] in body?.focusSendBox(sessionId, slash: $0) })
    }

    // The close button of the error line closes the error of the actions and each failed send.
    package func closeErrors() {
        runner.messages.closeError()
    }
}
