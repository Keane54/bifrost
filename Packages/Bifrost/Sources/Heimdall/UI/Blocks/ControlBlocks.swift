import AppKit
import BifrostFoundation
import BifrostLook
import BifrostModuleHostCore
import SwiftUI

// The blocks a person presses or picks from: Button, Segmented and Select. Each sends its
// module's handler ID through the panel's event sink. Like Bifrost's other panel controls, the
// SwiftUI ones never take the keyboard focus.

// A button with its text children and an optional icon, in the look of a dialog button: a border
// of the edge colour by default, the strong text colour as primary, and no border as plain. Its
// label prop is the label for accessibility, and it's also what a button shows when it would
// otherwise be blank, with no words inside and no icon this build can draw.
@MainActor
struct ButtonBlock: View {
    let node: MirrorNode
    let limits: ModuleLimits
    @Environment(\.blockLook) private var look
    @Environment(\.moduleEvents) private var events

    var body: some View {
        let style = look.style
        let icon = node.string("icon").flatMap(BlockIcons.icon)
        let shown = shownText(besides: icon)
        let plain = node.string("style") == "plain"
        styled(button(shown, icon: icon, style: style, plain: plain), style: style)
            .disabled(node.bool("disabled") == true)
            .focusable(false)
            .modifier(BlockAccessibility(label: node.string("label"), shown: shown))
    }

    private func shownText(besides icon: IconName?) -> String {
        let inside = node.shownText(max: limits.longText)
        guard icon == nil, ModuleManifest.isBlank(inside), let label = node.string("label") else {
            return inside
        }
        return FieldText.cut(label[...], to: limits.longText)
    }

    // A plain button has no border, so it keeps a little space round its label itself.
    private func button(_ shown: String, icon: IconName?, style: PanelStyle, plain: Bool)
        -> some View
    {
        Button(action: press) {
            HStack(spacing: style.points(4)) {
                if let icon {
                    ButtonIcon(icon: icon, size: style.points(BlockSize.icon))
                }
                if !shown.isEmpty {
                    Text(verbatim: shown).font(style.font(BlockSize.text))
                }
            }
            .padding(.horizontal, style.points(plain ? 4 : 0))
            .padding(.vertical, style.points(plain ? 2 : 0))
        }
    }

    @ViewBuilder
    private func styled(_ button: some View, style: PanelStyle) -> some View {
        switch node.string("style") {
        case "plain":
            button
                .buttonStyle(IconButtonStyle(style: style, colour: ThemeTokens.text.color))
        case "primary":
            button.buttonStyle(DialogButtonStyle(style: style, strong: true))
        default:
            button.buttonStyle(DialogButtonStyle(style: style))
        }
    }

    private func press() {
        guard let handler = node.handler("onPress") else { return }
        events.send(ModuleEvent(handler: handler, value: .null))
    }
}

// A row of options in the look of a panel's tabs, with a line under the chosen one. It shows the
// module's value, so a press only sends the option and the module's answer moves the line.
@MainActor
struct SegmentedBlock: View {
    let node: MirrorNode
    @Environment(\.blockLook) private var look
    @Environment(\.moduleEvents) private var events

    var body: some View {
        let style = look.style
        let current = node.string("value")
        HStack(spacing: 0) {
            ForEach(node.options, id: \.value) { option in
                Button {
                    choose(option.value, current: current)
                } label: {
                    Text(verbatim: option.label).font(style.font(BlockSize.text))
                }
                .buttonStyle(StackTabStyle(style: style, active: option.value == current))
                .focusable(false)
                .accessibilityAddTraits(option.value == current ? .isSelected : [])
            }
        }
        .frame(height: style.points(BlockSize.control))
        .overlay {
            Rectangle().strokeBorder(style.edge, lineWidth: style.points(BlockSize.border))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .modifier(BlockAccessibility(label: node.string("label"), shown: ""))
    }

    private func choose(_ value: String, current: String?) {
        guard value != current, let handler = node.handler("onChange") else { return }
        events.send(ModuleEvent(handler: handler, value: .string(value)))
    }
}

// A pop-up menu of options, as the Event log's session filter draws one: borderless, in the
// panel font. It takes its natural width, which is the width of its widest option, but never
// more than the space it's offered, so a long label is cut short with an ellipsis inside the
// panel.
@MainActor
struct SelectBlock: View {
    let node: MirrorNode
    @Environment(\.blockLook) private var look
    @Environment(\.moduleEvents) private var events

    var body: some View {
        let style = look.style
        let handler = node.handler("onChange")
        let sink = events
        SelectMenu(
            options: node.options, value: node.string("value"), label: node.string("label"),
            font: style.nsFont
        ) { value in
            guard let handler else { return }
            sink.send(ModuleEvent(handler: handler, value: .string(value)))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(height: style.points(BlockSize.control))
    }
}

@MainActor
struct SelectMenu: NSViewRepresentable {
    let options: [BlockOption]
    let value: String?
    let label: String?
    let font: NSFont
    let choose: @MainActor (String) -> Void

    func makeCoordinator() -> SelectChoice { SelectChoice() }

    // The button's natural width, narrowed to the width on offer.
    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView button: NSPopUpButton, context: Context
    ) -> CGSize? {
        let natural = button.intrinsicContentSize
        let width = proposal.width.map { min($0, natural.width) } ?? natural.width
        return CGSize(width: width, height: natural.height)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.isBordered = false
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        button.target = context.coordinator
        button.action = #selector(SelectChoice.chose(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let choice = context.coordinator
        choice.choose = choose
        button.font = font
        button.menu?.font = font
        button.menu?.delegate = choice
        button.setAccessibilityLabel(label)
        choice.take(options, value: value, in: button)
    }
}

// The Select's link back from AppKit: it sends the option picked and keeps the module's value on
// show, so the menu only moves once the module sends its new value, as a Segmented does. Whatever
// the module sends while the menu is open waits until it has closed, so a click always picks the
// option under the pointer.
@MainActor
final class SelectChoice: NSObject, NSMenuDelegate {
    private var options: [BlockOption] = []
    private var value: String?
    // The options the menu's items were made from.
    private var filled: [BlockOption] = []
    private var isOpen = false
    private weak var button: NSPopUpButton?
    var choose: (@MainActor (String) -> Void)?

    func take(_ options: [BlockOption], value: String?, in button: NSPopUpButton) {
        self.options = options
        self.value = value
        self.button = button
        if !isOpen { fill() }
    }

    private func fill() {
        guard let button, let menu = button.menu else { return }
        if filled != options {
            filled = options
            // The items go in through the menu, as the button's own add drops an item whose title
            // is already there, and two options can share a label.
            menu.removeAllItems()
            for option in options {
                let item = menu.addItem(withTitle: option.label, action: nil, keyEquivalent: "")
                item.representedObject = option.value
            }
        }
        // The option with the value, or none when no option has it.
        let index = button.itemArray.firstIndex { $0.representedObject as? String == value }
        button.selectItem(at: index ?? -1)
    }

    func menuWillOpen(_ menu: NSMenu) { isOpen = true }

    // AppKit sends the pick just after the menu closes, so the new options wait for the turn
    // after it.
    func menuDidClose(_ menu: NSMenu) {
        isOpen = false
        Task { [weak self] in
            guard let self, !isOpen else { return }
            fill()
        }
    }

    @objc func chose(_ sender: NSPopUpButton) {
        let picked = sender.selectedItem?.representedObject as? String
        fill()
        guard let picked, picked != value else { return }
        choose?(picked)
    }
}
