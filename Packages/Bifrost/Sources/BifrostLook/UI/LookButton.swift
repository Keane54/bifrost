// The button of the rebuilt windows and panels, for SwiftUI (LookButtonStyle) and for AppKit
// (LookButton): square, with an edge and a quiet fill. The one to press (main) has the accent round
// it and a tint of it inside, and a view has at most one. The panels that aren't rebuilt keep
// DialogButtonStyle. The focus ring is the system's.
import AppKit
import SwiftUI

// What both draw.
private enum ButtonLook {
    static let height = 26.0
    static let small = 24.0
    static let side = 10.0
    static let off = 0.4

    static func edge(main: Bool) -> TokenColour { main ? Look.accent : Look.controlEdge }

    static func text(main: Bool, hovered: Bool, soft: Bool = false) -> TokenColour {
        if soft { return main || hovered ? SoftLook.strong : SoftLook.text }
        return main || hovered ? Look.strong : Look.text
    }

    static func fill(
        main: Bool, hovered: Bool, pressed: Bool, soft: Bool = false
    ) -> TokenColour? {
        if main { return Look.accent.opacity(hovered || pressed ? 0.3 : 0.18) }
        if pressed { return Look.accent.opacity(0.12) }
        if soft { return hovered ? SoftLook.raisedMore : SoftLook.raised }
        return hovered ? Look.raisedMore : Look.raised
    }
}

package struct LookButtonStyle: ButtonStyle {
    let style: PanelStyle
    let main: Bool
    let small: Bool

    package init(style: PanelStyle, main: Bool = false, small: Bool = false) {
        self.style = style
        self.main = main
        self.small = small
    }

    package func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, look: self)
    }

    private struct Face: View {
        let configuration: Configuration
        let look: LookButtonStyle
        @Environment(\.isEnabled) private var enabled
        @State private var pointed = false

        var body: some View {
            let hovered = enabled && pointed
            let fill = ButtonLook.fill(
                main: look.main, hovered: hovered, pressed: enabled && configuration.isPressed,
                soft: look.style.isSoft)
            let height = look.small ? ButtonLook.small : ButtonLook.height
            configuration.label
                .font(look.style.font(.name, weight: .medium))
                .tracking(Look.Role.name.tracking)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(
                    ButtonLook.text(main: look.main, hovered: hovered, soft: look.style.isSoft)
                        .color
                )
                .padding(.horizontal, look.style.points(ButtonLook.side))
                .frame(height: look.style.points(height))
                .background(fill?.color ?? .clear)
                .overlay {
                    Rectangle()
                        .strokeBorder(
                            ButtonLook.edge(main: look.main).color,
                            lineWidth: look.style.points(1)
                        )
                        .accessibilityHidden(true)
                }
                .opacity(enabled ? 1 : ButtonLook.off)
                .contentShape(Rectangle())
                .onHover { pointed = $0 }
        }
    }
}

package final class LookButton: NSButton {
    package var isMain: Bool {
        didSet { restyle() }
    }
    // For a button in a panel, which follows the Interface scale. A window stays at 100.
    package var metrics = CanvasMetrics(interfaceScale: 100) {
        didSet { restyle() }
    }
    private let isSmall: Bool
    private var hovered = false {
        didSet { restyle() }
    }

    package init(
        _ title: String, main: Bool = false, small: Bool = false, target: AnyObject? = nil,
        action: Selector? = nil
    ) {
        isMain = main
        isSmall = small
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        self.title = title
        self.target = target
        self.action = action
        // The button shows a press with its layer, not with the look of the cell.
        (cell as? NSButtonCell)?.highlightsBy = []
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        addHoverArea(.activeInKeyWindow)
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    package override var title: String {
        didSet { restyle() }
    }

    package override var isEnabled: Bool {
        didSet { restyle() }
    }

    package override var intrinsicContentSize: NSSize {
        NSSize(
            width: attributedTitle.size().width.rounded(.up) + metrics.points(ButtonLook.side) * 2,
            height: metrics.points(isSmall ? ButtonLook.small : ButtonLook.height))
    }

    // The title's colour follows the state, so the text is set again with it.
    private func restyle() {
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: Fonts.look(.name, weight: .medium, metrics: metrics),
                .foregroundColor:
                    ButtonLook.text(main: isMain, hovered: isEnabled && hovered).nsColor,
            ])
        alphaValue = isEnabled ? 1 : ButtonLook.off
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    package override var wantsUpdateLayer: Bool { true }

    package override func updateLayer() {
        layer?.borderWidth = metrics.points(1)
        layer?.borderColor = ButtonLook.edge(main: isMain).cgColor
        layer?.backgroundColor =
            ButtonLook.fill(
                main: isMain, hovered: isEnabled && hovered, pressed: isHighlighted)?.cgColor
    }

    package override func mouseEntered(with event: NSEvent) { hovered = true }
    package override func mouseExited(with event: NSEvent) { hovered = false }

    package override var focusRingMaskBounds: NSRect { bounds }
    package override func drawFocusRingMask() { bounds.fill() }
}
