// What's at the bottom of Selected Item: the send box with its edge and its button.
import BifrostLook
import BifrostSessions
import SwiftUI

struct MessageView: View {
    let sessionId: String
    let box: SendBoxView
    let style: PanelStyle

    var body: some View {
        let isOn = box.model.state(sessionId).enabled
        HStack(alignment: .bottom, spacing: 0) {
            SendBoxSlot(box: box, metrics: style.metrics)
                .frame(height: box.look.height)
            if isOn {
                button.frame(width: style.points(24), height: style.points(24))
                    .padding(style.points(4))
            }
        }
        .background(isOn ? SoftLook.field.color : .clear)
        // With a draft in it, the box can't say itself why it's off.
        .background(TipAnchor(text: isOn ? "" : box.model.placeholder(sessionId), side: .top))
        .overlay {
            Rectangle().strokeBorder(edge(isOn).color, lineWidth: 1).allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.top, style.points(8))
        .padding(.bottom, style.points(10))
        .overlay(alignment: .top) { HairLine() }
    }

    private func edge(_ isOn: Bool) -> TokenColour {
        guard isOn else { return Look.hairline }
        return box.look.hasKeys ? Look.accent : Look.controlEdge
    }

    @ViewBuilder private var button: some View {
        if box.model.isSending(sessionId) {
            TurningSign(size: style.points(14), colour: SoftLook.second)
                .frame(width: style.points(14), height: style.points(14))
                .accessibilityElement()
                .accessibilityLabel("Sending")
        } else {
            Button {
                box.send(for: sessionId)
            } label: {
                ButtonIcon(icon: .cornerDownLeft, size: style.points(14))
            }
            .buttonStyle(
                IconButtonStyle(
                    style: style, colour: SoftLook.second.color,
                    hoverColour: SoftLook.strong.color, fills: true)
            )
            .focusable(false)
            .background(TipAnchor(text: "Send ↵\nNew line ⇧↵", side: .top))
            .accessibilityLabel("Send")
        }
    }
}

// The body makes the box one time and keeps it, so the slot gives that box to SwiftUI and gives it
// the metrics of the Interface scale.
private struct SendBoxSlot: NSViewRepresentable {
    let box: SendBoxView
    let metrics: CanvasMetrics

    func makeNSView(context: Context) -> SendBoxView {
        box.setMetrics(metrics)
        return box
    }

    func updateNSView(_ box: SendBoxView, context: Context) {
        if box.metrics != metrics { box.setMetrics(metrics) }
    }
}
