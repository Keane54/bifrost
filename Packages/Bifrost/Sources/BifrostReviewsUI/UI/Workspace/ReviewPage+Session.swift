// The agent's session in the PR Workspace (docs/behaviour/review-window.md, "The session"): when
// it's there, and what its head and Discuss do. SessionSplit has the place for it, and the shell
// lends the chat, as one session has one chat whichever window it's in.
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostReviews
import BifrostSessions

package struct PageSession: Sendable, Equatable {
    package var id: SessionID
    package var state: SessionState

    package init(id: SessionID, state: SessionState) {
        self.id = id
        self.state = state
    }
}

struct SessionPlace: Sendable, Equatable {
    var isBeside = false
    // Always true for one at the side, as there's always room under the code.
    var canMove = true
}

// What the shell does for the session in this window.
@MainActor
package struct SessionSeat {
    // Takes the chat out of the main window and gives its view, and lets it go again.
    package var take: (SessionID) -> NSView?
    package var leave: (SessionID) -> Void
    package var focus: (SessionID) -> Void
    // Puts text in its prompt without sending it. Gives back why it couldn't.
    package var put: (SessionID, String) async -> InputRefusal?
    package var dictationKey: () -> KeyCode?

    package init(
        take: @escaping (SessionID) -> NSView?, leave: @escaping (SessionID) -> Void,
        focus: @escaping (SessionID) -> Void,
        put: @escaping (SessionID, String) async -> InputRefusal?,
        dictationKey: @escaping () -> KeyCode?
    ) {
        self.take = take
        self.leave = leave
        self.focus = focus
        self.put = put
        self.dictationKey = dictationKey
    }
}

extension ReviewPage {
    // The one that's up beside the open pull request. nil: there's none, or it has ended.
    package var session: PageSession? {
        guard let pr, let id = openSessions[pr], let now = links.session(pr), now.id == id
        else { return nil }
        return now
    }

    package func openSession() {
        guard let pr else { return }
        guard links.seat != nil, let now = links.session(pr) else {
            links.openSession(pr)?()
            return
        }
        wantsTable = false
        openSessions[pr] = now.id
        showSession()
        focusSession()
    }

    // The session itself goes on.
    package func closeSession() {
        guard let pr else { return }
        openSessions[pr] = nil
        sessionTrouble = nil
        showSession()
    }

    func moveSession() {
        guard sessionPlace.canMove else { return }
        files.choices.sessionIsBeside = !sessionPlace.isBeside
        showSession()
    }

    // The main window takes the chat, and that closes it here.
    func openInMainWindow() {
        guard let pr else { return }
        links.openSession(pr)?()
    }

    // It has opened in the main window.
    package func sessionLeft(_ id: SessionID) {
        openSessions = openSessions.filter { $0.value != id }
        sessionTrouble = nil
        sessionListens = false
    }

    // MARK: - Update findings

    // nil: there's nothing the findings don't have yet, and nothing to say about the last update.
    var findingsUpdate: FindingsUpdate? {
        guard let pr, session != nil, !links.readsOnly, let update = links.agent(pr)?.update,
            update.hasFailed || update.hasTalked || update.change != nil || hasNews(since: update)
        else { return nil }
        return update
    }

    // Somebody else has written on GitHub since the agent read it.
    func hasNews(since update: FindingsUpdate) -> Bool {
        guard let read = update.readAt, let talk = facts.talk?.value else { return false }
        return talk.newestWord(besides: viewer).map { $0 > read } ?? false
    }

    func updateFindings() {
        guard let pr, findingsUpdate?.canStart == true else { return }
        links.run(.updateFindings(pr))
    }

    // MARK: - Discuss

    package var canDiscuss: Bool {
        guard links.seat != nil, let pr else { return false }
        return links.session(pr) != nil
    }

    // Opens the session with what the finding is about in its prompt, for you to go on from.
    package func discuss(_ id: String) {
        guard let saved = findings.finding(id), canDiscuss else { return }
        openSession()
        guard let session, let seat = links.seat else { return }
        let text = AgentText.about(
            AgentReviewText.parts(saved.current.body).title, saved.finding.place)
        sessionTrouble = nil
        let last = putting
        putting = Task { [weak self] in
            await last?.value
            let refusal = await seat.put(session.id, text)
            guard let self, let refusal, self.session?.id == session.id else { return }
            sessionTrouble = AgentText.notPut(refusal)
        }
    }
}
