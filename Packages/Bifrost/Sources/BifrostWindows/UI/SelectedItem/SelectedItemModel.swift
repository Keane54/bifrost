// The model of Selected Item (docs/behaviour/actions.md, "The Selected Item panel"): the content
// of the selected row as values, and the actions of its controls. The panel and the details of
// each Overview share one, so a draft, the open lines and an error are the same in both.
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
    // The Overviews give the sessions with what happened in them, the keys, the time and the
    // Bifrost menu of the window.
    @ObservationIgnored package let overviews: OverviewModel
    @ObservationIgnored package let look: PanelLook

    // The lines of agents that are open and the picked line, for each session. They go when Bifrost
    // quits.
    private var open: [String: Set<ActivityPart.Line.ID>] = [:]
    private var picks: [String: ActivityPart.Line.ID] = [:]
    // What happened in the session that shows. There can be a lot of it, so a change in another
    // session doesn't work it out again.
    @ObservationIgnored
    private var happened: (past: ActivityPart.Past, lines: [ActivityPart.Line])?
    // How often it was worked out, for a test.
    @ObservationIgnored package private(set) var pastsMade = 0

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

    // MARK: - The list

    // What runs in a session and what happened in it.
    func activity(_ row: SessionRow) -> ActivityPart {
        let (id, now) = (row.sessionId, overviews.nowMilliseconds)
        let past = ActivityPart.Past(
            row.activity, history: overviews.sessions.history(of: id),
            hasCard: overviews.hasCard(id), now: now)
        if happened?.past != past {
            happened = (past, past.lines)
            pastsMade += 1
        }
        return ActivityPart(
            row.activity, happened: happened?.lines ?? [], open: open[id] ?? [], now: now)
    }

    // The line that the keyboard is on, once it has been in the list.
    func picked(in session: String) -> ActivityPart.Line.ID? { picks[session] }
    func pick(_ line: ActivityPart.Line.ID?, in session: String) { picks[session] = line }

    // A click on an agent's line, which opens or closes it.
    func toggle(_ line: ActivityPart.Line.ID, in session: String) {
        picks[session] = line
        if open[session]?.remove(line) == nil { open[session, default: []].insert(line) }
    }

    // MARK: - The actions

    // A button of the header or the card, on the session it was drawn for.
    package func press(_ button: HeaderButton, _ sessionId: String) {
        press(button.action, sessionId)
    }

    package func press(_ action: ActionID, _ sessionId: String) {
        runner.run(action, sessionId)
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
