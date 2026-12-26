// The starts of new sessions, for the New session dialog, Hand over and a module
// (docs/behaviour/actions.md, "New session").
//
// - New session (beginSession) ends for its dialog when the start is accepted, so the dialog
//   closes at once. The rest of the start runs in a task (RunTasks). Until the session list has
//   the row of the start, the Overview shows the start as a Starting row (starting). At the end,
//   a good start selects the new row and opens its chat, and a failed start shows its reason in
//   the error line. Either way it leaves the keyboard with somebody who went on typing meanwhile
//   (KeyboardHold).
// - A New session in a folder that Claude Code doesn't trust keeps its Starting row while the
//   trust window asks (askTrust). When the window is done, the same start runs once more and claude
//   judges again. Hand over, a module's start and a resume never open the window.
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import Observation

// Whether a start's claude --bg has given its short id yet.
@MainActor
private final class LaunchMark {
    var done = false
}

@MainActor
@Observable
package final class SessionStarter {
    @ObservationIgnored private let actions: SessionActions
    @ObservationIgnored private let layout: WindowLayoutModel
    @ObservationIgnored private let selection: SelectionModel
    @ObservationIgnored private let uiState: UIStateStore
    @ObservationIgnored private let unsent: UnsentTextStore
    @ObservationIgnored private let messages: ActionMessages
    @ObservationIgnored private let tasks: RunTasks
    @ObservationIgnored private let keyboard: KeyboardHold

    // The New session starts that run after the close of their dialog, in their order.
    package private(set) var starting: [StartingSession] = []
    @ObservationIgnored private var startCount = 0
    // The values of the last New session when it failed after its dialog closed, for the next
    // dialog. The prompt is with the unsent text, which keeps it through a restart too.
    @ObservationIgnored package var failed: NewSessionSpec?
    // Ask the user in the trust window if they trust the folder, and wait until that's done, with a
    // trust or without one. false: the window already asks about another folder. The shell sets it
    // (TrustPanels.ask). With none, a refused start just fails.
    @ObservationIgnored package var askTrust:
        ((RefusedFolder, KeyboardHold.Ask) async -> Bool)?

    init(
        actions: SessionActions, layout: WindowLayoutModel, selection: SelectionModel,
        uiState: UIStateStore, unsent: UnsentTextStore, messages: ActionMessages, tasks: RunTasks,
        keyboard: KeyboardHold
    ) {
        self.actions = actions
        self.layout = layout
        self.selection = selection
        self.uiState = uiState
        self.unsent = unsent
        self.messages = messages
        self.tasks = tasks
        self.keyboard = keyboard
    }

    // Start a new session and wait for its end, for Hand over, after a start that already runs. The
    // result is the row ID of the new session.
    package func startSession(_ spec: NewSessionSpec) async throws(ActionRefusal) -> String {
        try await actions.newSessionInTurn(spec)
    }

    // Start a new session for someone other than the New session dialog, wait for its end, then
    // select its row and open its chat as a New session does. launched gets the session's short
    // id the moment claude --bg gives it, before the wait for the row. A start that fails once
    // claude --bg has ended well may still bring a session up, and whoever asked has nothing left
    // to show that in, so the error line gives the reason, as it does for a New session. The New
    // session history keeps nothing of it, as the user didn't pick these values in the dialog.
    package func startAndOpen(
        _ spec: NewSessionSpec, launched: @escaping @MainActor (String) -> Void = { _ in }
    ) async throws(ActionRefusal) -> String {
        let launch = LaunchMark()
        let sessionId: String
        do throws(ActionRefusal) {
            sessionId = try await actions.newSession(spec) { step in
                guard case .launched(let shortId) = step else { return }
                launch.done = true
                launched(shortId.text)
            }
        } catch {
            if launch.done || error == .startGaveNoId { startFailed(spec.name, error, asked: nil) }
            throw error
        }
        selectAndOpen(sessionId, asked: nil)
        return sessionId
    }

    // Start a new session for the New session dialog. The call ends when the start is accepted
    // (StartStep.accepted), or with the refusal before that step, so the dialog can close at
    // once. The rest of the start runs in a task (runStart).
    // A start that waits for the user's trust counts as running, so its prompt stays the only one
    // on its way, and the trust window comes to the front.
    package func beginSession(_ spec: NewSessionSpec) async throws(ActionRefusal) {
        if starting.contains(where: { $0.refused != nil }) {
            layout.apply(.open(.trust))
            throw .trustOpen
        }
        startCount += 1
        let (number, asked) = (startCount, keyboard.ask())
        let result = await withCheckedContinuation { continuation in
            let acceptance = StartAcceptance(continuation)
            tasks.start { [weak self] in
                await self?.runStart(spec, number: number, asked: asked, acceptance)
                // A starter that went away also ends the wait. A second end does nothing.
                acceptance.end(.failure(.cancelled))
            }
        }
        try result.get()
    }

    // The start of beginSession. At the acceptance, the start goes into starting and the dialog
    // gets its end. claude --bg then gives the short ID of the start, and the Overview shows the
    // real row in place of the Starting row as soon as the session list has it. At the end, the
    // start leaves starting. A refusal before the acceptance goes to the dialog. A failure after
    // it goes to the error line. A refusal for trust asks the user and runs the start once more,
    // whatever Bifrost's own read of the trust says, because claude is the judge of it. A second
    // refusal is the failure. A session that's only slow keeps its Starting row while it can still
    // come up, so nobody takes it for gone and starts it again. Its chat doesn't open that late.
    private func runStart(
        _ spec: NewSessionSpec, number: Int, asked: KeyboardHold.Ask,
        _ acceptance: StartAcceptance
    ) async {
        var result = await launch(spec, number: number, acceptance)
        if case .failure(.trust) = result, let askTrust,
            let refused = starting.first(where: { $0.id == number })?.refused
        {
            if await askTrust(refused, asked) {
                result = await launch(spec, number: number, acceptance)
            } else {
                result = .failure(.trustOpen)
            }
        }
        if case .failure(.notStarted(let shortId)) = result {
            startFailed(spec.name, .notStarted(shortId: shortId), asked: asked)
            await actions.waitForLateStart(shortId)
            starting.removeAll { $0.id == number }
            return
        }
        // A session that has its ID has the prompt too, so there's nothing to start again.
        let launched = starting.first { $0.id == number }?.shortId != nil
        starting.removeAll { $0.id == number }
        switch result {
        case .success(let sessionId):
            sessionStarted(spec, sessionId: sessionId, asked: asked)
        case .failure(let error) where acceptance.isWaiting:
            acceptance.end(.failure(error))
        case .failure(let error):
            // After the launch there's no prompt left to bring back.
            unsent.startEnded(worked: false)
            if !launched { failed = spec }
            startFailed(spec.name, error, asked: asked)
        }
    }

    // One run of the start with its steps.
    private func launch(_ spec: NewSessionSpec, number: Int, _ acceptance: StartAcceptance)
        async -> Result<String, ActionRefusal>
    {
        do throws(ActionRefusal) {
            return .success(
                try await actions.newSession(spec) { [weak self] step in
                    switch step {
                    case .accepted:
                        self?.accepted(spec, number: number)
                        acceptance.end(.success(()))
                    case .launched(let shortId):
                        // The session has the prompt now, so it never starts a second time.
                        self?.unsent.startEnded(worked: true)
                        self?.changeStart(number) { $0.shortId = shortId }
                    case .refused(let folder):
                        self?.changeStart(number) { $0.refused = folder }
                    }
                })
        } catch {
            return .failure(error)
        }
    }

    // claude --bg starts now. The second run of a start that waited for trust keeps its row, and
    // its prompt is already on its way.
    private func accepted(_ spec: NewSessionSpec, number: Int) {
        guard !starting.contains(where: { $0.id == number }) else {
            changeStart(number) { $0.refused = nil }
            return
        }
        failed = nil
        starting.append(StartingSession(id: number, name: spec.name, cwd: spec.cwd))
        unsent.startAccepted(spec.prompt)
    }

    private func changeStart(_ number: Int, _ change: (inout StartingSession) -> Void) {
        guard let index = starting.firstIndex(where: { $0.id == number }) else { return }
        change(&starting[index])
    }

    // Show why a start failed.
    private func startFailed(
        _ name: String, _ error: ActionRefusal, asked: KeyboardHold.Ask?
    ) {
        messages.showError(error, Self.startFailedText(name: name, error), asked: asked)
    }

    // The text of the error line when a start fails after its dialog closed.
    package static func startFailedText(name: String, _ error: ActionRefusal) -> String {
        if case .notStarted(let shortId) = error {
            return "\(name) isn't up after 30 seconds, but may still start. Run claude logs "
                + "\(shortId.text) to see why."
        }
        return "\(name) didn't start. \(error.message)"
    }

    // After a good start: the history keeps the folder, the model and the mode, the new row is
    // selected, and its chat opens.
    private func sessionStarted(
        _ spec: NewSessionSpec, sessionId: String, asked: KeyboardHold.Ask
    ) {
        uiState.change {
            $0.dialogHistory = $0.dialogHistory.remembering(
                cwd: spec.cwd, model: spec.model, mode: spec.permissionMode)
        }
        selectAndOpen(sessionId, asked: asked)
    }

    // The selection stays too while somebody types, as their send box and the session keys follow
    // it.
    private func selectAndOpen(_ sessionId: String, asked: KeyboardHold.Ask?) {
        guard let session = SessionID(sessionId) else { return }
        if keyboard.open(.chat(session), in: layout, since: asked) {
            selection.selectedId = sessionId
        }
    }
}

// The wait of beginSession for the acceptance of its start. It resumes its waiter one time: at
// the acceptance, or with the refusal before it. A later end does nothing.
@MainActor
private final class StartAcceptance {
    private var waiter: CheckedContinuation<Result<Void, ActionRefusal>, Never>?

    init(_ waiter: CheckedContinuation<Result<Void, ActionRefusal>, Never>) {
        self.waiter = waiter
    }

    // True until the first end.
    var isWaiting: Bool { waiter != nil }

    func end(_ result: Result<Void, ActionRefusal>) {
        waiter?.resume(returning: result)
        waiter = nil
    }
}
