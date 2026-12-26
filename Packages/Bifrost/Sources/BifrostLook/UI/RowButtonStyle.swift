import SwiftUI

// A small button in a panel: a border, a dark fill, the strong text colour under the pointer
// and the press tint of the panel during a press. dim gives the dim text colour (Remove), strong
// the strong text colour (Review on a new request), and tinted the colour of a result of Claude
// for the text and the border (Approve, Comment, Request changes, and the green Review of a My PRs
// row where proposals wait). A disabled button is faint.
package struct RowButtonStyle: ButtonStyle {
    package enum Tone {
        case plain, dim, strong
        case tinted(Color)
    }

    private let tone: Tone
    private let style: PanelStyle

    package init(tone: Tone, style: PanelStyle) {
        self.tone = tone
        self.style = style
    }

    package func makeBody(configuration: Configuration) -> some View {
        RowButton(configuration: configuration, tone: tone, style: style)
    }

    private struct RowButton: View {
        let configuration: Configuration
        let tone: Tone
        let style: PanelStyle
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, style.points(6))
                .frame(minHeight: style.points(16))
                .foregroundStyle(colour)
                .background(
                    configuration.isPressed && enabled ? style.press : Color.black.opacity(0.35))
                .overlay {
                    Rectangle().strokeBorder(edge, lineWidth: style.points(1))
                }
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .animation(.easeInOut(duration: 0.15), value: hovered)
        }

        private var colour: Color {
            if hovered && enabled { return ThemeTokens.textStrong.color }
            switch tone {
            case .plain: return ThemeTokens.text.color
            case .dim: return ThemeTokens.textDim.color
            case .strong: return ThemeTokens.textStrong.color
            case .tinted(let tint): return tint
            }
        }

        private var edge: Color {
            if case .tinted(let tint) = tone { return tint }
            return style.edge
        }
    }
}
