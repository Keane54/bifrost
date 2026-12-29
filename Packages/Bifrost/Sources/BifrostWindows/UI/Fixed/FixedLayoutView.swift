// The window's content in the Fixed layout (docs/behaviour/windows.md, "The fixed layout"): the
// sessions column, the middle with its tabs, the chat header and either the picked chat or the
// front panel under it, and the right column's Reviews, Usage and Service status boxes. The shell
// puts it over the side bar and the suspended canvas, and calls update() on each change of the
// model.
//
// It shows the same bodies the canvas does, from the one PanelBodies, so a panel never gets a
// second body. The canvas moves no body while it's suspended, so the view simply takes the ones it
// shows. Only the front body of the middle is in the window, the others are held, as the canvas
// does with a stack's back tabs, so a module tab behind another stops drawing, as its host tells
// the hub when it leaves the window, and draws again from a snapshot when it's back in front. The
// tab strip shows the front tab's badges and actions itself (FixedTabStrip), so a module tab has
// them with no title bar. A body that leaves the model's panels is taken out, and only let
// go when no frame of the hidden layout holds it. One a frame still holds goes to the canvas
// (handBack), which may never have asked for it if the panel is a back tab there, so the canvas
// puts it back in its frame when the panels come back and lets go of it when the panel closes.
import AppKit
import BifrostLayout
import BifrostLook
import QuartzCore
import SwiftUI

@MainActor
package final class FixedLayoutView: NSView {
    private let model: FixedLayoutModel
    private let bodies: any PanelBodies
    private let windowLayout: WindowLayoutModel
    private let look: PanelLook
    private let sessions: NSView
    private let chatHeader: NSView

    let sessionsBox: FixedBoxView
    let middleBox: FixedBoxView
    // Reviews, Usage and Service status, top to bottom, as FixedLayoutModel.rightPanels.
    let rightBoxes: [FixedBoxView]
    let tabStrip: PassiveHostingView<FixedTabStrip>
    let emptyMiddle: PassiveHostingView<FixedEmptyMiddle>
    // The middle's front body: the chat under the header, or the front panel under the tabs.
    private let middleBody = FixedBodyHost()
    // Every body the view asked for and hasn't let go of, shown or not.
    private var held: [PanelID: NSView] = [:]
    // True from tearDown() until the view next moves in or out of a window, so a late update()
    // on the way out can't ask for a body again.
    private var tornDown = false
    // Takes a body the view lets go of while a frame of the hidden layout still holds its panel.
    // The shell hands it to the canvas (CanvasView.adopt).
    package var handBack: (PanelID, NSView) -> Void = { _, _ in }

    // The overlay of the dialogs (DialogHost.view), over the whole view and above the columns, as
    // CanvasView.dialogLayer is. On a switch whoever holds it lets go first, and letting go here
    // only takes it out of this view, so a late let-go can't pull it out of the canvas.
    package var dialogLayer: NSView? {
        didSet {
            if let oldValue, oldValue.superview === self { oldValue.removeFromSuperview() }
            guard let dialogLayer else { return }
            dialogLayer.frame = bounds
            dialogLayer.autoresizingMask = [.width, .height]
            addSubview(dialogLayer)
        }
    }

    // sessions and chatHeader are the hosts of the sessions column and the chat's header.
    package init(
        model: FixedLayoutModel, bodies: any PanelBodies, layout: WindowLayoutModel,
        look: PanelLook, sessions: NSView, chatHeader: NSView
    ) {
        self.model = model
        self.bodies = bodies
        windowLayout = layout
        self.look = look
        self.sessions = sessions
        self.chatHeader = chatHeader
        let metrics = look.metrics
        let transparency = look.panelTransparency
        func box(_ title: String?) -> FixedBoxView {
            FixedBoxView(title: title, metrics: metrics, transparency: transparency)
        }
        sessionsBox = box(nil)
        middleBox = box(nil)
        rightBoxes = [
            box(PanelTitle.of(.reviews, rows: [])), box(FixedTexts.usage),
            box(PanelTitle.of(.serviceStatus, rows: [])),
        ]
        tabStrip = PassiveHostingView(
            rootView: FixedTabStrip(model: model, bodies: bodies, look: look))
        emptyMiddle = PassiveHostingView(rootView: FixedEmptyMiddle(look: look))
        super.init(frame: .zero)
        wantsLayer = true
        tabStrip.sizingOptions = []
        emptyMiddle.sizingOptions = []
        sessionsBox.content.show(sessions)
        // The middle's parts sit side by side in its content, placed by place().
        for view in [middleBody, emptyMiddle, chatHeader, tabStrip] as [NSView] {
            view.isHidden = view === emptyMiddle || view === tabStrip
            middleBox.content.addSubview(view)
        }
        for view in [sessionsBox, middleBox] + rightBoxes { addSubview(view) }
        for view in rightBoxes { view.isHidden = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }

    // Show the model: the bodies, the tabs and the frames. It does nothing out of the window, as
    // the model keeps following the selection in Panels and the canvas has the bodies then, nor
    // after tearDown() while the view is still on its way out.
    package func update() {
        guard window != nil, !tornDown else { return }
        let rightShows = model.rightShows
        for (box, panel) in zip(rightBoxes, FixedLayoutModel.rightPanels) {
            box.content.show(rightShows ? body(for: panel) : nil)
        }
        let chat = model.chatSession.map(PanelID.chat)
        let front: PanelID?
        switch model.front {
        case .chat: front = chat
        case .panel(let panel): front = panel
        }
        emptyMiddle.isHidden = model.front != .chat || chat != nil
        tabStrip.isHidden = model.opened.isEmpty
        middleBody.show(front.map(body(for:)))
        letGo(keeping: Set(model.panels))
        place()
    }

    // A new Interface scale or Panel transparency. The SwiftUI parts read the look themselves.
    package func applyLook() {
        let metrics = look.metrics
        for box in [sessionsBox, middleBox] + rightBoxes {
            box.apply(metrics: metrics, transparency: look.panelTransparency)
        }
        needsLayout = true
    }

    // Leaving Fixed: every body comes out so the canvas can put it back in its frame, and the
    // ones no frame holds are let go.
    package func tearDown() {
        tornDown = true
        for (panel, view) in held.sorted(by: { $0.key < $1.key }) {
            letGo(panel, view)
        }
        held = [:]
    }

    // Each move in or out of a window starts afresh, so the next entry shows the model again.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tornDown = false
    }

    // The bodies gave new bodies for these panels (PanelBodiesHub.add). The old views aren't
    // bodies any more, so they go with no release and update() asks for the new ones.
    package func reloadBodies(_ panels: [PanelID]) {
        var dropped = false
        for panel in panels {
            guard let view = held.removeValue(forKey: panel) else { continue }
            if view.isDescendant(of: self) { view.removeFromSuperview() }
            dropped = true
        }
        if dropped { update() }
    }

    private func body(for panel: PanelID) -> NSView {
        if let view = held[panel] { return view }
        let view = bodies.body(for: panel)
        held[panel] = view
        return view
    }

    // Take out each body the columns don't hold now.
    private func letGo(keeping wanted: Set<PanelID>) {
        let gone = held.filter { !wanted.contains($0.key) }
        for (panel, view) in gone.sorted(by: { $0.key < $1.key }) {
            held[panel] = nil
            letGo(panel, view)
        }
    }

    // A body that leaves: the canvas gets it while the panel layout still has its panel open, else
    // it's let go. A closed trust tab says no to its question, and so does Heimdall's. A frame of
    // the hidden layout with the panel closes too, or the question would stay open where nobody can
    // see it.
    private func letGo(_ panel: PanelID, _ view: NSView) {
        if view.isDescendant(of: self) { view.removeFromSuperview() }
        if [.trust, .heimdall].contains(panel), !tornDown { windowLayout.apply(.close(panel)) }
        if windowLayout.layout.isOpen(panel) {
            handBack(panel, view)
        } else {
            bodies.releaseBody(for: panel)
        }
    }

    // MARK: - The frames

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        dialogLayer?.frame = bounds
        needsLayout = true
    }

    // The width in layout units goes to the model, which folds the right column on a narrow
    // window. A change calls onChange, so the shell's update() runs from here during a resize.
    override package func layout() {
        super.layout()
        let size = look.metrics.units(bounds.size)
        if size.w > 0 { model.setWidth(size.w) }
        place()
    }

    // The columns and the boxes from FixedLayoutRules, on the device pixels as the canvas puts
    // its frames, then the middle's parts inside its border.
    private func place() {
        let metrics = look.metrics
        let frames = FixedLayoutRules.frames(
            in: metrics.units(bounds.size), rightShows: model.rightShows)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        put(sessionsBox, at: frames.sessions)
        put(middleBox, at: frames.middle)
        for box in rightBoxes where box.isHidden != (frames.right == nil) {
            box.isHidden = frames.right == nil
        }
        if let right = frames.right {
            let boxes = FixedLayoutRules.boxes(in: right)
            for (box, rect) in zip(rightBoxes, [boxes.reviews, boxes.usage, boxes.status]) {
                put(box, at: rect)
            }
        }
        placeMiddle(metrics)
        CATransaction.commit()
    }

    private func put(_ view: NSView, at rect: LayoutRect) {
        let target = backingAlignedRect(
            look.metrics.points(rect), options: .alignAllEdgesNearest)
        if view.frame != target { view.frame = target }
    }

    // The tabs on top while there are any, then the header, which always shows so the right
    // column's toggle stays in reach, then the chat or the front panel. The empty text takes the
    // chat's place.
    private func placeMiddle(_ metrics: CanvasMetrics) {
        let inner = middleBox.content.bounds
        var top: CGFloat = 0
        if !tabStrip.isHidden {
            let bar = min(inner.height, metrics.points(Geometry.titleHeight))
            set(tabStrip, CGRect(x: 0, y: 0, width: inner.width, height: bar))
            top = bar
        }
        let height = min(inner.height - top, metrics.points(FixedLayoutRules.chatHeaderHeight))
        set(chatHeader, CGRect(x: 0, y: top, width: inner.width, height: height))
        top += height
        let rest = CGRect(x: 0, y: top, width: inner.width, height: max(0, inner.height - top))
        set(middleBody, rest)
        set(emptyMiddle, rest)
    }

    private func set(_ view: NSView, _ frame: CGRect) {
        if view.frame != frame { view.frame = frame }
    }
}

// The middle with no picked session: a short text in the middle, as an empty panel has it.
struct FixedEmptyMiddle: View {
    let text = FixedTexts.emptyMiddle
    let look: PanelLook

    var body: some View {
        let metrics = look.metrics
        Text(text)
            .font(.system(size: metrics.points(14)))
            .foregroundStyle(ThemeTokens.textDim.color)
            .multilineTextAlignment(.center)
            .padding(metrics.points(24))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
