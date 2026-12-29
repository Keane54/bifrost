// The details of an Overview (docs/behaviour/overview.md, "Details"): the button at the right end
// of the line at the bottom, and the selected session beside the rows, or under them when the panel
// is narrow.
// It's the same view as the Selected Item panel. Each Overview remembers whether they're open.
//
// The Overview's body asks for its place at the end of each layout (place(keys:rows:)). Everything
// else is here.
import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import SwiftUI

// Where the rows and the details go, in points.
package struct DetailsSplit: Equatable {
    package var rows: CGRect
    package var details: CGRect
    package var isBeside: Bool

    // In layout units. Up to narrow they go under the rows, with this share of the height.
    package static let narrow = 860.0
    package static let width = 300.0
    package static let share = 0.46

    package init(_ area: CGRect, metrics: CanvasMetrics) {
        isBeside = area.width > metrics.points(Self.narrow)
        let edge: CGRectEdge = isBeside ? .maxXEdge : .maxYEdge
        let size = isBeside ? metrics.points(Self.width) : (area.height * Self.share).rounded()
        (details, rows) = area.divided(atDistance: size, from: edge)
    }
}

@MainActor
package final class OverviewDetails {
    private weak var body: NSView?
    private let panel: PanelID
    private let model: OverviewModel
    private let look: PanelLook
    private let leave: () -> Void
    package let button: PassiveHostingView<DetailsButton>
    private let edge = NSView()
    package private(set) var details: SelectedItemPanel?
    private var following: Task<Void, Never>?

    // What the place of everything rests on.
    private struct Shown: Equatable {
        var hasPart: Bool
        var isOpen: Bool
        var scale: Int
        var key: String?
        var hasSessions: Bool
    }

    // leave gives the keyboard back to the rows.
    init(
        in body: NSView, panel: PanelID, model: OverviewModel, look: PanelLook,
        leave: @escaping () -> Void
    ) {
        self.body = body
        self.panel = panel
        self.model = model
        self.look = look
        self.leave = leave
        button = PassiveHostingView(
            rootView: DetailsButton(model: model, panel: panel, look: look, refocus: leave))
        edge.wantsLayer = true
        edge.layer?.backgroundColor = Look.hairline.cgColor
        edge.setAccessibilityElement(false)
        body.addSubview(button)
        body.addSubview(edge)
        follow()
    }

    isolated deinit { following?.cancel() }

    private func follow() {
        let (model, look, panel) = (model, look, panel)
        let changes = Observations {
            let part = model.selectedItem()
            return Shown(
                hasPart: part != nil, isOpen: model.config(panel).showsDetails,
                scale: look.interfaceScale, key: model.shownKey(.toggleDetails),
                hasSessions: !model.sessions.rows.isEmpty)
        }
        following = Task { [weak self] in
            for await _ in changes { self?.body?.needsLayout = true }
        }
    }

    // Put the button in the line at the bottom, and take the details' place from the rows. Without
    // a session there's nothing to show, so there's no button either.
    func place(keys: KeyHintLine, rows: NSView) {
        let part = model.selectedItem()
        button.isHidden = part == nil || model.sessions.rows.isEmpty
        let isBeside = DetailsSplit(rows.frame, metrics: look.metrics).isBeside
        if button.rootView.isBeside != isBeside { button.rootView.isBeside = isBeside }
        let isOpen = part != nil && model.config(panel).showsDetails
        edge.isHidden = !isOpen
        let width = button.fittingSize.width.rounded(.up)
        keys.room = button.isHidden ? 0 : width
        button.frame = keys.frame.divided(atDistance: width, from: .maxXEdge).slice
        guard let part else { return close() }
        guard isOpen else { return close() }
        let details = self.details ?? part.details(for: panel, leave: leave)
        if self.details == nil {
            self.details = details
            body?.addSubview(details, positioned: .below, relativeTo: edge)
        }
        let split = DetailsSplit(rows.frame, metrics: look.metrics)
        rows.frame = split.rows
        details.frame = split.details
        let line = look.metrics.points(1)
        edge.frame =
            split.details.divided(
                atDistance: line, from: split.isBeside ? .minXEdge : .minYEdge
            ).slice
    }

    // The keyboard goes back to the rows, or it would be nowhere.
    private func close() {
        guard let details else { return }
        let focus = details.window?.firstResponder as? NSView
        if focus?.isDescendant(of: details) == true { leave() }
        details.removeFromSuperview()
        self.details = nil
    }
}

// The button that shows the details or hides them. Its picture says where they go.
package struct DetailsButton: View {
    let model: OverviewModel
    let panel: PanelID
    let look: PanelLook
    let refocus: () -> Void
    var isBeside = false

    package var body: some View {
        let style = PanelStyle(look: look)
        let isOpen = model.config(panel).showsDetails
        let key = model.shownKey(.toggleDetails)
        Button {
            model.toggleDetails(panel)
            refocus()
        } label: {
            PanelsGlyph(isBeside: isBeside)
                .stroke(lineWidth: style.points(1))
                .frame(width: style.points(12), height: style.points(11))
                .frame(width: style.points(24), height: style.points(20))
        }
        .buttonStyle(
            IconButtonStyle(
                style: style, colour: (isOpen ? Look.accent : SoftLook.second).color,
                hoverColour: (isOpen ? Look.accent : SoftLook.strong).color,
                hoverFill: SoftLook.raisedMore.color)
        )
        .background(TipAnchor(text: key.map { "Details  \($0)" } ?? "Details", side: .top))
        .padding(.horizontal, style.points(5))
        .frame(maxHeight: .infinity)
        .focusable(false)
        .accessibilityLabel("Details")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

// A panel with a line where the details start.
private struct PanelsGlyph: Shape {
    let isBeside: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        let line = isBeside ? rect.minX + rect.width * 0.66 : rect.minY + rect.height * 0.6
        path.move(
            to: isBeside ? CGPoint(x: line, y: rect.minY) : CGPoint(x: rect.minX, y: line))
        path.addLine(
            to: isBeside ? CGPoint(x: line, y: rect.maxY) : CGPoint(x: rect.maxX, y: line))
        return path
    }
}

extension OverviewModel {
    // The key of a slot as a button shows it, or nil when it's Off.
    package func shownKey(_ slot: KeySlot) -> String? { KeyHints.shown(slot, in: keys) }

    package func toggleDetails(_ panel: PanelID) {
        edit(panel) { $0.showsDetails.toggle() }
    }

    // The Overview in front whose details show, or nil. Fixed has no Overview in view.
    package var detailsInView: PanelID? {
        guard layout.router == nil, selectedItem() != nil else { return nil }
        return layout.layout.frames.last {
            !$0.minimised && $0.active.kind == .overview && config($0.active).showsDetails
        }?.active
    }
}
