// The heading of a group in a list, as the PR Workspace and the Overview both have it: the name of
// the group, how many it has and whether it's folded, with the colour of the group behind it
// (docs/behaviour/look.md, "The headings of a list").
import AppKit
import SwiftUI

// An edge at the left, and a fade over the rest from start to end. The numbers are how much of the
// colour there is.
package struct HeadingTint: Equatable, Sendable {
    package var colour: TokenColour
    package var edge: Double
    package var start: Double
    package var end: Double

    // It's your move, so it comes first to the eye.
    package static func strong(_ colour: TokenColour) -> HeadingTint {
        HeadingTint(colour: colour, edge: 1, start: 0.22, end: 0.07)
    }

    package static func quiet(_ colour: TokenColour) -> HeadingTint {
        HeadingTint(colour: colour, edge: 0.8, start: 0.17, end: 0.05)
    }

    package static func faint(_ colour: TokenColour) -> HeadingTint {
        HeadingTint(colour: colour, edge: 0.6, start: 0.12, end: 0.05)
    }

    // Rows go by under a heading, so it's filled before the fade.
    @MainActor
    package func draw(
        in bounds: NSRect, metrics: CanvasMetrics = CanvasMetrics(interfaceScale: 100)
    ) {
        SoftLook.sideBar.nsColor.setFill()
        bounds.fill(using: .sourceOver)
        NSGradient(
            starting: colour.opacity(start).nsColor, ending: colour.opacity(end).nsColor)?
            .draw(in: bounds, angle: 0)
        colour.opacity(edge).nsColor.setFill()
        NSRect(x: bounds.minX, y: bounds.minY, width: metrics.points(3), height: bounds.height)
            .fill(using: .sourceOver)
    }
}

package struct GroupHeading<More: View>: View {
    let title: String
    let count: String
    let isFolded: Bool
    let style: PanelStyle
    let left: Double
    let more: More

    // left: where the name starts. more stands before the chevron.
    package init(
        _ title: String, count: String, isFolded: Bool, style: PanelStyle, left: Double = 14,
        @ViewBuilder more: () -> More = { EmptyView() }
    ) {
        self.title = title
        self.count = count
        self.isFolded = isFolded
        self.style = style
        self.left = left
        self.more = more()
    }

    package var body: some View {
        HStack(spacing: style.points(9)) {
            Text(title).font(style.font(.name, weight: .semibold))
                .foregroundStyle(SoftLook.strong.color)
            Text(count).foregroundStyle(SoftLook.second.color)
            Spacer(minLength: 0)
            more
            Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                .font(.system(size: style.points(9), weight: .semibold))
                .foregroundStyle(SoftLook.second.color)
                .frame(width: style.points(12))
        }
        .font(style.font(.name))
        .tracking(Look.Role.name.tracking)
        .monospacedDigit()
        .lineLimit(1)
        .padding(.leading, style.points(left))
        .padding(.trailing, style.points(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
    }
}

extension NSTableView {
    // The heading that stands over other rows at the point, or nil. The table gives the row under
    // it there.
    package func floatingRow(at point: NSPoint, isHeading: (Int) -> Bool) -> Int? {
        let top = row(at: NSPoint(x: 1, y: visibleRect.minY))
        guard top >= 0, let heading = (0...top).last(where: isHeading),
            let view = rowView(atRow: heading, makeIfNecessary: false), view.isFloating,
            view.convert(view.bounds, to: self).contains(point)
        else { return nil }
        return heading
    }
}
