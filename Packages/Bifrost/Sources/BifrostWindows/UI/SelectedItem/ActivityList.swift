// The list of Selected Item (docs/behaviour/actions.md, "What runs and what happened"): what the
// session runs now, a line, and what happened in it, newest first.
import AppKit
import BifrostKeyboard
import BifrostLook
import SwiftUI

struct ActivityList: View {
    let list: ActivityPart
    // The line with the stripe while the list has the keyboard.
    let picked: ActivityPart.Line.ID?
    let style: PanelStyle
    let reader: ListReader
    let press: (ActivityPart.Line.ID) -> Void

    var body: some View {
        let count = list.running.count + list.happened.count
        // A session can have hundreds of these, so only the ones in view are made.
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(list.running) { line($0, of: count, hasRule: false) }
            ForEach(list.happened) { event in
                line(
                    event, of: count,
                    hasRule: !list.running.isEmpty && event.id == list.happened.first?.id)
            }
        }
        .padding(.top, style.points(6))
        .padding(.bottom, style.points(10))
    }

    // The hairline is part of the first line under it, so that there's a line everywhere.
    private func line(
        _ line: ActivityPart.Line, of count: Int, hasRule: Bool
    ) -> some View {
        ActivityLine(line: line, isPicked: line.id == picked, style: style) { press(line.id) }
            .padding(.top, hasRule ? style.points(15) : 0)
            .overlay(alignment: .top) {
                if hasRule {
                    HairLine().padding(.horizontal, style.points(DetailsSize.side))
                        .padding(.top, style.points(7))
                }
            }
            .onGeometryChange(for: ListReader.Place.self) { proxy in
                let frame = proxy.frame(in: .named(ListReader.space))
                return ListReader.Place(top: frame.minY, bottom: frame.maxY, lines: count)
            } action: { old, new in
                reader.moved(from: old, to: new)
            }
    }
}

// The time, the sign, what it is, and one line about it under that. The line of an agent opens for
// its result and what else is known.
private struct ActivityLine: View {
    let line: ActivityPart.Line
    let isPicked: Bool
    let style: PanelStyle
    let press: () -> Void
    @State private var isPointed = false

    private static let line = 18.0

    var body: some View {
        HStack(alignment: .top, spacing: style.points(9)) {
            Text(line.time)
                .foregroundStyle((line.isEvent ? SoftLook.faint : SoftLook.text).color)
                .fixedSize()
                .frame(width: style.points(44), alignment: .leading)
                .background(TipAnchor(text: line.timeTip, side: .top))
            HStack(alignment: .top, spacing: style.points(9)) {
                LineSign(sign: line.sign, style: style)
                    .frame(height: style.points(Self.line))
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: line.title)
                        .foregroundStyle((line.isRed ? Look.failed : SoftLook.strong).color)
                        .lineLimit(line.isOpen ? nil : 1)
                    if let text = line.text { about(text) }
                    if line.isOpen, let more = line.more { rest(more) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TipAnchor(text: tip, side: .top))
            }
            // An agent of an agent is one step in, and very deep ones share the last step.
            .padding(.leading, style.points(18 * Double(min(line.depth, 4))))
            if line.more != nil {
                ButtonIcon(icon: .chevronRight, size: style.points(14))
                    .foregroundStyle(SoftLook.second.color)
                    .rotationEffect(.degrees(line.isOpen ? 90 : 0))
                    .frame(height: style.points(Self.line))
                    .accessibilityHidden(true)
            }
        }
        .lineHeight(.exact(points: style.points(Self.line)))
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.vertical, style.points(5))
        .background(isPicked ? Look.selected.color : isHovered ? SoftLook.sideBar.color : .clear)
        .overlay(alignment: .leading) {
            if isPicked {
                Look.accent.color.frame(width: style.points(Look.stripe)).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onHover { isPointed = $0 }
        .modifier(Opens(line: line, press: press))
    }

    private var isHovered: Bool { isPointed && line.more != nil }

    // What happened is in words, and what runs in code.
    @ViewBuilder private func about(_ text: String) -> some View {
        Group {
            if line.isEvent {
                Text(verbatim: text).font(style.font(.prose)).tracking(0)
                    .foregroundStyle(SoftLook.second.color)
            } else {
                Text(verbatim: text).foregroundStyle(SoftLook.faint.color)
            }
        }
        .lineLimit(line.isOpen ? nil : 1)
    }

    @ViewBuilder private func rest(_ more: ActivityPart.Line.More) -> some View {
        if let result = more.result {
            Text(verbatim: result)
                .font(style.font(.prose)).tracking(0)
                .foregroundStyle(SoftLook.text.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, style.points(4))
        }
        Grid(
            alignment: .leadingFirstTextBaseline, horizontalSpacing: style.points(10),
            verticalSpacing: style.points(3)
        ) {
            ForEach(more.facts) { fact in
                GridRow {
                    Text(fact.label).foregroundStyle(SoftLook.faint.color).fixedSize()
                    Text(verbatim: fact.value).foregroundStyle(SoftLook.text.color)
                }
            }
        }
        .padding(.top, style.points(3))
    }

    // All of it, as a line only shows its start.
    private var tip: String {
        let text = line.text ?? ""
        if line.isEvent { return text }
        return [line.title, text].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // The line of an agent is a button, and the others are only there to read.
    private struct Opens: ViewModifier {
        let line: ActivityPart.Line
        let press: () -> Void

        func body(content: Content) -> some View {
            let element = content.accessibilityElement(children: .combine)
            if line.more != nil {
                element.onTapGesture(perform: press)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityValue(line.isOpen ? "Open" : "Closed")
                    .accessibilityAction(.default, press)
            } else {
                element
            }
        }
    }
}

private struct LineSign: View {
    let sign: ActivityPart.Line.Sign
    let style: PanelStyle

    var body: some View {
        Group {
            switch sign {
            case .state(let sign): ActivitySign(sign: sign, style: style)
            case .newResponse: TileSign(sign: .newResponse, isDismissed: false, style: style)
            case .done:
                drawing([(3, 7.3), (5.7, 10), (11, 4.3)], Look.passed, width: 1.6)
            case .command:
                drawing([(3, 4), (6, 7), (3, 10)], SoftLook.text, line: [(7.5, 10.5), (11, 10.5)])
            }
        }
        .frame(width: style.points(DetailsSize.sign))
        .accessibilityHidden(true)
    }

    // A stroke in a square of 14, and a second one when there is one.
    private func drawing(
        _ points: [(Double, Double)], _ colour: TokenColour,
        line: [(Double, Double)] = [], width: Double = 1.3
    ) -> some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / DetailsSize.sign, y: size.height / DetailsSize.sign)
            for part in [points, line] {
                context.stroke(
                    Path { $0.addLines(part.map { CGPoint(x: $0.0, y: $0.1) }) },
                    with: .color(colour.color), lineWidth: width)
            }
        }
        .frame(height: style.points(DetailsSize.sign))
    }
}

// MARK: - The keyboard

// Where the keyboard is while it's in the list. It's behind the view and draws nothing. The mark of
// a control keeps the arrows and Enter here, and the other single keys still act.
@MainActor
package final class ListFocusView: NSView {
    let state = ListFocus()
    var leave: () -> Void = {}
    private let model: SelectedItemModel
    private let reader: ListReader

    init(model: SelectedItemModel, reader: ListReader) {
        self.model = model
        self.reader = reader
        super.init(frame: .zero)
        identifier = FocusMark.control
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override package var acceptsFirstResponder: Bool { true }
    // E goes here and Tab doesn't, as there can be nothing in the list.
    override package var canBecomeKeyView: Bool { false }
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }
    override package func isAccessibilityElement() -> Bool { false }

    override package func becomeFirstResponder() -> Bool {
        state.hasKeys = true
        state.moves += 1
        return true
    }

    override package func resignFirstResponder() -> Bool {
        state.hasKeys = false
        return true
    }

    override package func keyDown(with event: NSEvent) {
        guard let key = KeyEvent(event, isComposing: false), key.modifiers.isEmpty else {
            return super.keyDown(with: event)
        }
        switch key.key {
        case .named(.arrowUp): step(by: -1)
        case .named(.arrowDown): step(by: 1)
        case .named(.enter): open()
        case .named(.escape): leave()
        default: super.keyDown(with: event)
        }
    }

    // Through the lines as they show.
    private func step(by step: Int) {
        guard let session = reader.session else { return }
        model.pick(reader.shown.step(from: model.picked(in: session), by: step), in: session)
        state.moves += 1
    }

    // Other lines show. The keyboard is on a certain one from the start, so one that comes in above
    // it changes nothing.
    func keepPick(after old: ActivityPart) {
        guard state.hasKeys, let session = reader.session else { return }
        let picked = model.picked(in: session)
        let line = reader.shown.picked(picked, after: old)
        if line != picked { model.pick(line, in: session) }
    }

    // Enter does what a click does.
    private func open() {
        guard let session = reader.session else { return }
        let id = reader.shown.picked(model.picked(in: session))
        guard let line = reader.shown.lines.first(where: { $0.id == id }), line.more != nil
        else { return }
        model.toggle(line.id, in: session)
    }
}

@MainActor
@Observable
final class ListFocus {
    // True while the list has the keyboard.
    var hasKeys = false
    // Goes up with every key that has to bring its line into view. Nothing else scrolls to it.
    var moves = 0
}

struct ListFocusSlot: NSViewRepresentable {
    let view: ListFocusView

    func makeNSView(context: Context) -> ListFocusView { view }
    func updateNSView(_ view: ListFocusView, context: Context) {}
}
