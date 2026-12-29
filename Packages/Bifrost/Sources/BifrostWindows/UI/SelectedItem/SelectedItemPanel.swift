// The bodies that show the selected session (docs/behaviour/actions.md, "The Selected Item
// panel"): the panel selected-item, and the details of each Overview. Each is a SelectedItemPanel,
// the SwiftUI host of SelectedItemView with a send box of its own. All of them share one model,
// so the drafts stay when a body closes.
import AppKit
import BifrostLayout
import BifrostLook
import BifrostSessions
import SwiftUI

@MainActor
package final class SelectedItemPanels: PanelBodiesPart {
    package let model: SelectedItemModel
    private var panel: SelectedItemPanel?
    private var details: [PanelID: Weak] = [:]

    private struct Weak { weak var body: SelectedItemPanel? }

    // The part takes the focus calls of the runner: Send message and Run slash command focus the
    // send box of the body. The Overviews get their details and the activity of a session from
    // here.
    package init(runner: ActionRunner, overviews: OverviewModel, look: PanelLook) {
        model = SelectedItemModel(runner: runner, overviews: overviews, look: look)
        runner.focusSendBox = { [weak self] id, slash in
            self?.shown?.focusSendBox(id, slash: slash)
        }
        runner.detailsInView = { [weak overviews] in overviews?.detailsInView != nil }
        overviews.showAgents = { [weak self] in self?.toggleActivity($0) }
        overviews.selectedItem = { [weak self] in self }
    }

    package func body(for panel: PanelID) -> NSView? {
        guard panel == .selectedItem else { return nil }
        if let body = self.panel { return body }
        let body = SelectedItemPanel(model: model)
        self.panel = body
        return body
    }

    package func releaseBody(for panel: PanelID) {
        if panel == .selectedItem { self.panel = nil }
    }

    // The details of an Overview. leave gives the keyboard back to its rows.
    func details(for overview: PanelID, leave: @escaping () -> Void) -> SelectedItemPanel {
        let body = SelectedItemPanel(model: model, leave: leave)
        details[overview] = Weak(body: body)
        return body
    }

    // The body that's in view: the details of the Overview in front, or else the panel.
    private var shown: SelectedItemPanel? {
        model.overviews.detailsInView.flatMap { details[$0]?.body } ?? panel
    }

    // The key of the activity: show the tab and go into its list, or go back to the last response.
    // The details show it when they're open, and otherwise the panel comes to the front.
    package func toggleActivity(_ sessionId: String) {
        guard let shows = model.toggleActivity(sessionId) else { return }
        model.selection.selectedId = sessionId
        guard shows else {
            shown?.leaveAgents()
            return
        }
        if model.overviews.detailsInView == nil {
            model.overviews.layout.apply(.open(.selectedItem))
        }
        shown?.focusAgents()
    }
}

// The body: the host of the view, and what the view holds that has to stay while its content
// changes: the send box with its focus, the keyboard of the list and what somebody's reading.
@MainActor
package final class SelectedItemPanel: NSView {
    package let host: SelectedItemHost
    package let sendBox: SendBoxView
    let agents: AgentsFocusView
    let reader = ResponseReader()
    private let leave: (() -> Void)?

    package init(model: SelectedItemModel, leave: (() -> Void)? = nil) {
        let selection = model.selection
        self.leave = leave
        sendBox = SendBoxView(model: model.sendBox) { selection.selectedRow?.sessionId }
        agents = AgentsFocusView(model: model)
        host = SelectedItemHost(
            rootView: SelectedItemView(
                model: model, sendBox: sendBox, agents: agents, reader: reader))
        host.sizingOptions = []
        super.init(frame: .zero)
        agents.leave = { [weak self] in self?.leaveAgents() }
        reader.hasSelection = { [weak self] in self?.hasSelection ?? false }
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var isFlipped: Bool { true }
    override package var acceptsFirstResponder: Bool { false }

    override package func layout() {
        super.layout()
        host.frame = bounds
    }

    // The body that the view is in.
    static func around(_ view: NSView?) -> SelectedItemPanel? {
        sequence(first: view) { $0?.superview }.lazy.compactMap { $0 as? SelectedItemPanel }.first
    }

    // Something in the response is selected, as only that text view here isn't for typing.
    private var hasSelection: Bool {
        guard let text = window?.firstResponder as? NSTextView, !text.isEditable else {
            return false
        }
        return text.isDescendant(of: self) && text.selectedRange().length > 0
    }

    // Focus the send box for the session. The selection changed just before the call, and the
    // view shows the box only for a selected row, so the host first lays out the view of now: then
    // the box is in the window.
    func focusSendBox(_ id: String, slash: Bool) {
        host.layoutSubtreeIfNeeded()
        sendBox.takeFocus(for: id, slash: slash)
    }

    // The tab has just opened, so the host lays it out first here too.
    func focusAgents() {
        host.layoutSubtreeIfNeeded()
        guard agents.window != nil else { return }
        window?.makeFirstResponder(agents)
    }

    // Back to the rows, or to the window when there are none beside it.
    func leaveAgents() {
        if let leave { leave() } else { _ = window?.makeFirstResponder(nil) }
    }
}

// The host of the SwiftUI part. It never takes the first responder, and it is not in the Tab loop
// of the window. The send box, the list of agents and the text of a response take the focus
// themselves.
package typealias SelectedItemHost = PassiveHostingView<SelectedItemView>
