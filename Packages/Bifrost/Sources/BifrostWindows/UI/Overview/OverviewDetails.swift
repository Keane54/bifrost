// The details of an Overview (docs/behaviour/overview.md, "Details"): the button at the right end
// of the tab bar, and the selected session beside the rows, or under them when the panel is narrow.
// It's the same view as the Selected Item panel. Each Overview remembers whether they're open.
//
// The Overview's body asks for its place at the end of each layout (place(bar:rows:)). Everything
// else is here.
import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostLook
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
                scale: look.interfaceScale, key: model.shownKey(.toggleDetails))
        }
        following = Task { [weak self] in
            for await _ in changes { self?.body?.needsLayout = true }
        }
    }

    // Take the button's place from the tab bar, and the details' place from the rows. Without the
    // sessions there's nothing to show, so there's no button either.
    func place(bar: NSView, rows: NSView) {
        let part = model.selectedItem()
        button.isHidden = part == nil
        let isOpen = part != nil && model.config(panel).showsDetails
        edge.isHidden = !isOpen
        guard let part else { return close() }
        let width = min(button.fittingSize.width.rounded(.up), bar.frame.width)
        let strip = bar.frame.divided(atDistance: width, from: .maxXEdge)
        (button.frame, bar.frame) = (strip.slice, strip.remainder)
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

// The button in the look of a tab, with its key: the accent is under it while the details show.
package struct DetailsButton: View {
    let model: OverviewModel
    let panel: PanelID
    let look: PanelLook
    let refocus: () -> Void
    @State private var hovered = false

    package var body: some View {
        let style = PanelStyle(look: look)
        let isOpen = model.config(panel).showsDetails
        Button {
            model.toggleDetails(panel)
            refocus()
        } label: {
            HStack(spacing: style.points(5)) {
                Text("Details")
                if let key = model.shownKey(.toggleDetails) {
                    KeyFrame(key: key, style: style).accessibilityHidden(true)
                }
            }
            .font(style.font(.name, weight: .medium))
            .fixedSize()
            .padding(.horizontal, style.points(12))
            .frame(maxHeight: .infinity)
        }
        .buttonStyle(PressTintStyle())
        .foregroundStyle((isOpen || hovered ? Look.strong : Look.second).color)
        .background(isOpen ? Look.selectedQuiet.color : .clear)
        .overlay(alignment: .leading) { Look.hairline.color.frame(width: style.points(1)) }
        .overlay(alignment: .bottom) {
            if isOpen { Look.accent.color.frame(height: style.points(Look.stripe)) }
        }
        .onHover { hovered = $0 }
        .focusable(false)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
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
