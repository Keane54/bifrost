// The parts of a row besides its control: a line that wraps when the page is narrow, its name with
// its default and Reset, what the row needs, and the mark of a link that led to it.
import BifrostLook
import SwiftUI

package struct SettingsPageContext {
    package let navigator: SettingsNavigator
    package let style: PanelStyle
    // The rows that show, or nil for all of them. Daily update draws its section whole, once for
    // each of its groups.
    package var rows: Set<SettingsRowID>?
    // True for a row in the results of a search, and not on its page.
    package var isResult = false

    package func shows(_ row: SettingsRowID) -> Bool { rows?.contains(row) ?? true }
}

extension EnvironmentValues {
    @Entry package var settingsPage: SettingsPageContext?
}

// The label at the left and the control at the right, or the control under the label when the two
// don't fit beside each other. One layout does both, so a field keeps its text while the window
// changes its size.
struct RowLine<Label: View, Control: View>: View {
    let style: PanelStyle
    @ViewBuilder let label: Label
    @ViewBuilder let control: Control

    var body: some View {
        RowLineLayout(
            spacing: style.points(SettingsLook.gap),
            lineSpacing: style.points(SettingsLook.rowSpace),
            leastLabel: style.points(SettingsLook.labelWidth)
        ) {
            label.padding(.vertical, style.points(SettingsLook.rowSpace))
            HStack(spacing: style.points(SettingsLook.smallGap)) { control }
        }
        .pageSides(style)
        .padding(.vertical, style.points(SettingsLook.rowSpace))
        .frame(
            maxWidth: .infinity, minHeight: style.points(SettingsLook.rowHeight),
            alignment: .leading)
    }
}

struct RowLineLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat
    // A label that wraps beside its control still gets this much.
    var leastLabel: CGFloat

    private struct Sizes {
        var label: CGSize
        var control: CGSize
        var stacked: Bool
    }

    private func sizes(_ width: CGFloat?, _ views: Subviews) -> Sizes {
        let label = views[0].sizeThatFits(.unspecified)
        let control = views[1].sizeThatFits(.unspecified)
        guard let width else { return Sizes(label: label, control: control, stacked: false) }
        let room = control.width > 0 ? width - spacing - control.width : width
        let stacked = control.width > 0 && room < min(label.width, leastLabel)
        let proposal = ProposedViewSize(width: stacked ? width : room, height: nil)
        return Sizes(
            label: views[0].sizeThatFits(proposal),
            control: stacked
                ? views[1].sizeThatFits(ProposedViewSize(width: width, height: nil)) : control,
            stacked: stacked)
    }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()
    ) -> CGSize {
        let sizes = sizes(proposal.width, subviews)
        if sizes.stacked {
            return CGSize(
                width: proposal.width ?? max(sizes.label.width, sizes.control.width),
                height: sizes.label.height + lineSpacing + sizes.control.height)
        }
        return CGSize(
            width: proposal.width ?? sizes.label.width + spacing + sizes.control.width,
            height: max(sizes.label.height, sizes.control.height))
    }

    func placeSubviews(
        in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()
    ) {
        let sizes = sizes(bounds.width, subviews)
        if sizes.stacked {
            subviews[0].place(
                at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + sizes.label.height + lineSpacing),
                proposal: ProposedViewSize(width: bounds.width, height: nil))
        } else {
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(sizes.label))
            subviews[1].place(
                at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                proposal: ProposedViewSize(sizes.control))
        }
    }
}

// The name of a row and, once it's changed, its default with Reset. Those two only show while
// you're at the row, as the mark beside the name already says that it's changed. For a screen
// reader they're always there.
struct RowName: View {
    let model: SettingsModel
    let label: String
    let row: SettingsRow?
    let showsReset: Bool
    @FocusState private var resetHasFocus: Bool

    var body: some View {
        let style = PanelStyle(model)
        HStack(alignment: .firstTextBaseline, spacing: style.points(10)) {
            Text(label)
                .font(style.font(.name))
                .foregroundStyle(SettingsLook.label)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            if let row, let change = model.change(of: row) {
                HStack(spacing: style.points(SettingsLook.smallGap)) {
                    Text("Default: \(change.defaultText)")
                        .foregroundStyle(SettingsLook.second)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityLabel(change.line)
                    Button("Reset") { model.reset(row) }
                        .buttonStyle(SettingsLinkStyle(style: style))
                        .fixedSize()
                        .focused($resetHasFocus)
                        .accessibilityLabel("Reset \(row.name)")
                }
                .font(style.font(.second))
                .opacity(showsReset || resetHasFocus ? 1 : 0)
            }
        }
    }
}

// The mark of a changed row, in the side of the page.
struct RowMark: View {
    let style: PanelStyle
    var top = 15.0

    var body: some View {
        ChangedMark(style: style)
            .padding(.leading, style.points(8))
            .padding(.top, style.points(top))
            .accessibilityHidden(true)
    }
}

// What the row needs before it does anything, with the way there.
struct NeedLine: View {
    let model: SettingsModel
    let row: SettingsRow
    let need: SettingsNeed

    var body: some View {
        let style = PanelStyle(model)
        Button(need.text) {
            model.navigator.follow(SettingsTarget(need.row), from: SettingsTarget(row))
        }
        .buttonStyle(SettingsLinkStyle(style: style))
        .font(style.font(.note))
        .accessibilityHint("Shows \(need.row.name)")
        .padding(.top, style.points(2))
    }
}

extension View {
    // Lets a link find the row, or a thing inside it, and marks it once one led here.
    func arrival(_ row: SettingsRow?, item: String? = nil) -> some View {
        modifier(Arrival(target: row.map { SettingsTarget($0, item: item) }))
    }
}

private struct Arrival: ViewModifier {
    let target: SettingsTarget?
    @Environment(\.settingsPage) private var page

    func body(content: Content) -> some View {
        if let page, let target {
            content.chosen(page.navigator.marked == target, page.style).id(target)
        } else {
            content
        }
    }
}
