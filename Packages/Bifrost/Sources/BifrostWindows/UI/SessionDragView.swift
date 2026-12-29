// A session on its way somewhere else (docs/behaviour/windows.md, "Sessions in the Overview"): its
// name goes along with the pointer, and an outline shows where it goes and what it is there.
import AppKit
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import SwiftUI

// A press on a session. Once the pointer has moved a bit it's a drag, and then the release is no
// click.
@MainActor
struct SessionPress {
    static let slack = 7.0
    // nil for what can't be dragged: a pull request, or a session that isn't ours.
    private let chat: PanelID?
    private let start: NSPoint
    private var isDrag = false

    init(_ event: NSEvent, on chat: PanelID?) {
        self.chat = chat
        start = event.locationInWindow
    }

    // True while it's a drag.
    mutating func move(_ event: NSEvent, on canvas: CanvasView?) -> Bool {
        guard let chat, let canvas else { return false }
        if !isDrag {
            let now = event.locationInWindow
            let far = canvas.metrics.points(Self.slack)
            guard hypot(now.x - start.x, now.y - start.y) >= far else { return false }
            isDrag = true
            canvas.pickUp(chat)
        }
        canvas.carry(to: event)
        return true
    }

    // The release. True when it was a drag.
    func end(on canvas: CanvasView?) -> Bool {
        if isDrag { canvas?.putDown() }
        return isDrag
    }
}

// Above all frames while a session is dragged. It takes no pointer.
final class SessionDragView: NSView {
    private let host: PassiveHostingView<SessionDragPicture>

    init(model: WindowLayoutModel, head: @escaping (PanelID) -> SessionHead, look: PanelLook) {
        host = PassiveHostingView(
            rootView: SessionDragPicture(model: model, head: head, look: look))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

struct SessionDragPicture: View {
    let model: WindowLayoutModel
    let head: (PanelID) -> SessionHead
    let look: PanelLook

    var body: some View {
        let style = PanelStyle(metrics: look.metrics, transparency: 0, isSoft: true)
        let drag = model.sessionDrag
        let drop = drag?.drop ?? model.drag?.drop
        ZStack(alignment: .topLeading) {
            Color.clear
            if let drop {
                let rect = style.metrics.points(drop.rect)
                zone(drop.place, style)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .animation(Movement.isOff ? nil : Movement.ease(0.13), value: drop.rect)
            }
            if let drag {
                chip(head(drag.chat), style)
                    .offset(
                        x: style.points(drag.point.x + 12), y: style.points(drag.point.y + 10))
            }
        }
    }

    private func zone(_ place: SessionDrop.Place, _ style: PanelStyle) -> some View {
        let words =
            switch place {
            case .tab: "Tab"
            case .beside: "Beside"
            case .ownPanel: "Own panel"
            }
        return Rectangle()
            .fill(Look.accent.opacity(0.11).color)
            .overlay { Rectangle().strokeBorder(Look.accent.color, lineWidth: style.points(1)) }
            .overlay(alignment: .topLeading) {
                Text(words)
                    .font(style.font(.second, weight: .semibold))
                    .foregroundStyle(Look.page.color)
                    .fixedSize()
                    .padding(.horizontal, style.points(8))
                    .frame(height: style.points(20))
                    .background(Look.accent.color)
            }
    }

    private func chip(_ head: SessionHead, _ style: PanelStyle) -> some View {
        HStack(spacing: style.points(8)) {
            if let sign = head.sign {
                TileSign(sign: sign, isDismissed: head.isDismissed, style: style)
            }
            Text(verbatim: head.name).lineLimit(1)
                .font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
                .foregroundStyle(SoftLook.strong.color)
        }
        .padding(.leading, style.points(9)).padding(.trailing, style.points(11))
        .frame(height: style.points(28))
        .frame(maxWidth: style.points(320), alignment: .leading)
        .fixedSize()
        .background(SoftLook.raised.color)
        .overlay { Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1)) }
        .shadow(color: .black.opacity(0.6), radius: style.points(12), y: style.points(8))
    }
}
