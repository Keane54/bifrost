import BifrostKeyboard
import BifrostLook
import BifrostSessions
import SwiftUI

// What an Overview without a session has in the place of the tiles.
package struct OverviewEmpty: View {
    package static let looking = "Looking for your sessions…"
    // It's always there, whatever its key is.
    private static let newSession = KeySlot("new-session:mod")

    let model: OverviewModel
    let look: PanelLook

    package var body: some View {
        let style = PanelStyle(metrics: look.metrics, transparency: 0, isSoft: true)
        Group {
            if model.sessions.status == .starting {
                Text(Self.looking).font(style.font(.name))
                    .foregroundStyle(SoftLook.second.color)
            } else {
                Button {
                    if let slot = Self.newSession { model.run(slot) }
                } label: {
                    HStack(spacing: style.points(7)) {
                        Text(ActionID.newSession.label)
                        if let key = Self.newSession.flatMap(model.shownKey) {
                            Text(key).foregroundStyle(SoftLook.second.color)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(LookButtonStyle(style: style, small: true))
                .focusable(false)
            }
        }
        .padding(.horizontal, style.points(16)).padding(.vertical, style.points(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
