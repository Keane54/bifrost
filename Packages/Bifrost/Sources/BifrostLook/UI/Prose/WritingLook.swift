// How text that somebody wrote looks, which the release notes and all of the PR Workspace share
// (docs/behaviour/review-window.md, "What's been written" and "Writing").
import AppKit
import SwiftUI

@MainActor
package enum WritingLook {
    package static let style = PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: 0)
    package static let button = LookButtonStyle(style: style, small: true)
    // The one to press. A card has at most one.
    package static let mainButton = LookButtonStyle(style: style, main: true, small: true)

    // What you type is in the font of the code. It's prose once it's a comment.
    package static let font = Fonts.look(.code)
    package static let proseFont = Fonts.look(.prose)
    package static let codeFont = Fonts.look(.code)
    package static let code = text(.code)
    package static let name = text(.name)
    // Between the lines, on top of what the font asks for.
    package static let leading = 4.0
    package static let inset = NSSize(width: 10, height: 8)
    package static let leastHeight = 64.0
    // A longer text in a card scrolls in itself. Two of them still fit a window.
    package static let mostText = 240.0
    package static let widest = 760.0
    package static let space = 8.0
    package static let padding = 12.0
    package static let side = 14.0
    // Where everything in Files ends at the right.
    package static let end = 12.0
    package static let card = SoftLook.sideBar.color
    package static let box = SoftLook.field.color
    package static let dim = Look.second.color

    package static func text(_ role: Look.Role, _ weight: NSFont.Weight? = nil) -> Font {
        style.font(role, weight: weight)
    }
}

// Text that takes you somewhere: it's underlined under the pointer.
package struct QuietLink: ButtonStyle {
    // The whole line lights up instead.
    private let isPlain: Bool
    // It stands by itself under a text, where nothing else says that it's a link.
    private let isUnderlined: Bool

    package init(isPlain: Bool = false, isUnderlined: Bool = false) {
        self.isPlain = isPlain
        self.isUnderlined = isUnderlined
    }

    package func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isPlain: isPlain, isUnderlined: isUnderlined)
    }

    private struct Face: View {
        let configuration: Configuration
        let isPlain: Bool
        let isUnderlined: Bool
        @State private var isPointed = false

        var body: some View {
            configuration.label
                .foregroundStyle(
                    isPointed
                        ? Look.strong.color : isUnderlined ? Look.text.color : Look.second.color
                )
                .underline(isUnderlined || isPointed && !isPlain)
                .background(isPointed && isPlain ? Look.hover.color : .clear)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

package struct HairLine: View {
    package init() {}

    package var body: some View {
        Rectangle().fill(Look.hairline.color).frame(height: 1).accessibilityHidden(true)
    }
}
