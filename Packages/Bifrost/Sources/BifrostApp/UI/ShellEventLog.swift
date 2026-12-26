// The ways out of the Event log and into it (docs/behaviour/panels.md, "The Event log panel"):
// from a row to its session, pull request, module or setting, and from the Reviews panels to the
// row of what went wrong.
import BifrostFoundation
import BifrostLayout
import BifrostReviews
import BifrostReviewsUI
import BifrostSessions
import BifrostSettings
import BifrostWindows
import Heimdall

extension Shell {
    static let clearLogConfirm = ConfirmText(
        title: "Clear the Event log?",
        body: "Deletes the whole log from this Mac. This can't be undone.",
        confirm: "Clear")

    func wireEventLog(_ panels: EventLogPanels) {
        let log = services.eventLog
        panels.links = EventLogLinks(
            canOpen: { [weak self] in self?.canOpenFromLog($0) == true },
            open: { [weak self] in self?.openFromLog($0) },
            openSetting: { [weak self] in self?.openSettingsFromEventLog(at: $0) },
            openLiveDetails: { [weak self] in self?.openSettingsFromEventLog() },
            clear: { [dialogs] in
                Task {
                    guard
                        await dialogs.confirm(
                            Self.clearLogConfirm, openFolder: nil, onBusy: {})
                    else { return }
                    log.clear()
                }
            })
        reviews.links.hasProblem = { log.hasProblem(.pr($0.text)) }
        reviews.links.showInLog = { [layout] in
            log.show(.pr($0.text))
            layout.apply(.open(.eventLog))
        }
    }

    private func canOpenFromLog(_ subject: LogSubject) -> Bool {
        switch subject {
        case .session(let id): services.sessions.rows.contains { $0.sessionId == id }
        case .pr(let text): reviewRow(text) != nil
        case .module(let id): modules.hub.entry(id)?.manifest.panels.isEmpty == false
        }
    }

    private func reviewRow(_ text: String) -> ReviewRow? {
        guard let pr = PRKey(text: text) else { return nil }
        let snapshot = reviews.links.snapshot()
        return (snapshot.toReview + snapshot.mine + snapshot.reviewed + snapshot.closed)
            .first { $0.id == pr }
    }

    private func openFromLog(_ subject: LogSubject) {
        switch subject {
        case .session(let id):
            selection.selectedId = id
            runner?.run(.open, id)
        case .pr(let text):
            guard let row = reviewRow(text) else { return }
            layout.apply(.open(.reviews))
            reviews.shown?.tab = row.tab
        case .module(let id):
            guard let panel = modules.hub.entry(id)?.manifest.panels.first else { return }
            layout.apply(.open(.module(id: id, panel: panel.id)))
        }
    }
}
