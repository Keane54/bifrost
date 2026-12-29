// The panel area of the window in AppKit (docs/behaviour/windows.md): the frames in z-order, the
// move, the resize, the snap marks, the drop outline, the blur rule (Overlap) and the minimise to
// the side bar. The layout of WindowLayoutModel holds the z-order and the drag state, and FrameDrag
// has the rules of the drag. The side bar is SwiftUI (SideBarView).
//
// The canvas gives the layout its bounds: the size of the view in layout units. It shows the shown
// rects of the layout at the points of the Interface scale. A drag moves only the view of the
// dragged frame, with no implicit animation. The layout gets the rect only at the end.
//
// The owner of the model gives each change of the model to modelChanged(_:), before the other parts
// get it (the shell in the app, the canvas fixture in the tests). So the bodies are in their frames
// before the chats get the layout.
//
// The chats give the voice level of each chat that listens (setDictation). A frame shows the green
// look while the chat of its active panel listens.
//
// The canvas follows the titles, the title badges and the title bar actions of the panels in the
// frames with Observations: a new name of a session row shows in its tab and its title bar at
// once, and so does a new count on Refresh.
//
// The frame that has the focus (WindowLayout.focusedFrame) shows the focus look. A press on the
// background of the canvas takes the focus from all panels (pressed(_:)).
//
// From the start of a drag or a resize to its end, the window does not update its cursor rects.
// Each step of a drag moves the frame view, and a move marks the cursor rects as not valid. AppKit
// then makes all cursor rects of the window again at each display cycle, on the main thread.
// Without this work, a drag of the bench missed no frames. The cursor of the press stays during the
// drag. The end of the drag, a cancel and the loss of the key state of the window turn the cursor
// rects on again. The owner of the window tells the canvas of the loss of the key state
// (windowResignedKey).
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSettings
import Observation
import QuartzCore

// The settings that the canvas uses.
nonisolated public struct CanvasSettings: Sendable, Equatable {
    // The snap distance of a drag, in layout units.
    package var snapDistance: Int
    // The panel transparency in percent.
    package var panelTransparency: Int
    // The Interface scale in percent.
    package var interfaceScale: Int
    // The kind of the blur behind a frame that covers a lower frame.
    package var blur: BlurKind

    public init(
        snapDistance: Int = 8, panelTransparency: Int = 15, interfaceScale: Int = 100,
        blur: BlurKind = .backdrop
    ) {
        self.snapDistance = snapDistance
        self.panelTransparency = panelTransparency
        self.interfaceScale = interfaceScale
        self.blur = blur
    }

    // The values of the settings. No setting holds the blur kind (user decision).
    public init(_ settings: Settings, blur: BlurKind) {
        self.init(
            snapDistance: settings.snapDistance, panelTransparency: settings.panelTransparency,
            interfaceScale: settings.interfaceScale, blur: blur)
    }
}

public final class CanvasView: NSView {
    let model: WindowLayoutModel
    private let bodies: any PanelBodies
    package private(set) var settings: CanvasSettings
    package private(set) var metrics: CanvasMetrics

    private var frameViews: [FrameID: FrameView] = [:]
    // The body views that the canvas asked for, by panel. A panel in no frame gives its body back.
    private var bodyViews: [PanelID: NSView] = [:]
    // The marks and the outline are above all frames.
    let marks = SnapMarksView()
    let outline = DropOutlineView()
    #if DEBUG
    // The number of full updates of the frames, for the tests. A drag step makes none.
    private(set) var syncCount = 0
    #endif
    // The Bifrost menu of the window: the Panel menu of each frame shows on it. Another part of
    // the window can use it too, so one menu shows at a time.
    package let bifrostMenu: BifrostMenu
    // The look of the menu: the Interface scale of the canvas.
    private let menuLook: PanelLook
    // The model of the Overviews, for the Overview items of the Panel menu. With no model, the
    // Panel menu of an Overview has only Lock. The app sets it.
    package var overviews: OverviewModel? {
        didSet {
            overviews?.menu = bifrostMenu
            overviews?.canvas = self
        }
    }
    // The card of a session in an Overview: above the frames and under the dialogs. The app sets
    // it.
    package var cardLayer: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let cardLayer else { return }
            cardLayer.frame = bounds
            cardLayer.autoresizingMask = [.width, .height]
            addSubview(cardLayer, positioned: .above, relativeTo: outline)
        }
    }
    // The overlay of the dialogs (DialogHost.view): above the frames and the marks, over the
    // whole canvas. nil until the app sets it.
    package var dialogLayer: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let dialogLayer else { return }
            dialogLayer.frame = bounds
            dialogLayer.autoresizingMask = [.width, .height]
            addSubview(dialogLayer)
        }
    }
    // True while another view owns the window (the Fixed layout borrows the bodies). The canvas
    // then moves and releases no body, so a body that view took stays put through a layout or
    // settings change, and one full sync puts everything back when it's false again.
    package var isSuspended = false {
        didSet {
            if oldValue && !isSuspended { sync(animated: false) }
        }
    }
    // The task that follows the titles, the badges and the actions of the panels in the frames.
    private var labelsFollow: Task<Void, Never>?
    // The title, the badges and the actions of each panel of the frames that show, as the frames
    // show them.
    private var shownLabels: [PanelID: PanelLabel] = [:]
    // The voice level of each chat panel that listens.
    private var dictation: [PanelID: Double] = [:]
    // The session that's dragged, until it's released or Esc.
    private var carried: PanelID?
    private var escapes: Any?
    private lazy var dragView: SessionDragView = {
        let view = SessionDragView(
            model: model,
            head: { [weak self] in self?.head($0) ?? SessionHead(panel: $0, name: "") },
            look: menuLook)
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        return view
    }()
    // The window whose cursor rects a drag turned off.
    private weak var heldCursorRects: NSWindow?

    public init(model: WindowLayoutModel, bodies: any PanelBodies, settings: CanvasSettings) {
        self.model = model
        self.bodies = bodies
        self.settings = settings
        metrics = CanvasMetrics(interfaceScale: settings.interfaceScale)
        let look = PanelLook()
        look.interfaceScale = settings.interfaceScale
        menuLook = look
        bifrostMenu = BifrostMenu(look: look, tooltips: .shared, clock: ContinuousClock())
        super.init(frame: .zero)
        wantsLayer = true
        // The area clips its content: a glow above a frame at the top edge does not draw outside
        // the canvas.
        clipsToBounds = true
        model.snapDistance = Double(settings.snapDistance)
        addSubview(marks)
        addSubview(outline)
        sync(animated: false)
        followLabels()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit {
        releaseCursorRects()
        watchEscape(false)
        labelsFollow?.cancel()
    }

    // Show a change of the model: a new layout, or the start or the end of a drag.
    public func modelChanged(_ change: WindowLayoutModel.Change) {
        switch change {
        case .layout: sync(animated: true)
        case .dragStarted: holdCursorRects()
        case .dragEnded: dragEnded()
        case .wentTo(let panel): flash(panel)
        }
    }

    override public var isFlipped: Bool { true }

    // Apply new settings: the snap of the next drag, the transparency, the scale and the blur.
    public func apply(_ settings: CanvasSettings) {
        self.settings = settings
        metrics = CanvasMetrics(interfaceScale: settings.interfaceScale)
        menuLook.interfaceScale = settings.interfaceScale
        model.snapDistance = Double(settings.snapDistance)
        for view in frameViews.values {
            view.apply(
                metrics: metrics, transparency: settings.panelTransparency, blur: settings.blur)
        }
        updateBounds()
        sync(animated: false)
    }

    // The view of a frame, or nil when the layout has no such frame.
    func frameView(_ id: FrameID) -> FrameView? { frameViews[id] }

    // The voice level of a chat panel that listens, or nil when it does not listen. The frame
    // whose active panel it is shows the green look.
    public func setDictation(_ panel: PanelID, level: Double?) {
        dictation[panel] = level
        applyDictation()
    }

    private func applyDictation() {
        for frame in model.layout.shownFrames {
            let inside = model.layout.inside[frame.active]?.shown ?? []
            let level = ([frame.active] + inside).lazy.compactMap { self.dictation[$0] }.first
            frameViews[frame.id]?.setDictation(level)
        }
    }

    // Ask the bodies again for the titles, the badges and the actions of the panels, and show them
    // in the tabs and the title bars. The canvas does this itself at each
    // change of an observed value that a title reads (followLabels()). A test with bodies that
    // are not observable calls it.
    public func reloadTitles() {
        let layout = model.layout
        shownLabels = currentLabels(layout)
        update(layout.shownFrames, of: layout, animated: false)
    }

    // Show the labels of now in the frames, and which of them has the focus.
    private func update(_ frames: [LayoutFrame], of layout: WindowLayout, animated: Bool) {
        let titles = shownLabels.mapValues(\.title)
        let badges = shownLabels.mapValues(\.badges)
        let actions = shownLabels.mapValues(\.actions)
        let heads = shownLabels.compactMapValues(\.head)
        let focused = layout.focusedFrame?.id
        for frame in frames {
            var overview: InsideOverview?
            if frame.active.kind == .overview {
                let sessions = layout.inside[frame.active] ?? OverviewSessions()
                overview = InsideOverview(
                    list: layout.list, sessions: sessions,
                    heads: heads.filter { sessions.contains($0.key) },
                    isStack: frame.panels.count > 1)
            }
            frameViews[frame.id]?.update(
                frame, titles: titles, badges: badges, actions: actions, overview: overview,
                top: frame.id == focused, animated: animated)
            frameViews[frame.id]?.titleBar.setMoves(
                frame.active.kind == .chat && layout.lastOverview != nil)
        }
    }

    // Follow the titles, the badges and the actions of the panels of the frames that show: the
    // name of a session row, the count on a module's Refresh. A change shows at once.
    // A change of the layout already shows the labels of now, so only a label that differs from
    // the shown label reloads the titles.
    private func followLabels() {
        let changes = Observations { [weak self] in
            self.map { $0.currentLabels($0.model.layout) }
        }
        labelsFollow = Task { [weak self] in
            for await labels in changes {
                guard let self, let labels else { return }
                if labels != shownLabels { reloadTitles() }
            }
        }
    }

    // The title, the badges and the actions of each panel of the frames that show, and the header
    // of each session inside an Overview.
    private func currentLabels(_ layout: WindowLayout) -> [PanelID: PanelLabel] {
        var labels: [PanelID: PanelLabel] = [:]
        for frame in layout.shownFrames {
            for panel in frame.panels {
                labels[panel] = PanelLabel(
                    title: bodies.title(for: panel), badges: bodies.titleBadges(for: panel),
                    actions: bodies.titleActions(for: panel).map(ActionLabel.init))
            }
            for panel in layout.inside[frame.active]?.all ?? [] {
                let head = head(panel)
                labels[panel] = PanelLabel(title: head.name, badges: [], actions: [], head: head)
            }
        }
        return labels
    }

    private func head(_ panel: PanelID) -> SessionHead {
        var head = SessionHead(panel: panel, name: bodies.title(for: panel))
        if case .chat(let session) = panel, let line = overviews?.line(of: session.text) {
            head.project = line.project
            head.sign = line.sign
            head.isDismissed = line.isDismissed
        }
        return head
    }


    // MARK: - The bounds

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        marks.frame = bounds
        cardLayer?.frame = bounds
        dialogLayer?.frame = bounds
        updateBounds()
    }

    // The layout gets the size of the area in whole layout units. In an area with no size, each
    // frame would show with a size of 0, so the canvas ignores such a size.
    private func updateBounds() {
        let size = metrics.units(bounds.size)
        guard size.w > 0, size.h > 0 else { return }
        model.apply(.bounds(size))
    }

    // MARK: - The frames

    // Show the layout: a view for each frame, in z-order, with its shown rect (or the live rect
    // of a drag), its look, its blur and the body of its active panel. A panel that left the
    // last frame gives its body back.
    //
    // A body that moves to another frame never leaves the window, so a terminal keeps its state
    // and the keyboard focus. So the views of new frames go into the canvas before the bodies
    // move (a tear-out), a frame removes the body that it does not show only after each body
    // moved, and the views of frames that are gone go last (a stack).
    private func sync(animated: Bool) {
        guard !isSuspended else { return }
        #if DEBUG
        syncCount += 1
        #endif
        let layout = model.layout
        let shown = layout.shownFrames
        let focus = focusInBody()
        for frame in shown where frameViews[frame.id] == nil {
            addSubview(makeView(frame.id), positioned: .below, relativeTo: marks)
        }
        var ordered: [NSView] = []
        shownLabels = currentLabels(layout)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        update(shown, of: layout, animated: animated)
        for frame in shown {
            guard let view = frameViews[frame.id] else { continue }
            let rect = model.drag.flatMap { $0.frame == frame.id ? $0.live : nil } ?? frame.rect
            let target = aligned(rect)
            if view.frame != target { view.frame = target }
            view.show(body: body(for: frame.active))
            view.panes.show(bodies: body(for:))
            ordered.append(view)
        }
        CATransaction.commit()
        // Each body moved to its frame. Now the frames remove the bodies that they do not show.
        for view in frameViews.values { view.removeOtherBodies() }
        let ids = Set(shown.map(\.id))
        let gone = frameViews.filter { !ids.contains($0.key) }
        for view in gone.values {
            // The display link of the look keeps a view: the look stops first.
            view.setDictation(nil)
            view.removeFromSuperview()
            frameViews[view.id] = nil
        }
        // Reorder the subviews without a remove: the setter keeps the views that stay.
        let drag = dragView.superview === self ? dragView : nil
        let wanted =
            ordered + [drag, marks, outline, cardLayer, dialogLayer].compactMap(\.self)
        if subviews != wanted { subviews = wanted }
        updateBlur()
        applyDictation()
        // The frames that changed lay out now, in one pass. So each body has the size of its
        // frame before the chats get the layout.
        layoutSubtreeIfNeeded()
        releaseBodies(of: layout)
        // A body that moved keeps the keyboard focus. A body that left the window (a tab that is
        // not active now, a closed panel) or that is hidden (a minimised frame) loses it.
        if let focus, let window, focus.window === window, !focus.isHiddenOrHasHiddenAncestor,
            window.firstResponder !== focus
        {
            window.makeFirstResponder(focus)
        }
    }

    // The first responder when it is a body or a view in a body, else nil.
    private func focusInBody() -> NSView? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        let inBody = bodyViews.values.contains { responder.isDescendant(of: $0) }
        return inBody ? responder : nil
    }

    // A rect in layout units as a rect in points on the device pixels. At a scale such as 90 %,
    // one unit is not a whole number of pixels, and an edge between two pixels looks soft.
    func aligned(_ rect: LayoutRect) -> CGRect {
        backingAlignedRect(metrics.points(rect), options: .alignAllEdgesNearest)
    }

    private func makeView(_ id: FrameID) -> FrameView {
        let view = FrameView(
            id: id, blur: settings.blur, metrics: metrics,
            transparency: settings.panelTransparency)
        view.canvas = self
        frameViews[id] = view
        return view
    }

    // The bodies of the panels gave new bodies for these panels, for example for the panels of
    // a part that came after the start (PanelBodiesHub.add). The canvas drops its old view of
    // each panel and shows the new body. The old views are not bodies of the panels now, so the
    // bodies get no release.
    package func reloadBodies(_ panels: [PanelID]) {
        var dropped = false
        for panel in panels {
            guard let view = bodyViews.removeValue(forKey: panel) else { continue }
            view.removeFromSuperview()
            dropped = true
        }
        if dropped { sync(animated: false) }
    }

    // Take a body that another view (Fixed) asked for while its panel sat in a frame here,
    // perhaps as a back tab the canvas never showed. The canvas owns it from now on, so the frame
    // shows it when the panel is active and the canvas lets go of it when the panel leaves the
    // layout. An older body the canvas still has for the panel goes, with no release: the panel
    // closed and opened again in Fixed, which let go of that body and got a new one.
    package func adopt(_ panel: PanelID, body view: NSView) {
        if let old = bodyViews[panel], old !== view { old.removeFromSuperview() }
        bodyViews[panel] = view
    }

    private func body(for panel: PanelID) -> NSView {
        if let view = bodyViews[panel] { return view }
        let view = bodies.body(for: panel)
        bodyViews[panel] = view
        return view
    }

    private func releaseBodies(of layout: WindowLayout) {
        let panels = Set(layout.openPanels)
        let gone = bodyViews.filter { !panels.contains($0.key) }
        for (panel, view) in gone.sorted(by: { $0.key < $1.key }) {
            view.removeFromSuperview()
            bodyViews[panel] = nil
            bodies.releaseBody(for: panel)
        }
    }

    // Only a frame over a lower frame that shows gets the blur (Overlap). During a drag, the live
    // rect of the dragged frame counts.
    private func updateBlur() {
        let live = model.drag.flatMap { drag in
            drag.live.map { LiveRect(frame: drag.frame, rect: $0) }
        }
        let blurred = blurredFrames(model.layout.shownFrames, live: live)
        for view in frameViews.values {
            view.setBlur(blurred.contains(view.id))
        }
    }

    // MARK: - The drag

    // The point of an event in layout units, in the coordinates of the canvas.
    private func point(_ event: NSEvent) -> LayoutPoint {
        let p = convert(event.locationInWindow, from: nil)
        let percent = Double(metrics.interfaceScale)
        return LayoutPoint(x: Double(p.x) * 100 / percent, y: Double(p.y) * 100 / percent)
    }

    // A press on a frame brings it to the front.
    func focus(_ id: FrameID) {
        model.apply(.focus(id))
    }

    // The keyboard or a press went to the view. Anywhere in an Overview but in one of its sessions,
    // that takes the keyboard from the session that had it there. The panel that has the keyboard
    // is also the one in front, so Close Panel closes that one.
    func went(to view: NSView) {
        guard let overview = overview(around: view),
            let frame = model.layout.frame(of: overview)
        else { return }
        model.apply(.focusList(overview))
        if model.layout.focusedFrame?.id != frame.id { focus(frame.id) }
    }

    // The Overview that the view belongs to, with its bars and its card, or nil for a view in one
    // of its sessions or somewhere else.
    private func overview(around view: NSView) -> PanelID? {
        var next: NSView? = view
        while let around = next, around !== self {
            if around is SessionPane { return nil }
            if around === cardLayer { return overviews?.card?.panel ?? model.layout.lastOverview }
            if let frame = around as? FrameView {
                let active = model.layout.frames.first { $0.id == frame.id }?.active
                return active?.kind == .overview ? active : nil
            }
            next = around.superview
        }
        return nil
    }

    func beginDrag(_ id: FrameID, mode: DragMode, event: NSEvent) -> Bool {
        // The title of a session can go back into an Overview.
        if model.layout.frames.first(where: { $0.id == id })?.active.kind == .chat {
            showDragView()
        }
        return model.beginDrag(frame: id, mode: mode, at: point(event))
    }

    func dragged(_ event: NSEvent) {
        moveDrag(to: point(event))
    }

    // One step of a drag at a point in layout units, in the coordinates of the canvas. A pointer
    // step and a step of the debug bench use it.
    package func moveDrag(to point: LayoutPoint) {
        guard model.drag != nil else { return }
        model.moveDrag(to: point)
        drawDrag()
    }

    func released(_ event: NSEvent) {
        guard model.drag != nil else { return }
        model.endDrag(at: point(event))
    }

    // One step of the drag: only the dragged frame moves. The marks and the outline show the
    // result of a release here.
    private func drawDrag() {
        guard let drag = model.drag else { return }
        let layout = model.layout
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let view = frameViews[drag.frame],
            let frame = layout.shownFrames.first(where: { $0.id == drag.frame })
        {
            let target = aligned(drag.live ?? frame.rect)
            if view.frame != target { view.frame = target }
        }
        marks.show(drag.marks, bounds: layout.bounds, metrics: metrics)
        let bar = drag.dropTarget.flatMap { id in
            layout.shownFrames.first { $0.id == id }.map { layout.titleBar(of: $0) }
        }
        outline.show(bar.map(aligned), metrics: metrics)
        CATransaction.commit()
        updateBlur()
    }

    // At the end of a drag, the cursor rects of the window go on again, the marks and the
    // outline go, and each frame shows its layout rect.
    private func dragEnded() {
        releaseCursorRects()
        marks.show([], bounds: model.layout.bounds, metrics: metrics)
        outline.show(nil, metrics: metrics)
        sync(animated: true)
    }

    // Turn off the cursor rects of the window until the end of the drag, or until the window
    // stops being the key window.
    private func holdCursorRects() {
        guard heldCursorRects == nil, let window else { return }
        window.disableCursorRects()
        heldCursorRects = window
    }

    // The window stopped being the key window: its cursor rects go on again. The drag goes on.
    public func windowResignedKey() {
        releaseCursorRects()
    }

    // Turn on the cursor rects again, and make them again for the new frames.
    private func releaseCursorRects() {
        guard let window = heldCursorRects else { return }
        heldCursorRects = nil
        window.enableCursorRects()
        window.resetCursorRects()
    }

    // MARK: - A session that's dragged

    private func showDragView() {
        guard dragView.superview == nil else { return }
        dragView.frame = bounds
        addSubview(dragView, positioned: .below, relativeTo: marks)
    }

    func pickUp(_ chat: PanelID) {
        showDragView()
        // The row under the pointer can be in the card, so that only closes after the drag.
        cardLayer?.alphaValue = 0
        carried = chat
        watchEscape(true)
    }

    func carry(to event: NSEvent) {
        if let carried { model.dragSession(carried, to: point(event)) }
    }

    func putDown() { dropCarried(cancelled: false) }

    private func dropCarried(cancelled: Bool) {
        guard carried != nil else { return }
        carried = nil
        overviews?.closeCard()
        cardLayer?.alphaValue = 1
        watchEscape(false)
        model.endSessionDrag(cancelled: cancelled)
    }

    // The keyboard can be in a chat during a drag, and Esc would stop its session there.
    private func watchEscape(_ isOn: Bool) {
        if isOn, escapes == nil {
            escapes = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, carried != nil,
                    KeyEvent(event, isComposing: false)?.key == .named(.escape)
                else { return event }
                dropCarried(cancelled: true)
                return nil
            }
        } else if !isOn, let escapes {
            NSEvent.removeMonitor(escapes)
            self.escapes = nil
        }
    }

    // It was open already, so its edge lights up for a moment and shows where.
    private func flash(_ panel: PanelID) {
        guard !isSuspended,
            let rect = model.layout.shownFrames.lazy
                .compactMap({ self.frameViews[$0.id]?.rect(of: panel, active: $0.active) }).first
        else { return }
        let light = FlashView(frame: rect)
        light.layer?.borderWidth = metrics.points(1)
        addSubview(light, positioned: .below, relativeTo: marks)
        Task { await light.fade() }
    }

    // MARK: - A press on the background

    // A press of each mouse button on the canvas. The canvas gets a press on its background, and
    // also a press on a frame that a view gives to the next responder (for example a right press
    // on a frame). The press then goes on up the responder chain.
    override public func mouseDown(with event: NSEvent) {
        pressed(event)
        super.mouseDown(with: event)
    }

    override public func rightMouseDown(with event: NSEvent) {
        pressed(event)
        super.rightMouseDown(with: event)
    }

    override public func otherMouseDown(with event: NSEvent) {
        pressed(event)
        super.otherMouseDown(with: event)
    }

    // A click on the background also acts when the window is not the key window, for example the
    // click that brings Bifrost to the front from another app. AppKit asks only the hit view, so
    // a click on a frame keeps the rule of macOS: that click only makes the window key.
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        event.map(isOnBackground) ?? false
    }

    // A press on the background takes the key focus from all panels (docs/behaviour/windows.md,
    // "Frames and panels"). The window becomes the first responder, so no chat terminal and no
    // field of a panel gets a later key, and the keys of the window act (for example Esc opens
    // Settings). Then no frame has the focus, so the top frame loses the focus look and no chat is
    // focused.
    private func pressed(_ event: NSEvent) {
        guard let window, isOnBackground(event) else { return }
        // A dialog that opens shows its overlay, but SwiftUI draws the backdrop only at its next
        // update. A press that comes before that update can have the canvas as its hit view. Such
        // a press must not take the focus from the frames: at the close, the dialog gives the old
        // first responder (for example a chat terminal) the focus again.
        if (window as? BifrostWindow)?.dialogIsOpen == true { return }
        // A field that does not end its edit keeps the focus, and then its frame keeps it too.
        guard window.makeFirstResponder(nil) else { return }
        model.apply(.dropFocus)
    }

    // True when the hit view of the event is the canvas itself. A press on a frame is not on the
    // background. While a dialog shows, its overlay covers the canvas, so no press is on the
    // background. A press outside a Bifrost menu closes the menu first (BifrostMenu): the press
    // outside the Panel menu then goes on and can be on the background, and the press outside a
    // context menu stops at the close.
    private func isOnBackground(_ event: NSEvent) -> Bool {
        guard let superview else { return false }
        return hitTest(superview.convert(event.locationInWindow, from: nil)) === self
    }

    // MARK: - The title bar buttons

    // The Panel menu of the frame, below its menu button. The menu of an Overview also has the
    // Overview items, and the menu of a frame whose title bar hasn't room for its actions has
    // those actions, asked for again each time the menu reads them.
    func showMenu(for id: FrameID, from button: NSView) {
        guard let window = button.window else { return }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        showMenu(for: id, at: .below(rect, rightEdge: true), in: window)
    }

    // The same at the pointer, for an Overview with folder tabs. That has no title bar, so the menu
    // has what its buttons do too.
    func showMenu(for id: FrameID, at event: NSEvent) {
        guard let window = event.window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        showMenu(
            for: id, at: .point(point), in: window,
            minimise: { [weak self] in self?.model.apply(.minimise(id)) },
            close: { [weak self] in self?.closeActive(of: id) })
    }

    private func showMenu(
        for id: FrameID, at place: BifrostMenu.Placement, in window: NSWindow,
        minimise: (() -> Void)? = nil, close: (() -> Void)? = nil
    ) {
        guard let frame = model.layout.frames.first(where: { $0.id == id }) else { return }
        let layout = model
        FrameMenu.show(
            on: bifrostMenu, at: place, in: window,
            locked: { layout.layout.frames.first { $0.id == id }?.locked ?? false },
            setLocked: { layout.apply(.lock(id, $0)) }, overview: overviewItems(frame.active),
            actions: { [weak self] in self?.actionsInMenu(of: id) ?? [] }, minimise: minimise,
            close: close)
    }

    // The actions of the frame's active panel that its title bar hasn't room for, as the bodies
    // give them now, in order.
    private func actionsInMenu(of id: FrameID) -> [TitleAction] {
        guard let keys = frameViews[id]?.titleBar.actionsInMenu.map(\.key), !keys.isEmpty,
            let frame = model.layout.frames.first(where: { $0.id == id })
        else { return [] }
        return bodies.titleActions(for: frame.active).filter { keys.contains($0.key) }
    }

    // Run the action with the key of the frame's active panel. The bodies give the actions again,
    // so the click runs the action of now, and nothing runs when that action has gone since.
    func performAction(of id: FrameID, key: String) {
        guard let frame = model.layout.frames.first(where: { $0.id == id }) else { return }
        bodies.titleActions(for: frame.active).first { $0.key == key }?.run()
    }

    // The Overview items of the Panel menu of a frame whose active panel is an Overview, else nil.
    private func overviewItems(_ panel: PanelID) -> OverviewMenuItems? {
        guard panel.kind == .overview, let overviews else { return nil }
        return OverviewMenuItems(
            dismissed: { overviews.dismissedCount }, restore: { overviews.restoreAll() },
            showsDetails: {
                overviews.overviewLook.style == .tabs ? nil : overviews.showsDetails(panel)
            },
            toggleDetails: { overviews.toggleDetails(panel) })
    }

    // A session with a panel of its own goes back to the tabs of the Overview.
    func moveActive(of id: FrameID) {
        guard let frame = model.layout.frames.first(where: { $0.id == id }) else { return }
        model.apply(.tab(frame.active))
    }

    // Close closes the active panel of the frame.
    func closeActive(of id: FrameID) {
        guard let frame = model.layout.frames.first(where: { $0.id == id }) else { return }
        model.apply(.close(frame.active))
    }

    // MARK: - Accessibility: a group of the frames that show

    override public func isAccessibilityElement() -> Bool { true }
    override public func accessibilityRole() -> NSAccessibility.Role? { .group }
    override public func accessibilityLabel() -> String? { "Panels" }

    override public func accessibilityChildren() -> [Any]? {
        subviews.compactMap { $0 as? FrameView }.filter { !$0.isHidden }
    }
}

// The title, the badges and the actions of a panel, as its tab and its frame show them. The actions
// keep only what shows, as their closures can't be compared.
private struct PanelLabel: Equatable {
    var title: String
    var badges: [String]
    var actions: [ActionLabel]
    // For a session inside an Overview.
    var head: SessionHead?
}

// The light on a session that was open already.
private final class FlashView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderColor = Look.accent.cgColor
        layer?.backgroundColor = Look.accent.opacity(0.08).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func fade() async {
        await NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.9
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 0
        }
        removeFromSuperview()
    }
}
