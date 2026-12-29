import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostWindows

// The switch between the panels and the Fixed layout (docs/behaviour/windows.md, "The fixed
// layout"). Its view is made the first time the window enters Fixed, from Settings > General >
// Layout or at a start with Fixed saved in ui-state.json. While Fixed owns the window the canvas is
// suspended and hidden, the layout model asks Fixed about each action first, the dialogs sit over
// the columns and the chats follow the picked session, so the panel layout underneath comes back
// exactly as it was.
@MainActor
final class LayoutSwitch {
    // Fixed's model, its sessions column and chat header, and its view after the first entry.
    let fixed: FixedLayoutModel
    private let sessions: FixedSessionsModel
    private let header: FixedChatHeaderModel
    private(set) var view: FixedLayoutView?
    // The chat in front of Fixed's middle at its last change, so only a chat that comes to the
    // front takes the focus.
    private var chatInFront: SessionID?
    private let layout: WindowLayoutModel
    private let store: UIStateStore
    private let canvas: CanvasView
    private let content: ShellContentView
    private let bodies: PanelBodiesHub
    private let dialogs: NSView
    private let look: PanelLook
    // What shows has changed, so the chats follow it, a chat to give the keyboard focus to, and the
    // panel with the focus may be another one now (focusedPanel). The shell sets the three.
    var syncChats: @MainActor () -> Void = {}
    var focusChat: @MainActor (SessionID?) -> Void = { _ in }
    var tellFocus: @MainActor () -> Void = {}

    init(
        fixed: FixedLayoutModel, sessions: FixedSessionsModel, header: FixedChatHeaderModel,
        layout: WindowLayoutModel, store: UIStateStore, canvas: CanvasView,
        content: ShellContentView, bodies: PanelBodiesHub, dialogs: NSView,
        look: PanelLook
    ) {
        self.fixed = fixed
        self.sessions = sessions
        self.header = header
        self.layout = layout
        self.store = store
        self.canvas = canvas
        self.content = content
        self.bodies = bodies
        self.dialogs = dialogs
        self.look = look
        fixed.onChange = { [weak self] in self?.changed() }
        fixed.onPick = { [weak self] in self?.picked() }
    }

    // True while Fixed has the window.
    var isFixed: Bool { layout.router === fixed }

    // The panel with the focus: the focused frame's active panel in Panels or the session in its
    // Overview that has the keyboard, or nil after a click
    // on the canvas's background, and the front tab in Fixed, or nil while the chat is in front.
    var focusedPanel: PanelID? {
        isFixed ? fixed.topPanel : layout.layout.focusedPanel
    }

    // Switch the window between the panels and the Fixed layout, and keep the choice in
    // ui-state.json. The panel layout, the named layouts and the modules stay as they are, and a
    // switch to the layout the window already shows does nothing.
    func set(_ mode: LayoutMode) {
        guard (mode == .fixed) != isFixed else { return }
        store.change { $0.layoutMode = mode }
        // Leaving brings the middle's tabs back as panels.
        switch mode {
        case .fixed: enterFixed()
        case .panels: leaveFixed()
        }
    }

    // Fixed takes the window. The canvas stops moving bodies, and the layout model asks Fixed about
    // each action first. The dialogs move over the columns, the canvas letting go of their layer
    // first as its setter takes the old one out. The view lays out before it fills, so its model
    // knows the width, then the chats follow the pick, which takes the focus when it's in front.
    func enterFixed() {
        let view = self.view ?? makeView()
        chatInFront = nil
        canvas.isSuspended = true
        layout.router = fixed
        canvas.dialogLayer = nil
        view.dialogLayer = dialogs
        content.showFixed(view)
        view.layoutSubtreeIfNeeded()
        view.update()
        syncChats()
        focusPickedChat()
        tellFocus()
    }

    // Back to the panels. Fixed stops being the router first, so its changes from here on don't
    // reach its view. Each tab of the middle that no frame holds opens as a panel, the front one
    // last so it ends up on top, before the view lets go, so its body carries over to the canvas
    // with whatever it holds, such as an unsent review draft. Then the middle empties, the view
    // hands back every body before it leaves the window, and the dialogs go back over the canvas,
    // Fixed letting go of their layer first. One full sync of the canvas puts each body back in
    // its frame, and the chats follow the panel layout again, with the focused frame's chat
    // taking the focus.
    private func leaveFixed() {
        let front = fixed.topPanel
        let tabs = fixed.opened.filter { $0 != front } + (front.map { [$0] } ?? [])
        layout.router = nil
        // The front tab opens even when a frame holds it, which brings that frame to the top.
        for panel in tabs where panel == front || !layout.layout.isOpen(panel) {
            layout.apply(.open(panel))
        }
        fixed.closeAll()
        view?.tearDown()
        view?.dialogLayer = nil
        canvas.dialogLayer = dialogs
        content.showFixed(nil)
        canvas.isSuspended = false
        chatInFront = nil
        syncChats()
        if case .chat(let session) = layout.layout.focusedPanel { focusChat(session) }
        tellFocus()
    }

    // Fixed's view, made on the first entry. Its columns borrow the bodies of the one hub, so a
    // panel never gets a second body, and a body it lets go of while a frame still holds its
    // panel goes to the canvas.
    private func makeView() -> FixedLayoutView {
        let view = FixedLayoutView(
            model: fixed, bodies: bodies, layout: layout, look: look,
            sessions: FixedSessionsView.host(sessions),
            chatHeader: FixedChatHeader.host(header))
        view.handBack = { [weak canvas] panel, body in canvas?.adopt(panel, body: body) }
        self.view = view
        return view
    }

    // A change of Fixed's model. It follows the selection in Panels too, so only a change while
    // Fixed owns the window counts: the view shows it, the chats follow, a chat that comes to
    // the front takes the focus and the hub hears which tab is in front.
    private func changed() {
        guard isFixed else { return }
        view?.update()
        syncChats()
        focusPickedChat()
        tellFocus()
    }

    // A pick, also of the session already picked, gives its chat the focus again, as a click on
    // a chat's frame does in Panels.
    private func picked() {
        guard isFixed else { return }
        focusChat(fixed.chatSession)
    }

    // The picked chat takes the focus when it comes to the front of the middle: on entry, a new
    // pick or a click on its tab.
    private func focusPickedChat() {
        let front = fixed.front == .chat ? fixed.chatSession : nil
        defer { chatInFront = front }
        guard let front, front != chatInFront else { return }
        focusChat(front)
    }

    // New bodies of the hub. Fixed asks again only for those its columns hold.
    func reloadBodies(_ panels: [PanelID]) {
        let held = Set(fixed.panels)
        view?.reloadBodies(panels.filter(held.contains))
    }
}
