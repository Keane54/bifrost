import BifrostFoundation
import Observation

// Another view that can own the window in place of the panels, such as the Fixed layout. While it's
// set, the layout model asks it about each action first, so the panel layout underneath stays as
// it was and comes back unchanged.
@MainActor
public protocol LayoutRouter: AnyObject {
    // True when the router handled the action, so the layout leaves it alone.
    func route(_ action: WindowAction) -> Bool
    // The panel that shows on top in the router's view, for the Esc rule, or nil.
    var topPanel: PanelID? { get }
    // The session whose chat the router's view holds, which the row menu counts as the open
    // chat, or nil.
    var shownChat: SessionID? { get }
}

// The window layout on the main actor. The model holds the layout and the drag. The rules are in
// the Model folder (WindowLayout, FrameDrag). SwiftUI views, such as the side bar, observe the
// layout. The model is in this module, so each feature module that opens or closes a panel, for
// example the Reviews panel, can use it.
// The owner of the model sets one receiver, onChange, that gets each change at once and in order:
// the canvas must move the bodies before the chats get the layout, and the UI store must hold its
// saves from the press of a drag.
@MainActor
@Observable
public final class WindowLayoutModel {
    // A change that the receiver gets.
    nonisolated public enum Change: Equatable, Sendable {
        // The layout changed. The model has the new layout.
        case layout
        // A drag started. Only one drag runs at a time.
        case dragStarted
        // The drag ended. A release applied its rect or its stack first.
        case dragEnded
        // Somebody opened a session that was open already, so its edge shows where it is.
        case wentTo(PanelID)
    }

    public private(set) var layout: WindowLayout
    // What the canvas draws during a drag, or nil when no drag runs.
    package private(set) var drag: DragView?
    // Where a session that's dragged goes, while it isn't in a frame of its own that moves along.
    package private(set) var sessionDrag: SessionDrag?
    // The snap distance of the next drag, in layout units (the Snap distance setting). A drag
    // keeps the value of its start.
    package var snapDistance = Geometry.snapDistance
    // The one receiver of the changes. The owner sets it (the shell in the app).
    @ObservationIgnored public var onChange: ((Change) -> Void)?
    // The view that owns the window now, asked first about each action, or nil while the panels
    // show. It's weak as the shell owns that view's model.
    @ObservationIgnored public weak var router: (any LayoutRouter)?

    // Sees each action before the router. True when it took the action, as the shell does with the
    // open of Settings, which has a window of its own.
    @ObservationIgnored package var intercept: (@MainActor (WindowAction) -> Bool)?

    // The rules of the drag that runs.
    @ObservationIgnored private var core: FrameDrag?

    public init(layout: WindowLayout) {
        self.layout = layout
    }

    // True when Settings shows on top, which Esc and the Settings search key read: the router's
    // top panel while a router owns the window, as the panel layout is hidden then, else the
    // active panel of the top frame that shows.
    package var settingsOnTop: Bool {
        if let router { return router.topPanel == .settings }
        return layout.topFrame?.active.kind == .settings
    }

    // True when the session's chat is open as the window shows it: the router's chat while a
    // router owns the window, else a chat with a panel of its own or in an Overview. The row menu's
    // Open and Close window read it.
    package func chatShown(_ session: SessionID) -> Bool {
        if let router { return router.shownChat == session }
        return layout.isOpen(.chat(session))
    }

    // True when sessions can open in an Overview, or beside each other there.
    package var hasOverview: Bool { router == nil && layout.lastOverview != nil }

    // Apply the action to the layout. An action that changes nothing sends no change. A drag
    // ends when its frame closes, goes to the side bar or becomes locked. The end is a cancel,
    // so it applies no rect. An action the router takes never reaches the layout.
    public func apply(_ action: WindowAction) {
        if intercept?(action) == true { return }
        if let router, router.route(action) { return }
        let wentTo = layout.place(from: action)
        var next = layout
        if next.apply(action) {
            layout = next
            onChange?(.layout)
            if let core, !canDrag(core.frame) { endDrag(at: nil) }
        }
        if let wentTo { onChange?(.wentTo(wentTo)) }
    }

    // Start a drag at a point in layout units, in the coordinates of the canvas. The result is
    // false when a drag runs, or when the frame is unknown, locked or minimised.
    package func beginDrag(frame: FrameID, mode: DragMode, at point: LayoutPoint) -> Bool {
        guard core == nil,
            let started = FrameDrag(
                layout: layout, frame: frame, mode: mode, at: point, snap: snapDistance)
        else { return false }
        core = started
        drag = DragView(frame: frame, live: nil, marks: [], dropTarget: nil)
        onChange?(.dragStarted)
        return true
    }

    // One pointer step. Only a tear-out changes the layout during a drag. It applies .unstack,
    // and the receiver gets the new layout at once.
    package func moveDrag(to point: LayoutPoint) {
        guard var current = core else { return }
        var next = layout
        let frame = current.frame
        let view = current.move(to: point, layout: &next)
        core = current
        // FrameDrag changes its frame only when the tear-out applied .unstack.
        if current.frame != frame {
            layout = next
            onChange?(.layout)
        }
        if view != drag { drag = view }
    }

    // The end of the drag at a point, or a cancel for nil. A release applies the stack or the
    // snapped rect. A cancel applies the last drawn rect with no snap.
    package func endDrag(at point: LayoutPoint?) {
        guard let current = core else { return }
        let end = current.end(at: point, layout: layout)
        core = nil
        drag = nil
        switch end {
        case .nothing: break
        case .setRect(let id, let rect): apply(.setRect(id, rect))
        case .stack(let id, let target): apply(.stack(id, onto: target))
        case .drop(let drop): apply(drop.action)
        }
        onChange?(.dragEnded)
    }

    // A session on its way out of a list, a tab or a title. Nothing changes until it's released.
    package func dragSession(_ chat: PanelID, to point: LayoutPoint) {
        guard core == nil else { return }
        let next = SessionDrag(chat: chat, point: point, drop: layout.drop(of: chat, at: point))
        if next != sessionDrag { sessionDrag = next }
    }

    // A release does what the outline showed. A cancel, and a release where there was none, does
    // nothing.
    package func endSessionDrag(cancelled: Bool = false) {
        guard let drag = sessionDrag else { return }
        sessionDrag = nil
        if !cancelled, let drop = drag.drop { apply(drop.action) }
    }

    private func canDrag(_ id: FrameID) -> Bool {
        guard let frame = layout.frames.first(where: { $0.id == id }) else { return false }
        return !frame.locked && !frame.minimised
    }
}

extension WindowLayoutModel {
    // Open the chat of a session, or bring the frame of its chat to the front: the open action
    // of a row and of the open key. A text that is not a session ID opens nothing.
    package func openChat(_ sessionId: String) {
        guard let session = SessionID(sessionId) else { return }
        apply(.open(.chat(session)))
    }
}

extension WindowLayoutModel {
    // Keep the current layout in the store (behaviour list: docs/behaviour/windows.md). Each new
    // layout goes into the store, and the store saves 500 ms after the last change. A drag
    // holds the saves, so a drag writes no file.
    public func save(_ change: Change, to store: UIStateStore) {
        switch change {
        case .layout: store.change { $0.current = layout.snapshot }
        case .dragStarted: store.holdSaves(true)
        case .dragEnded: store.holdSaves(false)
        case .wentTo: break
        }
    }
}

// The layout at the start of the app: the current layout of ui-state.json, else the default
// layout. The default layout is overview:1 at the Overview rect, then the Selected Item at the
// Selected Item rect, on top. The canvas must have its size first, so the opens and the rects
// apply to the bounds of the area.
extension WindowLayoutModel {
    // The rect of overview:1 in the default layout.
    package static let overviewRect = LayoutRect(x: 16, y: 16, w: 760, h: 360)
    // The rect of the Selected Item in the default layout: at the right of the Overview, with a
    // gap of 16, at the default size of the panel.
    package static let selectedRect = LayoutRect(
        x: overviewRect.x + overviewRect.w + 16, y: overviewRect.y,
        w: PanelKind.selectedItem.defaultSize.w, h: PanelKind.selectedItem.defaultSize.h)

    public func applyStartLayout(_ current: LayoutSnapshot?) {
        if let current {
            apply(.load(current))
            return
        }
        let frames: [(PanelID, LayoutRect)] = [
            (.overview(1), Self.overviewRect), (.selectedItem, Self.selectedRect),
        ]
        for (panel, rect) in frames {
            apply(.open(panel))
            if let frame = layout.frame(of: panel) { apply(.setRect(frame.id, rect)) }
        }
    }
}
