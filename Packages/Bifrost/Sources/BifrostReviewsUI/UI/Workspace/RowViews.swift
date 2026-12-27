// The rows that Overview, Feedback and Checks are made of (docs/behaviour/review-window.md, "The
// rows").
import BifrostLook
import SwiftUI

// An icon, a name, the rest in a few words, and a chevron. A click anywhere on it opens it in its
// place, or goes where it leads.
struct PageRow<Icon: View, Aside: View>: View {
    let name: String
    var summary = ""
    // There's nothing to open in one that only leads somewhere.
    var isOpen: Bool?
    // It leads to a page in the browser, which its arrow says.
    var leadsOut = false
    // nil: it does neither, so it has no chevron.
    let press: (() -> Void)?
    @ViewBuilder let icon: Icon
    // At the right, before the chevron.
    @ViewBuilder let aside: Aside

    var body: some View {
        if let press {
            Button(action: press) { line }
                .buttonStyle(PageRowStyle())
                .accessibilityLabel(label)
                .accessibilityValue(isOpen.map { $0 ? "Expanded" : "Collapsed" } ?? "")
        } else {
            line.modifier(PageRowFrame(isOver: false))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        }
    }

    private var label: String { summary.isEmpty ? name : "\(name), \(summary)" }

    private var line: some View {
        HStack(spacing: PageRowLook.gap) {
            icon.frame(width: OverviewLook.icon)
            Text(name).font(OverviewLook.font(.name, .semibold))
                .foregroundStyle(SoftLook.strong.color)
                .lineLimit(isOpen == true ? nil : 1)
                // Room over and under a name of two lines. With one the row is as high as ever.
                .padding(.vertical, 10).layoutPriority(1)
            Text(summary).foregroundStyle(SoftLook.second.color)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            aside
            if leadsOut {
                PageRowArrow()
            } else {
                PageRowChevron(isOpen: isOpen == true).opacity(press == nil ? 0 : 1)
            }
        }
        .font(OverviewLook.font(.name))
    }
}

extension PageRow where Aside == EmptyView {
    init(
        name: String, summary: String = "", isOpen: Bool? = nil, leadsOut: Bool = false,
        press: (() -> Void)?, @ViewBuilder icon: () -> Icon
    ) {
        self.init(
            name: name, summary: summary, isOpen: isOpen, leadsOut: leadsOut, press: press,
            icon: icon, aside: EmptyView.init)
    }
}

// To the right, and down while what it's on is open.
struct PageRowChevron: View {
    var isOpen = false

    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(SoftLook.second.color)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .frame(width: 12)
            .accessibilityHidden(true)
    }
}

// Out of the window, in the place of a chevron.
struct PageRowArrow: View {
    var body: some View {
        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(SoftLook.second.color)
            .frame(width: 12)
            .accessibilityHidden(true)
    }
}

@MainActor
enum PageRowLook {
    static let height: CGFloat = 40
    static let side: CGFloat = 8
    static let gap: CGFloat = 12
    // What's in an open one starts under its name.
    static let inside = side + OverviewLook.icon + gap
}

private struct PageRowStyle: ButtonStyle {
    @State private var isOver = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PageRowFrame(isOver: isOver)).onHover { isOver = $0 }
    }
}

// The line under it is there whether it's open or not, so a list of them only needs one over it.
private struct PageRowFrame: ViewModifier {
    let isOver: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, PageRowLook.side)
            .frame(minHeight: PageRowLook.height)
            .background(isOver ? Look.hover.color : .clear)
            .overlay(alignment: .bottom) { Look.hairline.color.frame(height: 1) }
            .contentShape(.rect)
    }
}
