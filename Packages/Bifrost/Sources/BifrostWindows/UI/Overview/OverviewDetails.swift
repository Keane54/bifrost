// The details of an Overview (docs/behaviour/overview.md, "Details"): the selected session beside
// the tiles, or under them when the panel is narrow. It's the same view as the Selected Item panel.
// Each Overview remembers whether they're open.
//
// The Overview's body asks for its place at the end of each layout (place(rows:)). Everything else
// is here.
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
    private let edge = NSView()
    package private(set) var details: SelectedItemPanel?
    private var following: Task<Void, Never>?

    // What the place of everything rests on.
    private struct Shown: Equatable {
        var hasPart: Bool
        var isOpen: Bool
        var scale: Int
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
        edge.wantsLayer = true
        edge.layer?.backgroundColor = Look.hairline.cgColor
        edge.setAccessibilityElement(false)
        body.addSubview(edge)
        follow()
    }

    isolated deinit { following?.cancel() }

    private func follow() {
        let (model, look, panel) = (model, look, panel)
        let changes = Observations {
            let part = model.selectedItem()
            return Shown(
                hasPart: part != nil, isOpen: model.showsDetails(panel),
                scale: look.interfaceScale)
        }
        following = Task { [weak self] in
            for await _ in changes { self?.body?.needsLayout = true }
        }
    }

    // Take the details' place from the rows.
    func place(rows: NSView) {
        let part = model.selectedItem()
        let isOpen = part != nil && model.showsDetails(panel)
        edge.isHidden = !isOpen
        guard let part else { return close() }
        guard isOpen else { return close(isTheirs: !model.config(panel).showsDetails) }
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

    // The keyboard goes back to the rows, or it would be nowhere. When it's the switch to folder
    // tabs that closes them, somebody may still be typing, so then it rests.
    private func close(isTheirs: Bool = true) {
        guard let details else { return }
        let focus = details.window?.firstResponder as? NSView
        if focus?.isDescendant(of: details) == true {
            if isTheirs { leave() } else { (details.window as? BifrostWindow)?.rest() }
        }
        details.removeFromSuperview()
        self.details = nil
    }
}

extension OverviewModel {
    // The key of a slot as a button shows it, or nil when it's Off.
    package func shownKey(_ slot: KeySlot) -> String? {
        keys[slot].chord?.shown.replacing(" ", with: "")
    }

    // Folder tabs have no room for the details, so there it's the card of what's selected. Details
    // that open take the place of a card.
    package func toggleDetails(_ panel: PanelID) {
        guard overviewLook.style == .tabs else {
            if !config(panel).showsDetails { closeCard() }
            return edit(panel) { $0.showsDetails.toggle() }
        }
        if card == nil { showCard(in: panel) } else { closeCard() }
    }

    package func showsDetails(_ panel: PanelID) -> Bool {
        overviewLook.style == .tiles && config(panel).showsDetails
    }

    // The Overview in front whose details show, or nil. Fixed has no Overview in view.
    package var detailsInView: PanelID? {
        guard layout.router == nil, selectedItem() != nil else { return nil }
        return layout.layout.frames.last {
            !$0.minimised && $0.active.kind == .overview && showsDetails($0.active)
        }?.active
    }
}
