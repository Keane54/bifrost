// How Settings looks, all in one place: the sizes of its rows, the band over a group and the parts
// that every section uses, such as its buttons, links, switches and menus. The colours and the type
// are the ones every rebuilt window has (Look, docs/behaviour/look.md).
import AppKit
import BifrostLook
import SwiftUI

@MainActor
enum SettingsLook {
    // MARK: - The sizes, in layout units, so they follow the Interface scale

    static let inset = 20.0
    static let rowHeight = 34.0
    // Over and under a row's text, and between two lines of it.
    static let rowSpace = 4.0
    // Between a label and its control, and between two parts of a control.
    static let gap = 16.0
    static let smallGap = 8.0
    // A label beside its control keeps at least this much, else the control goes under it.
    static let labelWidth = 200.0
    // A sentence gets no wider than this, and neither does a row.
    static let textWidth = 560.0
    static let pageWidth = 760.0
    static let pageEnd = 40.0
    static let groupEnd = 22.0
    static let bandHeight = 32.0
    static let fieldHeight = 24.0
    // A line of what's typed in a field of many lines.
    static let areaLine = 18.0
    static let keyRow = 28.0
    static let keyColumn = 100.0
    static let sidebarRow = 28.0
    static let sidebarGap = 17.0
    static let titleHeight = 44.0
    static let backHeight = 28.0

    // MARK: - The colours

    static let title = Look.strong.color
    static let label = Look.text.color
    static let second = Look.second.color
    static let off = 0.4

    // MARK: - The shapes

    // Between two rows of a group, with the sides of the page free.
    static func divider(_ style: PanelStyle) -> some View {
        Rectangle().fill(Look.rowLine.color).frame(height: style.points(1))
            .padding(.horizontal, style.points(inset))
            .accessibilityHidden(true)
    }

    static func hairline(_ style: PanelStyle) -> some View {
        Rectangle().fill(Look.hairline.color).frame(height: style.points(1))
            .accessibilityHidden(true)
    }

    // MARK: - The buttons

    static func button(_ style: PanelStyle, main: Bool = false) -> LookButtonStyle {
        LookButtonStyle(style: style, main: main, small: true)
    }
}

extension View {
    // One row of a group. The line is over it, and groupShape cuts the one of the first row off.
    func rowShape(_ style: PanelStyle) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { SettingsLook.divider(style) }
    }

    // What holds the rows of a group.
    func groupShape(_ style: PanelStyle) -> some View {
        padding(.top, -style.points(1)).clipped()
    }

    // The sides of the page, for what isn't a row by itself.
    func pageSides(_ style: PanelStyle) -> some View {
        padding(.horizontal, style.points(SettingsLook.inset))
    }

    // A sentence that explains something: under a name, beside a control or over a group.
    func noteText(_ style: PanelStyle, _ colour: TokenColour = Look.second) -> some View {
        font(style.font(.note))
            .foregroundStyle(colour.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: style.points(SettingsLook.textWidth), alignment: .leading)
    }

    // A sentence on a page that isn't in a row.
    func pageNote(_ style: PanelStyle) -> some View {
        noteText(style)
            .pageSides(style)
            .padding(.top, style.points(10))
            .padding(.bottom, style.points(5))
    }

    // Where you are: the row that a link led to, and the result that Return opens.
    func chosen(_ isChosen: Bool, _ style: PanelStyle) -> some View {
        background {
            if isChosen {
                HStack(spacing: 0) {
                    Rectangle().fill(Look.accent.color).frame(width: style.points(Look.stripe))
                    Rectangle().fill(Look.selected.color)
                }
                .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - The band

// The heading over a group, from edge to edge, with room for a button at the right. On its page it
// stays at the top while its rows go by, until the next one takes its place.
struct SettingsBand<Accessory: View>: View {
    let title: String
    let style: PanelStyle
    var isPinned = true
    @ViewBuilder let accessory: Accessory

    var body: some View {
        let pins = isPinned
        HStack(spacing: style.points(SettingsLook.gap)) {
            Text(title)
                .font(style.font(.name, weight: .semibold))
                .foregroundStyle(SettingsLook.title)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            accessory
        }
        .pageSides(style)
        .frame(height: style.points(SettingsLook.bandHeight))
        .background(Look.band.color)
        .overlay(alignment: .top) { SettingsLook.hairline(style) }
        .overlay(alignment: .bottom) { SettingsLook.hairline(style) }
        .visualEffect { content, proxy in
            // One point further, so its own line hides behind the one above the page.
            content.offset(y: pins ? max(0, -1 - proxy.frame(in: .scrollView).minY) : 0)
        }
        // Over the rows of its own group. A later group is over this one by itself.
        .zIndex(1)
    }
}

extension SettingsBand where Accessory == EmptyView {
    init(title: String, style: PanelStyle, isPinned: Bool = true) {
        self.init(title: title, style: style, isPinned: isPinned) { EmptyView() }
    }
}

// MARK: - The controls

// A link in a sentence or beside a value: the text, with the accent under it.
struct SettingsLinkStyle: ButtonStyle {
    let style: PanelStyle

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, style: style)
    }

    private struct Face: View {
        let configuration: Configuration
        let style: PanelStyle
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let isLit = enabled && (hovered || configuration.isPressed)
            configuration.label
                .underline(color: (isLit ? Look.accent : Look.accentQuiet).color)
                .foregroundStyle((isLit ? Look.strong : Look.text).color)
                .opacity(enabled ? 1 : SettingsLook.off)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

// The switch of a setting that works at once.
struct SettingsSwitch: View {
    let label: String
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(label, isOn: Binding(get: { isOn }, set: { value in set(value) }))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.mini)
            .tint(ThemeTokens.usage.color)
            .fixedSize()
    }
}

// The menu of a setting with a few choices: the chosen one with two arrows, and an edge only under
// the pointer.
struct SettingsMenu<Value: Hashable>: View {
    let style: PanelStyle
    let label: String
    let value: Value
    let choices: [RowChoice<Value>]
    // A choice that's there to be seen, such as a server that isn't connected.
    var isOff: (Value) -> Bool = { _ in false }
    let choose: (Value) -> Void

    var body: some View {
        let shown = choices.first { $0.value == value }?.text ?? ""
        Menu {
            Picker(label, selection: Binding(get: { value }, set: { choice in choose(choice) })) {
                ForEach(choices, id: \.self) { choice in
                    Text(choice.text).tag(choice.value).selectionDisabled(isOff(choice.value))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            MenuFace(style: style, text: shown)
        }
        .settingsMenuLook(style, label: label, value: shown)
    }
}

extension View {
    // A menu with MenuFace on it. The edge under the pointer reaches past the row, so the text
    // lines up with the other rows.
    func settingsMenuLook(_ style: PanelStyle, label: String, value: String) -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .padding(.horizontal, style.points(-6))
            .accessibilityLabel(label)
            .accessibilityValue(value)
    }
}

// What a menu shows while it's closed. With no text it's only the arrows, beside a field.
struct MenuFace: View {
    let style: PanelStyle
    var text: String?
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        let isLit = enabled && hovered
        HStack(spacing: style.points(6)) {
            if let text {
                Text(text)
                    .font(style.font(.name))
                    .foregroundStyle((isLit ? Look.strong : Look.text).color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: style.points(9), weight: .medium))
                .foregroundStyle(SettingsLook.second)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, style.points(6))
        .frame(height: style.points(SettingsLook.fieldHeight))
        .background(isLit ? Look.raised.color : .clear)
        .overlay {
            if isLit {
                Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
                    .accessibilityHidden(true)
            }
        }
        .opacity(enabled ? 1 : SettingsLook.off)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

// A few choices side by side in one edge. isOn says which are chosen, as one of two layouts is and
// some of the seven days are.
struct SettingsSegments<Value: Hashable>: View {
    let style: PanelStyle
    let choices: [RowChoice<Value>]
    let isOn: (Value) -> Bool
    let press: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element) { index, choice in
                Button(choice.text) { press(choice.value) }
                    .buttonStyle(
                        SegmentStyle(style: style, isOn: isOn(choice.value), isFirst: index == 0)
                    )
                    .accessibilityAddTraits(isOn(choice.value) ? .isSelected : [])
            }
        }
        .overlay {
            Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .fixedSize()
    }

    private struct SegmentStyle: ButtonStyle {
        let style: PanelStyle
        let isOn: Bool
        let isFirst: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(style.font(.name))
                .lineLimit(1)
                .foregroundStyle((isOn ? Look.strong : Look.second).color)
                .padding(.horizontal, style.points(10))
                .frame(height: style.points(SettingsLook.fieldHeight))
                .background(
                    (isOn ? Look.selected : configuration.isPressed ? Look.hover : nil)?.color
                        ?? .clear
                )
                .overlay(alignment: .bottom) {
                    if isOn {
                        Rectangle().fill(Look.accent.color)
                            .frame(height: style.points(Look.stripe))
                    }
                }
                .overlay(alignment: .leading) {
                    if !isFirst {
                        Rectangle().fill(Look.hairline.color).frame(width: style.points(1))
                    }
                }
                .contentShape(Rectangle())
        }
    }
}

// MARK: - The marks

// What went wrong or needs you: the sign has the colour, and the sentence stays easy to read.
struct SignedNote<Action: View>: View {
    let style: PanelStyle
    let text: String
    var colour = Look.needsYou
    @ViewBuilder let action: Action

    var body: some View {
        HStack(alignment: .top, spacing: style.points(7)) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: style.points(12)))
                .foregroundStyle(colour.color)
                .frame(height: style.points(Look.Role.note.line))
                .accessibilityHidden(true)
            Text(text).noteText(style, Look.text)
            action
        }
    }
}

extension SignedNote where Action == EmptyView {
    init(style: PanelStyle, text: String, colour: TokenColour = Look.needsYou) {
        self.init(style: style, text: text, colour: colour) { EmptyView() }
    }
}

// The square of what isn't on its default.
struct ChangedMark: View {
    let style: PanelStyle

    var body: some View {
        Rectangle()
            .fill(Look.new.color)
            .frame(width: style.points(Look.newSize), height: style.points(Look.newSize))
    }
}

// A small button with only a sign, such as the x of an entry.
struct SettingsIconButton: View {
    let style: PanelStyle
    let icon: IconName
    let label: String
    // What a screen reader hears, when the label alone doesn't say of what.
    var spoken: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ButtonIcon(icon: icon, size: style.points(14))
                .frame(width: style.points(24), height: style.points(24))
        }
        .buttonStyle(
            IconButtonStyle(
                style: style, colour: SettingsLook.second, hoverColour: SettingsLook.title,
                hoverFill: Look.hover.color)
        )
        .accessibilityLabel(spoken ?? label)
        .background(TipAnchor(text: label, side: .top))
    }
}
