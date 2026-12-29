// The card of a folder tab that stands for more than one session (docs/behaviour/overview.md,
// "Folder tabs"): a row for each, or what went wrong. A row does what it does in the tiles.
import AppKit
import BifrostLayout
import BifrostLook
import SwiftUI

struct OverviewListCard: View {
    let target: OverviewTarget
    let scene: TabsScene
    let model: OverviewModel
    // A click, a double-click, a right-click and a drag of a row.
    let list: OverviewListView?
    let style: PanelStyle

    private static let side = 13.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if target == .problem {
                Prose(scene.problem?.text ?? "", label: title, panel: style.metrics)
                    .foregroundStyle(SoftLook.strong.color)
                    .padding(.horizontal, style.points(Self.side))
                    .padding(.top, style.points(5)).padding(.bottom, style.points(13))
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(scene.list(of: target)) { row in
                            ListCardRow(
                                row: row, isSelected: scene.selected == row.id, list: list,
                                style: style)
                        }
                    }
                    .padding(.vertical, style.points(5))
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .cardLook(style, label: title)
    }

    private var kind: TileKind? {
        switch target {
        case .heading(let kind), .more(let kind), .all(let kind): kind
        case .spot, .problem: nil
        }
    }

    private var title: String { kind?.title ?? scene.problem?.title ?? "" }

    private var header: some View {
        HStack(spacing: style.points(8)) {
            Text(title).font(Font(Fonts.ui(style.points(13), weight: .semibold) as CTFont))
                .foregroundStyle(SoftLook.strong.color)
                .accessibilityAddTraits(.isHeader)
            if let kind {
                Text("(\(scene.shown[kind]?.count ?? 0))").foregroundStyle(SoftLook.faint.color)
            }
            Spacer(minLength: 0)
            if let kind, kind.hasButtonForAll {
                Button(kind.textForAll) {
                    list?.pick(.all(kind))
                    model.closeCard()
                }
                .buttonStyle(LookButtonStyle(style: style, small: true))
                .focusable(false)
            }
            IconButton(icon: .x, label: "Close", tip: "Close", style: style) {
                if scene.problem?.closes == true, target == .problem { model.closeActionError() }
                model.closeCard()
            }
        }
        .frame(height: style.points(22))
        .padding(.top, style.points(9))
        .padding(.leading, style.points(Self.side)).padding(.trailing, style.points(8))
    }
}

private struct ListCardRow: View {
    let row: TabsScene.ListRow
    let isSelected: Bool
    let list: OverviewListView?
    let style: PanelStyle
    @State private var isPointed = false

    var body: some View {
        let line = row.line
        let isUrgent =
            !line.isDismissed && (line.sign == .state(.asks) || line.sign == .state(.error))
        HStack(spacing: style.points(9)) {
            TileSign(sign: line.sign, isDismissed: line.isDismissed, style: style)
            Text(verbatim: line.name)
                .font(style.font(.name, weight: isUrgent ? .semibold : .regular))
                .foregroundStyle((isUrgent || isPointed ? SoftLook.strong : SoftLook.text).color)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if !line.isDismissed, let context = line.context, context >= 70 {
                Text("\(context)%").font(style.font(.second)).fixedSize()
                    .foregroundStyle(Look.failed.color)
            }
            Text(verbatim: line.project).foregroundStyle(SoftLook.faint.color)
            Text(line.age).fixedSize()
                .frame(minWidth: style.points(46), alignment: .trailing)
                .foregroundStyle(SoftLook.faint.color)
        }
        .lineLimit(1)
        .padding(.leading, style.points(14)).padding(.trailing, style.points(12))
        .frame(height: style.points(26))
        .background(
            isSelected ? SoftLook.raised.color : .white.opacity(isPointed ? 0.04 : 0)
        )
        .overlay { RowPresses(spot: row.id, list: list, isPointed: $isPointed) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spoken)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { list?.pick(.spot(row.id)) }
    }
}

// The pointer over a row of the card. It's an AppKit view for the right-click and for the drag that
// takes a session out of the card.
private struct RowPresses: NSViewRepresentable {
    let spot: OverviewSpot
    let list: OverviewListView?
    @Binding var isPointed: Bool

    func makeNSView(context: Context) -> RowPressesView { RowPressesView() }

    func updateNSView(_ view: RowPressesView, context: Context) {
        view.spot = spot
        view.list = list
        view.onHover = { isPointed = $0 }
    }
}

@MainActor
private final class RowPressesView: NSView {
    var spot: OverviewSpot?
    weak var list: OverviewListView?
    var onHover: (Bool) -> Void = { _ in }
    private var press: SessionPress?
    private var hoverArea: NSTrackingArea?

    override func isAccessibilityElement() -> Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        press = spot.flatMap { list?.startPress(event, on: $0) }
    }

    override func mouseDragged(with event: NSEvent) { _ = press?.move(event, on: list?.canvas) }

    override func mouseUp(with event: NSEvent) {
        let isDrag = press?.end(on: list?.canvas) ?? false
        press = nil
        let isInside = bounds.contains(convert(event.locationInWindow, from: nil))
        if !isDrag, isInside, let spot { list?.pick(.spot(spot), clicks: event.clickCount) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let spot {
            list?.showMenu(spot, at: convert(event.locationInWindow, from: nil), in: self)
        }
    }
}
