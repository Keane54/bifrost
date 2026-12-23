// The table of Settings > Keyboard (docs/behaviour/keys.md, "Changing a key"). A click on a key
// records a new one under its line, and the recording, the checks and the saves are in KeysSection.
// A key that two actions share names the other one, with the way there.
import BifrostKeyboard
import BifrostLook
import BifrostSessions
import SwiftUI

struct KeyTableView: View {
    let model: SettingsModel

    var body: some View {
        let style = PanelStyle(model)
        let section = KeysSection(model: model)
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.intro).pageNote(style).padding(.bottom, style.points(SettingsLook.gap))
            if model.keyErrorSlot == nil { ErrorLine(model: model, row: KeysSection.row) }
            ForEach(KeyTable.groups, id: \.title) { group in
                SettingsBand(title: group.title, style: style) {
                    if group.title == KeyTable.groups.first?.title {
                        Button(KeysSection.resetAllConfirm.confirm) {
                            Task { await section.resetAll() }
                        }
                        .buttonStyle(SettingsLook.button(style))
                        .disabled(!section.canResetAll)
                    }
                }
                if group.lines.contains(where: { $0.slots.count > 1 }) { columns(style) }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                        switch item {
                        case .line(let line): KeyLineView(model: model, line: line)
                        case .run(let name, let lines): run(name, lines, style)
                        }
                    }
                }
                .groupShape(style)
                .frame(maxWidth: style.points(SettingsLook.pageWidth), alignment: .leading)
                .padding(.bottom, style.points(SettingsLook.groupEnd))
            }
        }
    }

    nonisolated static let intro =
        "Click a key to change it. A single key works when you're not in a chat window or a text "
        + "box, and a key you hold works on the row you click."

    private func columns(_ style: PanelStyle) -> some View {
        KeyColumns(style: style, alignment: .bottom) {
            Color.clear.frame(height: 0)
            ForEach(KeyColumn.allCases, id: \.self) { column in
                Text(column.title)
                    .font(style.font(.second))
                    .foregroundStyle(SettingsLook.second)
                    // A narrow page puts the longer ones on two lines.
                    .fixedSize(horizontal: false, vertical: true)
                    // The names stand over the text in the keys and not over their edges.
                    .padding(.leading, style.points(7))
            }
        }
        .pageSides(style)
        .padding(.vertical, style.points(4))
        .frame(minHeight: style.points(24))
        .frame(maxWidth: style.points(SettingsLook.pageWidth))
        // Each key says its column itself.
        .accessibilityHidden(true)
    }

    // A refused save has to stay in sight, so a run with one can't be closed.
    @ViewBuilder
    private func run(_ name: String, _ lines: [KeyLine], _ style: PanelStyle) -> some View {
        let slots = lines.flatMap(\.slots)
        let changes = KeyChanges(stored: model.store.settings.keys)
        let isOpen =
            model.openRuns.contains(name)
            || model.error(of: KeysSection.row) != nil
                && slots.contains { $0 == model.keyErrorSlot }
        let isChanged = slots.contains { changes[$0] != nil }
        Button {
            if isOpen { model.openRuns.remove(name) } else { model.openRuns.insert(name) }
        } label: {
            HStack(spacing: style.points(6)) {
                ButtonIcon(icon: isOpen ? .chevronDown : .chevronRight, size: style.points(12))
                    .foregroundStyle(SettingsLook.second)
                Text("\(name) 1 to \(lines.count)")
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(
            (isOpen ? "Open" : "Closed") + (isChanged ? ", changed" : "")
        )
        .pageSides(style)
        .frame(minHeight: style.points(SettingsLook.keyRow))
        .overlay(alignment: .topLeading) { if isChanged { RowMark(style: style, top: 12) } }
        .rowShape(style)
        if isOpen {
            ForEach(lines) { KeyLineView(model: model, line: $0, isInRun: true) }
        }
    }
}

// A name and its three columns of keys. On a narrow page the columns give the name some of their
// room, and as every line works it out the same way they still stand under each other.
private struct KeyColumns: Layout {
    private let alignment: VerticalAlignment
    private let (least, most, name, page): (CGFloat, CGFloat, CGFloat, CGFloat)

    @MainActor
    init(style: PanelStyle, alignment: VerticalAlignment = .center) {
        self.alignment = alignment
        (least, most, name, page) = (
            style.points(60), style.points(SettingsLook.keyColumn), style.points(150),
            style.points(SettingsLook.pageWidth)
        )
    }

    private func widths(_ width: CGFloat) -> (name: CGFloat, column: CGFloat) {
        let column = min(most, max(least, (width - name) / 3))
        return (max(0, width - column * 3), column)
    }

    private func sizes(_ width: CGFloat, _ subviews: Subviews) -> [CGSize] {
        let (name, column) = widths(width)
        return subviews.indices.map { index in
            subviews[index].sizeThatFits(
                ProposedViewSize(width: index == 0 ? name : column, height: nil))
        }
    }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(
            by: CGSize(width: page, height: 0)
        ).width
        return CGSize(width: width, height: sizes(width, subviews).map(\.height).max() ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let (name, column) = widths(bounds.width)
        for (index, size) in sizes(bounds.width, subviews).enumerated() {
            let x = index == 0 ? 0 : name + CGFloat(index - 1) * column
            let room = bounds.height - size.height
            subviews[index].place(
                at: CGPoint(
                    x: bounds.minX + x,
                    y: bounds.minY + (alignment == .bottom ? room : room / 2)),
                proposal: ProposedViewSize(size))
        }
    }
}

// One thing you can do, with its keys. The results of a search show it too.
struct KeyLineView: View {
    let model: SettingsModel
    let line: KeyLine
    var isInRun = false
    @Environment(\.settingsPage) private var page

    var body: some View {
        let style = PanelStyle(model)
        let section = KeysSection(model: model)
        let stored = KeyChanges(stored: model.store.settings.keys)
        let keys = KeyMap(stored)
        VStack(alignment: .leading, spacing: 0) {
            KeyColumns(style: style) {
                Text(line.label)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(isInRun ? SettingsLook.second : SettingsLook.label)
                .padding(.leading, isInRun ? style.points(18) : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(KeyColumn.allCases, id: \.self) { column in
                    HStack(spacing: style.points(4)) {
                        ForEach(line.slots(in: column), id: \.self) { slot in
                            key(
                                slot, column, keys[slot], isChanged: stored[slot] != nil, section,
                                style)
                        }
                    }
                }
            }
            .pageSides(style)
            .padding(.vertical, style.points(SettingsLook.rowSpace))
            .frame(minHeight: style.points(SettingsLook.keyRow))
            if let slot = recording { recorder(slot, keys, stored, section, style) }
            ForEach(shared(keys), id: \.self) { other in
                conflict(
                    "\(other.label) has \(KeysSection.keyText(keys[other])) too.", other, style)
            }
            if let slot = model.keyErrorSlot, line.slots.contains(slot) {
                ErrorLine(model: model, row: KeysSection.row)
            }
        }
        .overlay(alignment: .topLeading) {
            if line.slots.contains(where: { stored[$0] != nil }) { RowMark(style: style, top: 12) }
        }
        .rowShape(style)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(line.label)
        .arrival(.keys, item: line.id)
    }

    // The slot of the line that records. A search result and the page behind it can show the same
    // line, and only the one in front may take the keys.
    private var recording: KeySlot? {
        let isInFront = page?.isResult == (model.navigator.results != nil)
        guard isInFront, let slot = model.recording?.slot, line.slots.contains(slot) else {
            return nil
        }
        return slot
    }

    // The other actions with a key of this line, which a file from another Mac can have.
    private func shared(_ keys: KeyMap) -> [KeySlot] {
        keys.conflicts.flatMap { pair in
            (line.slots.contains(pair.first) ? [pair.second] : [])
                + (line.slots.contains(pair.second) ? [pair.first] : [])
        }
    }

    private func key(
        _ slot: KeySlot, _ column: KeyColumn, _ binding: KeyBinding, isChanged: Bool,
        _ section: KeysSection, _ style: PanelStyle
    ) -> some View {
        let name = KeysSection.keyText(binding)
        return Button {
            section.startRecording(slot)
        } label: {
            if slot == recording {
                Text("Type it")
            } else {
                Text(KeyFace.text(name, style))
            }
        }
        .buttonStyle(
            KeyFace(
                style: style, records: slot == recording, isChanged: isChanged,
                isOff: binding == .off)
        )
        .disabled(!section.canChange)
        .accessibilityLabel("\(column.title), \(name)\(isChanged ? ", changed" : "")")
        .accessibilityHint("Records a new key")
    }

    private func recorder(
        _ slot: KeySlot, _ keys: KeyMap, _ stored: KeyChanges, _ section: KeysSection,
        _ style: PanelStyle
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            section.prompt(slot, style)
            HStack(spacing: style.points(SettingsLook.gap)) {
                if let other = model.recording?.conflict {
                    Button("Show \(other.label)") { show(other) }
                }
                if keys[slot] != .off {
                    Button("Remove the key") { finish(section.clear(slot)) }
                }
                if stored[slot] != nil {
                    Button("Reset to \(KeysSection.keyText(KeyMap.defaults[slot]))") {
                        finish(section.reset(slot))
                    }
                }
            }
            .buttonStyle(SettingsLinkStyle(style: style))
            .font(style.font(.note))
            .pageSides(style)
            .padding(.bottom, style.points(6))
        }
    }

    private func finish(_ saving: Task<Bool, Never>) { model.recording = nil }

    private func conflict(_ text: String, _ other: KeySlot, _ style: PanelStyle) -> some View {
        SignedNote(style: style, text: text) {
            Button("Show it") { show(other) }
                .buttonStyle(SettingsLinkStyle(style: style))
                .font(style.font(.note))
                .fixedSize()
        }
        .pageSides(style)
        .padding(.bottom, style.points(6))
    }

    private func show(_ slot: KeySlot) {
        guard let other = KeyTable.line(slot.text) else { return }
        model.recording = nil
        model.navigator.follow(
            SettingsTarget(.keys, item: other.id), from: SettingsTarget(.keys, item: line.id))
    }
}

// A key as it stands on a keyboard: small, with an edge. The accent is round the one that records,
// and at less strength round one that was changed.
private struct KeyFace: ButtonStyle {
    let style: PanelStyle
    let records: Bool
    let isChanged: Bool
    let isOff: Bool

    // Geist Mono has none of the signs of the modifiers and draws them too small from another font,
    // so the system font has them.
    static func text(_ name: String, _ style: PanelStyle) -> AttributedString {
        var text = AttributedString()
        for sign in name where sign != " " || name == KeysSection.noKey {
            var part = AttributedString(String(sign))
            if !sign.isASCII { part.font = style.font(.note) }
            text += part
        }
        return text
    }

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, look: self)
    }

    private struct Face: View {
        let configuration: Configuration
        let look: KeyFace
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let style = look.style
            let isLit = enabled && hovered
            configuration.label
                .font(style.font(.name))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(text(isLit).color)
                .padding(.horizontal, style.points(6))
                .frame(minWidth: style.points(22))
                .frame(height: style.points(20))
                .background(look.records ? Look.selected.color : .clear)
                .overlay {
                    if let edge = edge(isLit) {
                        Rectangle().strokeBorder(edge.color, lineWidth: style.points(1))
                            .accessibilityHidden(true)
                    }
                }
                .opacity(enabled ? 1 : SettingsLook.off)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }

        private func text(_ isLit: Bool) -> TokenColour {
            if look.records || look.isChanged && !look.isOff { return Look.accent }
            return isLit ? Look.strong : look.isOff ? Look.faint : Look.text
        }

        private func edge(_ isLit: Bool) -> TokenColour? {
            if look.records || isLit { return Look.accent }
            if look.isChanged { return Look.accentQuiet }
            return look.isOff ? nil : Look.controlEdge
        }
    }
}
