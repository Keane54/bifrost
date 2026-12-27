// What the sheets and the pages over the review window share (docs/behaviour/review-window.md,
// "Submitting"): the frame of a sheet with its head and foot, the two sides of what goes and what
// stays, the facts about a push, and the bar and the columns of a page. The colours and the type
// are the ones of the look (Look), and every size of its own is in SheetLook.
import AppKit
import BifrostLayout
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
enum SheetLook {
    static let style = PanelStyle(metrics: CanvasMetrics(interfaceScale: 100), transparency: 0)

    // A sheet with both sides, and one with a list only. They leave a little of the window around
    // them, so you still see what they're over.
    static let wide = 920.0
    static let narrow = 540.0
    static let margin = 40.0
    // The side that stays here.
    static let stays = 288.0
    static let side = 20.0
    // The list of Apply all, and how high the sheet is with that, whatever is picked.
    static let list = 270.0
    static let listHeight = 580.0
    // The first column of what goes, and of the facts.
    static let kind = 62.0
    static let label = 80.0

    // The page of a fix or a merge: the bar over it, and its text beside the code once both fit.
    static let bar = 40.0
    static let text = 320.0
    static let twoColumns = 860.0
    static let gap = 32.0

    static func font(_ role: Look.Role, _ weight: NSFont.Weight? = nil) -> Font {
        style.font(role, weight: weight)
    }

    // What a sheet can take of a window that's as large as it opens at first.
    static let room = room(in: CGSize(width: 1280, height: 800))
    static func room(in window: CGSize) -> CGSize {
        CGSize(width: window.width - margin, height: window.height - margin)
    }
}

// How much of its window a sheet can take. The window says so each time its size changes, as you
// can make it smaller with a sheet over it.
@MainActor
@Observable
final class SheetRoom {
    private(set) var size = SheetLook.room

    func follow(_ window: CGSize) { size = SheetLook.room(in: window) }
}

extension View {
    // A role of the look with its colour.
    func look(
        _ role: Look.Role, _ colour: TokenColour = SoftLook.text, _ weight: NSFont.Weight? = nil
    ) -> some View {
        font(SheetLook.font(role, weight)).foregroundStyle(colour.color)
    }
}

struct Hairline: View {
    var colour = Look.hairline
    var body: some View { colour.color.frame(height: 1).accessibilityHidden(true) }
}

struct SheetButton: ButtonStyle {
    var main = false
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        LookButtonStyle(style: SheetLook.style, main: main, small: small)
            .makeBody(configuration: configuration)
    }
}

// A word you can click in a line of text.
struct SheetLink: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .look(.name, SoftLook.strong)
            .overlay(alignment: .bottom) { Look.accent.color.opacity(0.6).frame(height: 1) }
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

// MARK: - The sheet

// The frame of every sheet. It's as high as what's in it, up to the window it's over, and then
// what's in it scrolls while the head and the buttons stay.
struct SheetFrame<Subtitle: View, Accessory: View, Content: View, Foot: View>: View {
    let title: String
    let width: Double
    @ViewBuilder let subtitle: Subtitle
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content
    @ViewBuilder let foot: Foot
    // There's none in a picture of a sheet by itself.
    @Environment(SheetRoom.self) private var window: SheetRoom?

    var body: some View {
        let room = window?.size ?? SheetLook.room
        VStack(alignment: .leading, spacing: 0) {
            Look.accent.color.frame(height: 1).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).look(.heading, SoftLook.strong)
                        .accessibilityAddTraits(.isHeader)
                    subtitle.look(.name, SoftLook.second).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                accessory
            }
            .padding(EdgeInsets(top: 16, leading: SheetLook.side, bottom: 13, trailing: 16))
            Hairline()
            content.layoutPriority(-1)
            Hairline()
            HStack(spacing: 8) { foot }
                .look(.name, SoftLook.second)
                .padding(EdgeInsets(top: 13, leading: SheetLook.side, bottom: 14, trailing: 20))
                .background(SoftLook.band.color)
        }
        .look(.name)
        .background(SoftLook.sideBar.color)
        .frame(width: min(width, room.width))
        .frame(maxHeight: room.height)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(.dark)
    }
}

// What goes to GitHub, and beside it what stays here. Each scrolls by itself.
struct SheetSides<Goes: View>: View {
    let account: String
    let stays: [SheetText.Staying]
    // nil when there's no going on with one from here.
    let open: ((SheetText.Staying) -> Void)?
    @ViewBuilder let goes: Goes

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        Image(systemName: "globe").foregroundStyle(SoftLook.second.color)
                            .accessibilityHidden(true)
                        Text(SheetText.goes(as: account)).look(.name, SoftLook.strong, .semibold)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        Text(SheetText.audience).look(.name, SoftLook.second)
                    }
                    .lineLimit(1)
                    .padding(.bottom, 12)
                    goes
                }
                .sheetSide()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        Image(systemName: "lock").accessibilityHidden(true)
                        Text(SheetText.staysHere).font(SheetLook.font(.name, .semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    .foregroundStyle(SoftLook.second.color)
                    .padding(.bottom, 4)
                    if stays.isEmpty {
                        Text(SheetText.nothingPrivate).look(.name, SoftLook.second).padding(.top, 8)
                    }
                    ForEach(stays) { entry in
                        if entry.id != stays.first?.id { Hairline(colour: Look.rowLine) }
                        StayingRow(entry: entry, open: open.map { open in { open(entry) } })
                    }
                }
                .sheetSide()
            }
            .frame(width: SheetLook.stays)
            .background(SoftLook.page.color)
            .overlay(alignment: .leading) { Look.hairline.color.frame(width: 1) }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

extension View {
    fileprivate func sheetSide() -> some View {
        padding(EdgeInsets(top: 14, leading: SheetLook.side, bottom: 18, trailing: SheetLook.side))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StayingRow: View {
    let entry: SheetText.Staying
    let open: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // The place goes under the name when both don't fit.
            Text(title).look(.name, SoftLook.second).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: entry.text).look(.note, SoftLook.second).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(entry.text)
            if entry.box != nil, let open {
                Button("Continue", action: open).buttonStyle(SheetLink())
                    .help("Closes this and opens its box")
            }
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var title: AttributedString {
        var kind = AttributedString(entry.kind.rawValue)
        kind.font = SheetLook.font(.name, .medium)
        kind.foregroundColor = SoftLook.text.color
        return kind + AttributedString(entry.place.map { " \($0)" } ?? "")
    }
}

// MARK: - What goes

struct GoingRow: View {
    let going: SheetText.Going
    // nil when it can't leave the draft from here.
    var drop: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            Hairline(colour: Look.rowLine)
            HStack(alignment: .top, spacing: 10) {
                Text(going.kind.rawValue).look(.name, SoftLook.text, .medium)
                    .frame(width: SheetLook.kind, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    if going.name != nil || going.place != nil {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let name = going.name { Text(name).look(.name) }
                            if let place = going.place { Text(place).look(.name, SoftLook.second) }
                        }
                        .lineLimit(1)
                    }
                    if let text = going.text {
                        Text(written: text).look(.note).lineSpacing(2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let change = going.suggestion { SuggestedChange(change: change) }
                    if let note = going.note { Text(note).look(.second, SoftLook.second) }
                }
                Spacer(minLength: 0)
                if let state = going.state {
                    Text(state.rawValue).look(.name, colour(state))
                } else if let drop {
                    Button(action: drop) {
                        ButtonIcon(icon: .x, size: 13).frame(width: 22, height: 22)
                    }
                    .buttonStyle(IconButtonStyle(style: SheetLook.style, fills: false))
                    .help(removes)
                    .accessibilityLabel(removes)
                }
            }
            .padding(.vertical, 9)
        }
    }

    private var removes: String {
        switch going.part {
        case .tick: "Don\u{2019}t resolve"
        case .fix: "Remove from draft"
        default: "Delete. Command-Z in Files brings it back"
        }
    }

    private func colour(_ state: SheetText.State) -> TokenColour {
        switch state {
        case .sending: SoftLook.second
        case .sent: Look.passed
        case .refused: Look.failed
        case .onlyYou, .notConfirmed: Look.needsYou
        }
    }
}

// The lines a suggestion takes away and the ones it puts there, in the colours of the code.
private struct SuggestedChange: View {
    let change: SheetText.Suggestion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            Text("Suggested change").look(.name, SoftLook.second)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .background(SoftLook.band.color)
            Hairline()
            VStack(alignment: .leading, spacing: 0) {
                lines(change.old, isNew: false)
                lines(change.new, isNew: true)
            }
            .padding(.vertical, 3)
            Hairline()
        }
        .background(SoftLook.page.color)
        .padding(.top, 5)
    }

    private func lines(_ lines: [String], isNew: Bool) -> some View {
        let colours = CodeColours(
            Data(lines.joined(separator: "\n").utf8), path: change.path)
        return ForEach(lines.indices, id: \.self) { index in
            SheetCodeLine(
                kind: isNew ? .added : .removed, number: change.start + index, text: lines[index],
                colours: colours.line(index + 1))
        }
    }
}

// A line of code in a sheet, in the colours of what it does.
struct SheetCodeLine: View {
    let kind: HunkLine.Kind
    let number: Int?
    let text: String
    var colours: [CodeColour] = []
    var numbers = 27.0

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(number.map { "\($0)" } ?? "").look(.second, SoftLook.second)
                .frame(width: numbers, height: SuggestedLine.height, alignment: .trailing)
                .padding(.trailing, 7)
            Text(sign.text).look(.code, sign.colour)
                .frame(width: 18, height: SuggestedLine.height)
                .accessibilityLabel(sign.name)
            SuggestedLine(line: text, colours: colours)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The numbers have a stronger tint than the line.
        .background(alignment: .leading) {
            if kind != .both { sign.colour.color.opacity(0.15).frame(width: numbers + 7) }
        }
        .background(ground)
    }

    private var sign: (text: String, name: String, colour: TokenColour) {
        switch kind {
        case .added: ("+", "Added", Look.added)
        case .removed: ("\u{2212}", "Removed", Look.removed)
        case .both: ("", "", SoftLook.second)
        }
    }

    private var ground: Color {
        switch kind {
        case .added: Look.addedLine.color
        case .removed: Look.removedLine.color
        case .both: .clear
        }
    }
}

// One line of it. A text of AppKit's, as SwiftUI's can't put what wraps further in than its line.
private struct SuggestedLine: NSViewRepresentable {
    static let height = 18.0
    let line: String
    let colours: [CodeColour]

    func makeNSView(context: Context) -> NSTextView {
        // The older text system, as only that one tells how high its text is before it's drawn.
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        if view.textStorage != text { view.textStorage?.setAttributedString(text) }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView view: NSTextView, context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
            let container = view.textContainer, let layout = view.layoutManager
        else { return nil }
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if container.size != size { container.size = size }
        layout.ensureLayout(for: container)
        let height = Double(layout.usedRect(for: container).height)
        return CGSize(width: width, height: max(Self.height, height.rounded(.up)))
    }

    // The characters nobody would see have a sign, as in the code.
    private var text: NSAttributedString {
        let shown = CodeText.visible(line)
        let font = Fonts.look(.code)
        let letter = ("0" as NSString).size(withAttributes: [.font: font]).width
        let style = NSMutableParagraphStyle()
        // Four letters further in than the line itself, unless that leaves too little room.
        let indent = shown.prefix { $0 == " " }.count
        style.headIndent = letter * Double(min(indent, 24) + 4)
        (style.minimumLineHeight, style.maximumLineHeight) = (Self.height, Self.height)
        let all = NSMutableAttributedString(
            string: shown,
            attributes: [
                .font: font, .foregroundColor: SoftLook.text.nsColor, .paragraphStyle: style,
            ])
        for colour in colours where colour.range.upperBound <= all.length {
            all.addAttribute(
                .foregroundColor, value: CodeLook.colour(colour.kind),
                range: NSRange(colour.range))
        }
        return all
    }
}

extension Text {
    // What somebody wrote, with its `code` in the font of the code. A text with a whole block of
    // code in it stays as it was typed.
    @MainActor init(written text: String) {
        guard !text.contains("```") else {
            self.init(verbatim: text)
            return
        }
        var written = InlineText.attributed(text)
        for run in written.runs where run.inlinePresentationIntent == .code {
            written[run.range].inlinePresentationIntent = nil
            written[run.range].font = SheetLook.font(.code)
            written[run.range].backgroundColor = SoftLook.raised.color
        }
        self.init(written)
    }
}

// Why something can't be done, where you'd do it, with what helps.
struct SheetNote<Actions: View>: View {
    let icon: String
    let colour: TokenColour
    let title: String
    var detail: String?
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: icon).foregroundStyle(colour.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).look(.name)
                    if let detail { Text(verbatim: detail).look(.name, SoftLook.second) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 8) { actions }.buttonStyle(SheetButton(small: true))
            }
            .padding(.vertical, 9)
            Hairline()
        }
        .accessibilityElement(children: .contain)
    }
}

// The commit, the branch and the rest of what an answer changes, one under the other.
struct SheetFacts: View {
    struct Fact: Identifiable {
        let label: String
        let value: String
        // A part before the value that wants a look.
        var warning: String?
        var id: String { label }
    }

    let facts: [Fact]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(facts) { fact in
                GridRow {
                    Text(fact.label).look(.name, SoftLook.second)
                        .frame(minWidth: SheetLook.label - 12, alignment: .leading)
                    value(fact).look(.name).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func value(_ fact: Fact) -> Text {
        guard let warning = fact.warning else { return Text(verbatim: fact.value) }
        let marked = Text(warning).foregroundStyle(Look.needsYou.color)
        return Text("\(marked) \(Text(verbatim: fact.value))")
    }
}

// MARK: - A page over the window

// The bar of a page: back to where you were, and what you can do with what's on it.
struct PageBar<Actions: View>: View {
    let back: String
    let close: () -> Void
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 8) {
            Button(action: close) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").accessibilityHidden(true)
                    Text(back)
                }
                .look(.name, SoftLook.text, .semibold)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back (Esc)")
            .accessibilityLabel("Back to \(back)")
            Spacer(minLength: 0)
            actions.buttonStyle(SheetButton())
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(height: SheetLook.bar)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

// What it's about, and the code: beside each other once both fit, and else the code under it. The
// code stays the same view then, so it keeps its place.
struct PageColumns<About: View, Code: View>: View {
    @ViewBuilder let about: About
    @ViewBuilder let code: Code
    @State private var size = CGSize.zero

    private var isWide: Bool { size.width >= SheetLook.twoColumns }

    var body: some View {
        let layout =
            isWide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        layout {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { about }
                    .padding(EdgeInsets(top: 28, leading: 32, bottom: 28, trailing: 20))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: isWide ? SheetLook.text + 52 : nil)
            // Under each other, the code has the larger part.
            .frame(maxHeight: isWide ? .infinity : max(size.height * 0.45, 120))
            .fixedSize(horizontal: false, vertical: !isWide)
            code
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, isWide ? 28 : 0)
                .padding(.leading, isWide ? SheetLook.gap - 20 : 0)
                .padding(.trailing, isWide ? 32 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
    }
}

// A part of the text beside the code, under its own small heading.
struct PagePart<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).look(.name, SoftLook.second, .semibold).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    // Where you type: darker than the page, with an edge.
    func sheetField() -> some View {
        background(SoftLook.field.color)
            .overlay { Rectangle().strokeBorder(Look.controlEdge.color).allowsHitTesting(false) }
    }

    // What somebody else said, with a line down its side.
    func quoted() -> some View {
        padding(.leading, 12)
            .overlay(alignment: .leading) { Look.controlEdge.color.frame(width: 2) }
    }
}
