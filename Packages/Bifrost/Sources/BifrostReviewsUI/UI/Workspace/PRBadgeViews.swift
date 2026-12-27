// Open, draft, merged and closed with the shapes people know from GitHub, in Bifrost's square and
// quiet look. The shapes are drawn here, as macOS has no symbols for them.
import BifrostLook
import SwiftUI

extension PRBadge {
    var colour: TokenColour {
        switch self {
        case .open: Look.passed
        case .draft: SoftLook.second
        case .merged: Look.merged
        case .closed: Look.failed
        }
    }
}

// In a square of 24, two commits on a branch at the left and what's become of the other one.
private struct PRShape: Shape {
    let badge: PRBadge

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func circle(_ x: CGFloat, _ y: CGFloat) {
            path.addEllipse(in: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5))
        }
        func line(_ points: (CGFloat, CGFloat)...) {
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        }
        circle(6, 5.5)
        circle(6, 18.5)
        circle(18, badge == .merged ? 12.5 : 18.5)
        line((6, 8), (6, 16))
        switch badge {
        case .open:
            path.move(to: CGPoint(x: 18, y: 16))
            path.addLine(to: CGPoint(x: 18, y: 9.5))
            path.addArc(
                tangent1End: CGPoint(x: 18, y: 5.5), tangent2End: CGPoint(x: 14, y: 5.5),
                radius: 4)
            path.addLine(to: CGPoint(x: 11.5, y: 5.5))
            line((13.5, 3), (11, 5.5), (13.5, 8))
        case .draft:
            line((18, 5), (18, 5.1))
            line((18, 10.5), (18, 10.6))
        case .merged:
            path.move(to: CGPoint(x: 6, y: 8))
            path.addCurve(
                to: CGPoint(x: 15.5, y: 12.5), control1: CGPoint(x: 6.8, y: 11),
                control2: CGPoint(x: 10, y: 12.5))
        case .closed:
            line((18, 16), (18, 11))
            line((15.5, 3.5), (20.5, 8.5))
            line((20.5, 3.5), (15.5, 8.5))
        }
        return path.applying(
            CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24)
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}

struct PRBadgeIcon: View {
    let badge: PRBadge
    var size: CGFloat = QueueLook.badge
    // Instead of its own, where the colour would say too much.
    var colour: TokenColour?

    var body: some View {
        PRShape(badge: badge)
            .stroke(
                (colour ?? badge.colour).color,
                style: StrokeStyle(lineWidth: size * 2.2 / 24, lineCap: .round, lineJoin: .round)
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// The icon and the word in a square outline.
struct PRBadgeView: View {
    let badge: PRBadge

    var body: some View {
        HStack(spacing: 6) {
            PRBadgeIcon(badge: badge, size: 13)
            Text(badge.title).foregroundStyle(badge.colour.color)
        }
        .fixedSize()
        .padding(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 8))
        .border(badge.colour.opacity(0.4).color)
    }
}
