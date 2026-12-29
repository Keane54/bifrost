// The body of an Overview panel (docs/behaviour/overview.md): the list of all sessions
// (OverviewListView), and with tiles the line under them when something went wrong and for a few
// seconds a note over them about what was just done. Folder tabs have a tab for the first, and the
// second is in OverviewCardLayer.
//
// While the body is in a window, it follows the model with Observations: each change of a value
// that it shows gives the tiles a new input. Out of a window the body follows nothing and its age
// timer stops. Back in a window, the age texts show the time of now.
import AppKit
import BifrostLayout
import BifrostLook
import BifrostSessions
import Observation
import SwiftUI

// The values of one Overview body.
package struct OverviewPanelState: Equatable, Sendable {
    package var list: OverviewInput
    // What was just done, or what there's none of, with or without Undo.
    package var note: String?
    package var canUndo: Bool

    @MainActor
    package init(model: OverviewModel, panel: PanelID, look: PanelLook) {
        list = OverviewInput(model: model, panel: panel, look: look)
        note = model.noticeText
        canUndo = model.noticeHasUndo
    }
}

@MainActor
package final class OverviewPanel: NSView {
    package let panel: PanelID
    package let list: OverviewListView
    package let errorLine = PanelErrorLine()
    package let note = PassiveHostingView(rootView: OverviewNote())
    private let model: OverviewModel
    private let look: PanelLook
    private var following: Task<Void, Never>?

    package private(set) lazy var details = OverviewDetails(
        in: self, panel: panel, model: model, look: look, leave: { [weak list] in list?.focus() })

    package init(
        panel: PanelID, model: OverviewModel, look: PanelLook,
        filter: @escaping () -> WindowKeyFilter?
    ) {
        self.panel = panel
        self.model = model
        self.look = look
        list = OverviewListView(panel: panel, model: model, look: look, filter: filter)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(list)
        errorLine.isHidden = true
        addSubview(errorLine)
        note.isHidden = true
        addSubview(note)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit {
        following?.cancel()
    }

    override package var isFlipped: Bool { true }

    override package var wantsUpdateLayer: Bool { true }
    override package func updateLayer() { layer?.backgroundColor = SoftLook.field.cgColor }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            following?.cancel()
            following = nil
            list.stop()
        } else {
            follow()
        }
    }

    private func follow() {
        guard following == nil else { return }
        let (model, look, panel) = (model, look, panel)
        let changes = Observations {
            OverviewPanelState(model: model, panel: panel, look: look)
        }
        following = Task { [weak self] in
            for await state in changes { self?.show(state) }
        }
    }

    private func show(_ state: OverviewPanelState) {
        list.apply(state.list)
        let hasTiles = state.list.look.style == .tiles
        let problem = hasTiles ? state.list.problem : nil
        errorLine.onClose =
            problem?.closes == true ? { [weak model] in model?.closeActionError() } : nil
        errorLine.show(problem?.text, metrics: state.list.metrics)
        note.isHidden = !hasTiles || state.note == nil
        note.rootView = OverviewNote(
            text: state.note ?? "", metrics: state.list.metrics,
            undo: state.canUndo ? { [weak model] in model?.undoMark() } : nil)
        needsLayout = true
    }

    override package func layout() {
        super.layout()
        let metrics = list.input?.metrics ?? look.metrics
        var bottom = bounds.height
        if !errorLine.isHidden {
            let height = errorLine.height(for: bounds.width)
            bottom -= height
            errorLine.frame = NSRect(x: 0, y: bottom, width: bounds.width, height: height)
        }
        list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bottom))
        details.place(rows: list)
        let side = metrics.points(12)
        let size = note.fittingSize
        note.frame = NSRect(
            x: list.frame.minX + side, y: list.frame.maxY - size.height - side,
            width: min(size.width, list.frame.width - 2 * side), height: size.height)
    }
}

// The bodies of the Overview panels: one body for each Overview panel in a frame. All bodies
// share one model. The parts also give the focus of the rows of each Overview for the key commands.
@MainActor
package final class OverviewPanels: PanelBodiesPart {
    // The model that all bodies share.
    package let model: OverviewModel
    private let look: PanelLook
    // The key filter of the window, for the hold keys of a row click (D8). The window makes the
    // filter after the parts, so the parts read it at each click.
    private let filter: () -> WindowKeyFilter?
    private var bodies: [PanelID: OverviewPanel] = [:]
    // The card of a session. The canvas has it over its frames.
    package private(set) lazy var card = OverviewCardLayer(
        model: model, look: look, list: { [weak self] in self?.bodies[$0]?.list })

    package init(
        model: OverviewModel, look: PanelLook, filter: @escaping () -> WindowKeyFilter?
    ) {
        self.model = model
        self.look = look
        self.filter = filter
        model.onChoice = { [weak self] in self?.follow() }
    }

    // First the lists, as a card starts from one of their rows.
    private func follow() {
        for body in bodies.values { body.list.refresh() }
        card.update()
    }

    package func body(for panel: PanelID) -> NSView? {
        guard panel.kind == .overview else { return nil }
        if let body = bodies[panel] { return body }
        let body = OverviewPanel(panel: panel, model: model, look: look, filter: filter)
        body.list.onMove = { [weak self] in self?.card.follow() }
        body.list.onPickInList = { [weak self] in self?.card.picked($0) }
        bodies[panel] = body
        return body
    }

    package func releaseBody(for panel: PanelID) {
        bodies[panel] = nil
    }

    // The Overview whose rows view is the first responder of its window and shows, or nil.
    package var focusedPanel: PanelID? {
        bodies.first { _, body in
            body.list.window?.firstResponder === body.list
                && !body.list.isHiddenOrHasHiddenAncestor
        }?.key
    }

    // Somebody pressed a key.
    func letGo() { for body in bodies.values { body.list.letGo() } }

    // Make the rows view of the Overview the first responder, so that the Bifrost keys act on its
    // rows. An Overview with no body, or with a body in no window, does not change the focus.
    package func focusRows(_ panel: PanelID) {
        bodies[panel]?.list.focus()
    }
}
