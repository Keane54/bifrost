// The button that takes you to a session that waits for you: "Open and answer" for a question and
// "Open" for the rest. Requires attention and Selected Item both have it, so it's blue in both.
import BifrostLook
import SwiftUI

package struct OpenSessionButton: View {
    let title: String
    let style: PanelStyle
    let action: () -> Void

    package init(title: String, style: PanelStyle, action: @escaping () -> Void) {
        self.title = title
        self.style = style
        self.action = action
    }

    package var body: some View {
        Button(action: action) {
            HStack(spacing: style.points(7)) {
                Text(title)
                Text("↵").foregroundStyle(Look.second.color).accessibilityHidden(true)
            }
        }
        .buttonStyle(LookButtonStyle(style: style, main: true, small: true))
        .focusable(false)
    }
}
