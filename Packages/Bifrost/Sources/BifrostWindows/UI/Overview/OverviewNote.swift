// What was just done in an Overview, for a few seconds over the bottom of the tiles, with Undo when
// that takes it back: "Dismissed Refund retries".
import AppKit
import BifrostLook
import SwiftUI

package struct OverviewNote: View {
    var text = ""
    var metrics = CanvasMetrics(interfaceScale: 100)
    var undo: (() -> Void)?

    package var body: some View {
        let style = PanelStyle(metrics: metrics, transparency: 0, isSoft: true)
        HStack(spacing: style.points(10)) {
            Text(verbatim: text)
                .font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
                .foregroundStyle(SoftLook.strong.color)
                .lineLimit(1)
            if let undo {
                Button(action: undo) { KeyedLabel(text: "Undo", key: "⌘Z", style: style) }
                    .buttonStyle(LookButtonStyle(style: style, small: true))
                    .focusable(false)
            }
        }
        .padding(.leading, style.points(12))
        .padding(.trailing, style.points(undo == nil ? 12 : 5))
        .frame(height: style.points(34))
        .background(SoftLook.raised.color)
        .overlay {
            Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
                .allowsHitTesting(false)
        }
    }
}
