import BifrostFoundation
import BifrostLayout
import BifrostSessions
import Observation

// What the middle column shows on top: the picked session's chat, or one of the tabs after it.
package enum MiddleFront: Sendable, Equatable {
    case chat, panel(PanelID)
}

// The state of the Fixed layout (docs/behaviour/windows.md, "The fixed layout"): the picked
// session, the tabs in the middle and the right column's fold. While it's the layout model's router
// it takes each window action first (FixedRouting), so the panel layout underneath stays as it was.
//
// It follows the selection all the time, in Panels too, so the columns are right on the next
// switch, and the shell only acts on onChange while this model is the router. A newly selected
// session brings its chat to the front, but pick records the id before it selects it, so a late
// observation of that pick can't cover a panel opened straight after it.
@MainActor
@Observable
package final class FixedLayoutModel: LayoutRouter {
    // The right column's panels, top to bottom. Their bodies stay held while it's folded.
    package static let rightPanels: [PanelID] = [.reviews, .usageHud, .serviceStatus]

    // The middle's tabs after the chat, oldest first.
    package private(set) var opened: [PanelID] = []
    package private(set) var front = MiddleFront.chat
    // The window's width in layout units from the view's last layout, 0 until then.
    package private(set) var width = 0.0
    package private(set) var fold: RightColumnFold
    // Called after each change of the state above or of chatSession, and after each pick. The
    // shell sets them.
    @ObservationIgnored package var onChange: () -> Void = {}
    @ObservationIgnored package var onPick: () -> Void = {}

    @ObservationIgnored private let selection: SelectionModel
    @ObservationIgnored private let store: UIStateStore
    // The selected id the model saw last, from a pick or from the observation.
    @ObservationIgnored private var seenId: String?
    // The state onChange last went out for, so an action that changes nothing stays quiet.
    @ObservationIgnored private var told: Told?
    @ObservationIgnored private var following: Task<Void, Never>?

    package init(selection: SelectionModel, store: UIStateStore) {
        self.selection = selection
        self.store = store
        fold = RightColumnFold(folded: store.state.fixedRightFolded)
        seenId = selection.selectedId
        told = current
        follow()
    }

    isolated deinit {
        following?.cancel()
    }

    package var rightShows: Bool { fold.shows(width: width) }

    // The session whose chat the middle shows: the selected row's, when the list has it.
    package var chatSession: SessionID? {
        selection.selectedRow.flatMap { SessionID($0.sessionId) }
    }

    // The picked chat, which the row menu counts as the open one in Fixed.
    package var shownChat: SessionID? { chatSession }

    // The front panel, nil while the chat is in front. Esc reads it through the layout model.
    package var topPanel: PanelID? {
        if case .panel(let panel) = front { return panel }
        return nil
    }

    // Every panel whose body the columns hold now: the picked chat, the right column's three and
    // the middle's tabs. The view lets go of any other body, and a body the hub gives anew
    // (PanelBodiesHub.add) only needs asking for again when its panel is in here.
    package var panels: [PanelID] {
        (chatSession.map { [PanelID.chat($0)] } ?? []) + Self.rightPanels + opened
    }

    // A click on a session's row: it becomes the selection and its chat comes to the front.
    // onPick runs after every pick, also of the session already picked, so its chat can take the
    // focus again.
    package func pick(_ sessionId: String) {
        seenId = sessionId
        if selection.selectedId != sessionId { selection.selectedId = sessionId }
        front = .chat
        publish()
        onPick()
    }

    // A click on a tab. A panel that isn't one of the tabs can't come to the front.
    package func showFront(_ next: MiddleFront) {
        if case .panel(let panel) = next, !opened.contains(panel) { return }
        front = next
        publish()
    }

    package func setWidth(_ units: Double) {
        guard units != width else { return }
        width = units
        publish()
    }

    // Close a tab. When it was in front, the last one opened takes its place, else the chat.
    package func close(_ panel: PanelID) {
        guard let index = opened.firstIndex(of: panel) else { return }
        opened.remove(at: index)
        if front == .panel(panel) { front = opened.last.map(MiddleFront.panel) ?? .chat }
        publish()
    }

    // The toggle at the right of the chat header.
    package func toggleRight() {
        changeFold { $0.toggle(width: width) }
    }

    // Leaving Fixed empties the middle. The shell reopens the tabs as panels first, so their
    // bodies carry over.
    package func closeAll() {
        opened = []
        front = .chat
        publish()
    }

    package func route(_ action: WindowAction) -> Bool {
        // Closing the picked chat, from Close window or after a Stop or a Delete, clears the pick.
        // The close still goes on to the panel layout, which may hold the chat in a frame too.
        if case .close(.chat(let session)) = action, session == chatSession {
            seenId = nil
            selection.selectedId = nil
            publish()
            return false
        }
        switch FixedRouting.route(action, opened: opened) {
        case .pick(let session): pick(session.text)
        case .pickSelected:
            // Send message and Run slash command select first, so this pick counts as seen too.
            seenId = selection.selectedId
            front = .chat
            publish()
        case .showRight: changeFold { $0.show(width: width) }
        case .openInMiddle(let panel):
            opened.removeAll { $0 == panel }
            opened.append(panel)
            front = .panel(panel)
            publish()
        case .addToMiddle(let panel):
            if !opened.contains(panel) { opened.append(panel) }
            publish()
        case .closeInMiddle(let panel):
            close(panel)
            // Only the hub closes a module's panel through the layout, when the module stops or
            // goes, as when Developer mode goes off, so a frame of the hidden layout that holds
            // the panel as well closes too, as it would in Panels.
            if panel.kind == .module { return false }
        case .closeFront: if let topPanel { close(topPanel) }
        case .drop: break
        case .passThrough: return false
        }
        return true
    }

    // Only the user's own fold goes in ui-state.json. A narrow window never changes folded, so
    // its fold isn't saved.
    private func changeFold(_ make: (inout RightColumnFold) -> Void) {
        var next = fold
        make(&next)
        guard next != fold else { return }
        if next.folded != fold.folded { store.change { $0.fixedRightFolded = next.folded } }
        fold = next
        publish()
    }

    // Reading chatSession as well as the id means a change of the rows comes through too, but
    // only a new selected id brings the chat to the front.
    private func follow() {
        let changes = Observations { [weak self] in
            self.map { Followed(selectedId: $0.selection.selectedId, chat: $0.chatSession) }
        }
        following = Task { [weak self] in
            for await next in changes {
                guard let self, let next else { return }
                if let id = next.selectedId, id != seenId { front = .chat }
                seenId = next.selectedId
                publish()
            }
        }
    }

    private var current: Told {
        Told(opened: opened, front: front, width: width, fold: fold, chat: chatSession)
    }

    private func publish() {
        let now = current
        guard now != told else { return }
        told = now
        onChange()
    }
}

private struct Told: Equatable {
    var opened: [PanelID]
    var front: MiddleFront
    var width: Double
    var fold: RightColumnFold
    var chat: SessionID?
}

private struct Followed: Sendable {
    var selectedId: String?
    var chat: SessionID?
}
