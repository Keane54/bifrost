// The agent's session in the review window (docs/behaviour/review-window.md, "The session"). One
// session has one chat, so it's lent to one window at a time: opening it here closes it in the main
// window, and opening it there takes it out of here. The attach goes along each time.
import AppKit
import BifrostChat
import BifrostFoundation
import BifrostLayout
import BifrostReviews
import BifrostReviewsUI
import BifrostSessions
import BifrostWindows

extension Shell {
    func seatSessions(_ links: ReviewPageLinks) {
        links.session = { [weak self] pr in
            guard let self, let row = reviews.links.session(pr),
                let id = SessionID(row.sessionId)
            else { return nil }
            // The session itself only knows of a prompt, and not of a question in its text.
            let asks = services.reviews?.store?.state.prs[pr]?.round?.askedAt != nil
            return PageSession(id: id, state: asks ? .needsYou : row.state)
        }
        links.seat = SessionSeat(
            take: { [weak self] in self?.takeReviewChat($0) },
            leave: { [weak self] in self?.leaveReviewChat($0) },
            focus: { [weak self] in self?.focusChat($0) },
            put: { [weak self] session, text in
                do throws(InputRefusal) {
                    try await self?.chats.put(text, in: session)
                    return nil
                } catch {
                    return error
                }
            },
            dictationKey: { [weak self] in self?.filter.dictationKey })
    }

    // It's the review window's before the main one lets go, so the attach never ends in between.
    private func takeReviewChat(_ session: SessionID) -> NSView? {
        reviewChat = session
        layout.apply(.close(.chat(session)))
        syncChats()
        return reviewChat == session ? chats.body(for: .chat(session)) : nil
    }

    private func leaveReviewChat(_ session: SessionID) {
        guard reviewChat == session else { return }
        reviewChat = nil
        reviewWindow?.page.sessionListens = false
        syncChats()
        if chats.terminal(session.text) == nil { chats.releaseBody(for: .chat(session)) }
    }

    // The main window's chats with the one in the review window. One the main window has opened
    // since is the main window's.
    func withReviewChat(_ main: MainChats) -> MainChats {
        guard let session = reviewChat else { return main }
        guard !main.open.contains(session) else {
            reviewChat = nil
            reviewWindow?.page.sessionLeft(session)
            return main
        }
        var all = main
        all.open.append(session)
        // It's as large as its place. The keys only go there when you do.
        all.views[session.text] = ChatView(visible: true, focused: true, takesKeys: false)
        return all
    }

    func reviewChatListens(_ panel: PanelID, _ listens: Bool) {
        guard case .chat(let session) = panel, session == reviewChat else { return }
        reviewWindow?.page.sessionListens = listens
    }
}
