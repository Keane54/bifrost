import BifrostLook
import BifrostModuleHostCore
import SwiftUI

// The tones a Badge can take, each one of Bifrost's own colours, so a module can say what a badge
// means but never pick a colour.
nonisolated package enum BadgeTone: String, Sendable, CaseIterable {
    case neutral, accent, success, warning, danger

    package var colour: TokenColour {
        switch self {
        case .neutral: ThemeTokens.textDim
        case .accent: ThemeTokens.accent
        case .success: ThemeTokens.watchGreen
        case .warning: ThemeTokens.boxYellow
        case .danger: ThemeTokens.boxRed
        }
    }
}

// The icon a block draws for a name a module gave. Only the names in ModuleIcons count, even
// though Bifrost has more icons, so the set a module can use stays the one the shadow tree checks.
nonisolated package enum BlockIcons {
    package static func icon(_ name: String) -> IconName? {
        ModuleIcons.names.contains(name) ? IconName(rawValue: name) : nil
    }
}

// The sizes of the blocks in layout units, so the Interface scale applies to them.
nonisolated enum BlockSize {
    // The space between blocks when a Stack, Row or Toolbar gives no gap, and between a List's
    // rows.
    static let gap = 8.0
    static let listGap = 4.0
    // The panel's and a Card's inner space.
    static let padding = 8.0
    static let text = 12.0
    static let small = 11.0
    // The heading sizes for levels 1 to 3.
    static let headings = [16.0, 14.0, 12.0]
    static let statValue = 16.0
    static let emptyTitle = 13.0
    static let icon = 12.0
    static let emptyIcon = 20.0
    // The height of a field, a Segmented and a Select.
    static let control = 20.0
    // The width a view that can shrink counts for as a Toolbar's rows fill up.
    static let toolbarLeast = 80.0
    static let border = 1.0
}

// What every block needs from its panel to draw at the Interface scale, handed down through the
// environment. It holds plain values, as PanelStyle belongs to the main actor and an
// environment default can't make one.
nonisolated struct BlockLook: Sendable, Equatable {
    var metrics: CanvasMetrics
    var transparency: Int
}

extension BlockLook {
    @MainActor var style: PanelStyle { PanelStyle(metrics: metrics, transparency: transparency) }
}

extension EnvironmentValues {
    @Entry var blockLook = BlockLook(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: ThemeTokens.defaultTransparency)
}

// One choice of a Segmented or a Select.
nonisolated struct BlockOption: Sendable, Equatable {
    let value: String
    let label: String
}

extension MirrorNode {
    // The text a block shows from its text nodes, run together, leaving out any that are hidden.
    // React splits "Liked {likes}" into two text nodes, so this is what puts them back. It stops
    // at max UTF-16 units on a whole character, so one block never lays out more than one long
    // text however many text nodes a module hangs on it, and the nodes past the cap aren't read,
    // so a change to one of them doesn't redraw the block.
    func shownText(max: Int) -> String {
        var shown = ""
        var units = 0
        for child in children where !child.hidden {
            shown += child.text
            units += child.text.utf16.count
            if units > max { return FieldText.cut(shown[...], to: max) }
        }
        return shown
    }

    // The options prop of a Segmented or a Select. The shadow tree has checked its shape.
    var options: [BlockOption] {
        guard case .array(let items)? = props["options"] else { return [] }
        return items.compactMap { item in
            guard case .object(let fields) = item, case .string(let value)? = fields["value"],
                case .string(let label)? = fields["label"]
            else { return nil }
            return BlockOption(value: value, label: label)
        }
    }
}

// A control's label for accessibility when the module gave one, with the text it shows as its
// value, so the text on screen isn't lost when the label differs from it.
@MainActor
struct BlockAccessibility: ViewModifier {
    let label: String?
    let shown: String

    func body(content: Content) -> some View {
        if let label {
            if !shown.isEmpty && shown != label {
                content.accessibilityLabel(Text(verbatim: label))
                    .accessibilityValue(Text(verbatim: shown))
            } else {
                content.accessibilityLabel(Text(verbatim: label))
            }
        } else {
            content
        }
    }
}
