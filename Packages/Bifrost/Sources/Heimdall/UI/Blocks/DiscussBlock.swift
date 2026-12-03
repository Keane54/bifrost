import BifrostLook
import SwiftUI

// A module's DiscussButton: a dialog button with the message-square icon, which a module can't
// change, and the module's label or Discuss. The icon keeps the text colour, as purple belongs to
// Heimdall's own frame. A press builds the request from the block's own title and cards and hands
// it to the panel's Discuss sink, which goes straight to Heimdall, so the module never hears of
// it and can't fake one. The button is off while the sink doesn't allow a press, which covers a
// notice and a removed permission, and while the module turns it off.
@MainActor
struct DiscussBlock: View {
    // The label when the module gives none, which the user approved with the mockup.
    static let defaultLabel = "Discuss"

    let node: MirrorNode
    @Environment(\.blockLook) private var look
    @Environment(\.moduleDiscuss) private var sink

    var body: some View {
        let style = look.style
        Button(action: press) {
            HStack(spacing: style.points(4)) {
                ButtonIcon(icon: .messageSquare, size: style.points(BlockSize.icon))
                Text(verbatim: label).font(style.font(BlockSize.text))
            }
        }
        .buttonStyle(DialogButtonStyle(style: style))
        .disabled(!canPress)
        .focusable(false)
    }

    // An empty label would leave the icon on its own, so it shows Discuss too.
    private var label: String {
        guard let label = node.string("label"), !label.isEmpty else { return Self.defaultLabel }
        return label
    }

    private var canPress: Bool { sink.allowed && node.bool("disabled") != true }

    // The shadow tree let the title and cards through by these same rules, so the request only
    // fails to build if something has gone badly wrong, and then nothing opens.
    private func press() {
        guard canPress,
            let request = DiscussRequest.parse(
                title: node.props["title"], cards: node.props["cards"], limits: .standard)
        else { return }
        sink.discuss(request)
    }
}
