// What the actions say (docs/behaviour/actions.md, "Notices and errors"): the notice line, the
// error line and the failed sends.
//
// - A notice shows for showTime. An error stays until closeError or the next error. While a
//   Delete runs, its notice stays and a new notice waits (DeleteNotices). While a session command
//   checks the active list before it decides (SessionActions.isCheckingSessions), the notice line
//   says so, over any other notice.
// - A send that failed is kept for its session, apart from the error of the actions, so a second
//   failure never takes the place of the first. error has them all, each with its session's name.
// - An error comes a while after the click, so when nothing in view shows the error line by then,
//   the Selected Item panel opens. It leaves the keyboard with somebody who types (KeyboardHold).
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import Observation

// A send on its way: its session with the name it had, and when somebody asked for it.
package struct SendStart {
    package let sessionId: String
    fileprivate let name: String?
    fileprivate let asked: KeyboardHold.Ask
}

@MainActor
@Observable
package final class ActionMessages {
    // The time of a notice.
    package static let showTime = Duration.seconds(5)
    // The notice while a Delete runs after the confirmation.
    package static let deletingNotice = "Deleting the session..."
    // The notice while Resume, Resume all or Delete checks the active list before it decides.
    package static let checkingSessionsNotice = "Checking sessions..."
    // The notice when a dialog cannot open, because another dialog is open.
    package static let busyNotice = "Another dialog is open. Finish that one first."

    // Why the unsent text can't be saved is an error too.
    @ObservationIgnored private let unsent: UnsentTextStore
    // The name of a session now, or nil when it has no row.
    @ObservationIgnored private let name: (_ sessionId: String) -> String?
    @ObservationIgnored private let isCheckingSessions: () -> Bool
    @ObservationIgnored private let layout: WindowLayoutModel
    @ObservationIgnored private let keyboard: KeyboardHold
    // The text of the last failed action.
    private var actionError: String?
    // Why texts of an earlier run are missing. It stays until closeError, whatever fails after it.
    private var missingTexts: String?
    private let noticeLine: TimedLine
    @ObservationIgnored private var notices = DeleteNotices(deletingText: deletingNotice)
    // The last failed send of each session, oldest first, with the name the session had then.
    private var sendFailures: [(sessionId: String, name: String, message: String)] = []

    init(
        clock: any Clock<Duration>, unsent: UnsentTextStore, layout: WindowLayoutModel,
        keyboard: KeyboardHold,
        name: @escaping (_ sessionId: String) -> String?,
        isCheckingSessions: @escaping () -> Bool
    ) {
        self.unsent = unsent
        self.name = name
        self.isCheckingSessions = isCheckingSessions
        self.layout = layout
        self.keyboard = keyboard
        noticeLine = TimedLine(time: Self.showTime, clock: clock)
        missingTexts = unsent.problem
    }

    // MARK: - Errors

    // Why unsent text of an earlier run is missing, the text of the last failed action, why the
    // unsent text can't be saved, and each send that failed, one per line, or nil. The first stays
    // until closeError, the action's until closeError or the next error, the save's until
    // closeError or a save that works, and a send's until closeError, the next send of its session
    // or a change of its draft.
    package var error: String? { error(leavingOut: nil) }

    // The same without the failed send of one session, for a view that already shows that one.
    package func error(leavingOut sessionId: String?) -> String? {
        var lines = [missingTexts, actionError, unsent.saveProblem].compactMap(\.self)
        for failure in sendFailures where failure.sessionId != sessionId {
            let name = name(failure.sessionId) ?? failure.name
            lines.append("Message to \(withoutHiddenCharacters(name)): \(failure.message)")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // Say why something failed. asked is when somebody asked for it, or nil when nobody did.
    func showError(_ text: String, asked: KeyboardHold.Ask?) {
        actionError = text
        bringIntoView(asked)
    }

    // What the quit stopped opens nothing.
    func showError(_ refusal: ActionRefusal, _ text: String? = nil, asked: KeyboardHold.Ask?) {
        actionError = text ?? refusal.message
        if refusal != .cancelled { bringIntoView(asked) }
    }

    // The Overviews and Selected Item have the error line. Fixed always has it in its sessions
    // column.
    private func bringIntoView(_ asked: KeyboardHold.Ask?) {
        let inView = layout.layout.frames.contains {
            !$0.minimised && ($0.active == .selectedItem || $0.active.kind == .overview)
        }
        guard layout.router == nil, !inView else { return }
        keyboard.open(.selectedItem, in: layout, since: asked)
    }

    package func closeError() {
        actionError = nil
        missingTexts = nil
        unsent.hideSaveProblem()
        sendFailures = []
    }

    // Why the last send of the session failed, or nil.
    package func sendFailure(_ sessionId: String) -> String? {
        sendFailures.first { $0.sessionId == sessionId }?.message
    }

    // The send that starts now, for sendFailed: its session can be gone from the list by then.
    package func sendStarts(_ sessionId: String) -> SendStart {
        SendStart(sessionId: sessionId, name: name(sessionId), asked: keyboard.ask())
    }

    package func sendFailed(_ send: SendStart, _ refusal: ActionRefusal) {
        clearSendFailure(send.sessionId)
        let name = name(send.sessionId) ?? send.name ?? send.sessionId
        sendFailures.append((send.sessionId, name, refusal.message))
        if refusal != .cancelled { bringIntoView(send.asked) }
    }

    package func clearSendFailure(_ sessionId: String) {
        guard sendFailure(sessionId) != nil else { return }
        sendFailures.removeAll { $0.sessionId == sessionId }
    }

    // MARK: - Notices

    // The notice of an action, or nil.
    package var notice: String? {
        isCheckingSessions() ? Self.checkingSessionsNotice : noticeLine.text
    }

    #if DEBUG
    // The task of the timer of the notice line, or nil. A test waits for it.
    package var noticeTimer: Task<Void, Never>? { noticeLine.timerTask }
    #endif

    // Show a notice for showTime. While a Delete runs, the notice waits for its end.
    package func notify(_ text: String) {
        notices.notify(text)
        applyNotices()
    }

    // A dialog could not open, because another dialog is open.
    package func dialogBusy() {
        notify(Self.busyNotice)
    }

    // Show a notice until hide. A notice that comes over it goes first, and then it's back.
    func showUntilHidden(_ text: String) -> Int {
        let id = notices.showUntilHidden(text)
        applyNotices()
        return id
    }

    func hide(_ id: Int) {
        notices.hide(id)
        applyNotices()
    }

    func startDelete() {
        notices.startDelete()
        applyNotices()
    }

    func endDelete() {
        notices.endDelete()
        applyNotices()
    }

    private func applyNotices() {
        for effect in notices.takeEffects() {
            switch effect {
            case .show(let id, let text, let untilHidden):
                noticeLine.show(text, id: id, untilHidden: untilHidden)
            case .hide(let id):
                noticeLine.hide(id)
            }
        }
    }
}
