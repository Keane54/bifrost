// The text of ProseMarkdown as one text you can select and copy (docs/behaviour/review-window.md,
// "What's been written"). It's the Mac's own text view, as that draws tables and any length.
import AppKit
import SwiftUI

// What somebody wrote, as it was meant. Only the look is made here: what's quoted, edited and sent
// is the text itself.
package struct Prose: View {
    let text: String
    var isQuiet = false
    // Only the first few lines of it. isLong says whether there's more.
    var lines: Int?
    var label: String?
    // Higher than this it scrolls in itself.
    var most: Double?
    // For what's on GitHub, where nobody sees the comments of HTML either. In your own words and in
    // the agent's they show, as you'd send them without knowing.
    var hidesHints = false
    // In a panel of the canvas, which can be narrow and has the Interface scale. There a table or a
    // block of code that's too wide scrolls sideways by itself, and the words round it stay.
    var panel: CanvasMetrics?
    @State private var isAll = false

    package init(
        _ text: String, isQuiet: Bool = false, lines: Int? = nil, label: String? = nil,
        most: Double? = nil, hidesHints: Bool = false, panel: CanvasMetrics? = nil
    ) {
        self.text = text
        self.isQuiet = isQuiet
        self.lines = lines
        self.label = label
        self.most = most
        self.hidesHints = hidesHints
        self.panel = panel
    }

    package var body: some View {
        let start = isAll ? nil : ProseMarkdown.start(text)
        VStack(alignment: .leading, spacing: WritingLook.space) {
            let blocks = shown(start ?? text, isStart: start != nil)
            if let most {
                // It scrolls in itself, so all of it is in there.
                ProseText(
                    blocks: ProseMarkdown.unfolded(blocks), isQuiet: isQuiet, label: label,
                    most: most)
            } else {
                ProseParts(blocks: blocks, isQuiet: isQuiet, label: label, panel: panel)
            }
            if start != nil, lines == nil {
                Button("Show all") {
                    let one = ProseMemory.One(text: text, hidesHints: hidesHints, isStart: false)
                    Task {
                        let blocks = await Task.detached { one.read() }.value
                        ProseMemory.keep(blocks, of: one)
                        isAll = true
                    }
                }
                .buttonStyle(QuietLink())
            }
        }
    }

    package static func isLong(_ text: String, lines: Int, hidesHints: Bool = false) -> Bool {
        guard ProseMarkdown.start(text) == nil else { return true }
        let all = ProseMemory.blocks(
            ProseMemory.One(text: text, hidesHints: hidesHints, isStart: false))
        return ProseMarkdown.short(all, lines: lines) != nil
    }

    private func shown(_ text: String, isStart: Bool) -> [ProseBlock] {
        let all = ProseMemory.blocks(
            ProseMemory.One(text: text, hidesHints: hidesHints, isStart: isStart))
        return lines.flatMap { ProseMarkdown.short(all, lines: $0) } ?? all
    }
}

// What has been read, as a card is made anew each time it comes back on the screen.
@MainActor
private enum ProseMemory {
    struct One: Hashable, Sendable {
        let text: String
        let hidesHints: Bool
        let isStart: Bool

        nonisolated func read() -> [ProseBlock] {
            ProseMarkdown.blocks(text, hidesHints: hidesHints, isStart: isStart)
        }
    }

    private static let most = 200
    private static var known: [One: [ProseBlock]] = [:]

    static func blocks(_ one: One) -> [ProseBlock] {
        if let blocks = known[one] { return blocks }
        let blocks = one.read()
        keep(blocks, of: one)
        return blocks
    }

    static func keep(_ blocks: [ProseBlock], of one: One) {
        if known.count >= most { known.removeAll() }
        known[one] = blocks
    }
}

// The blocks with their folds between them. Each fold opens by itself and is a view of its own, so
// the text before one and the text after it are each selected on their own. In a panel that goes
// for a table and a block of code too.
private struct ProseParts: View {
    let blocks: [ProseBlock]
    let isQuiet: Bool
    var label: String?
    var panel: CanvasMetrics?

    private enum Part {
        case text([ProseBlock])
        case fold(ProseBlock)
    }

    var body: some View {
        let parts = parts
        VStack(alignment: .leading, spacing: WritingLook.space) {
            ForEach(parts.indices, id: \.self) { at in
                switch parts[at] {
                case .text(let blocks):
                    ProseText(
                        blocks: blocks, isQuiet: isQuiet, label: label, most: nil, panel: panel)
                case .fold(let fold): ProseFold(fold: fold, isQuiet: isQuiet, panel: panel)
                }
            }
        }
    }

    private var parts: [Part] {
        var (all, text) = ([Part](), [ProseBlock]())
        for block in blocks {
            let isFold = block.kind == .fold
            guard isFold || panel != nil && block.canBeWide else {
                text.append(block)
                continue
            }
            if !text.isEmpty { all.append(.text(text)) }
            text = []
            all.append(isFold ? .fold(block) : .text([block]))
        }
        if !text.isEmpty || all.isEmpty { all.append(.text(text)) }
        return all
    }
}

// What <details> is on GitHub: a line that opens. It always starts closed.
struct ProseFold: View {
    let fold: ProseBlock
    let isQuiet: Bool
    var panel: CanvasMetrics?
    @State var isOpen = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let marker = fold.marker {
                Text(verbatim: marker).foregroundStyle(WritingLook.dim)
            }
            VStack(alignment: .leading, spacing: 0) {
                line
                if isOpen {
                    HairLine()
                    ProseParts(blocks: inside, isQuiet: isQuiet, panel: panel)
                        .padding(EdgeInsets(top: 8, leading: 12, bottom: 9, trailing: 12))
                }
            }
            .overlay { Rectangle().strokeBorder(Look.hairline.color, lineWidth: 1) }
        }
        .font(Font(Fonts.look(.prose, metrics: metrics)))
        .padding(.leading, metrics.points(ProseLetters.indent(fold)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metrics: CanvasMetrics { panel ?? ProseLetters.page }

    // What's further in is moved in from here and not from the edge of the page.
    private var inside: [ProseBlock] { fold.inside.map { Self.from(fold, $0) } }

    private static func from(_ fold: ProseBlock, _ block: ProseBlock) -> ProseBlock {
        var block = block
        block.depth = max(0, block.depth - fold.depth)
        block.quotes = Array(block.quotes.dropFirst(fold.quotes.count))
        block.inside = block.inside.map { from(fold, $0) }
        return block
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                isOpen.toggle()
            } label: {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(WritingLook.dim)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 12)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fold.text)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            // Beside the button, so a link in it still opens.
            Text(words).fontWeight(.medium)
                .foregroundStyle((isQuiet ? Look.second : Look.text).color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(fold.pieces.compactMap(\.link?.absoluteString).joined(separator: "\n"))
                .accessibilityHidden(!fold.pieces.contains { $0.link != nil })
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .contentShape(.rect)
        .onTapGesture { isOpen.toggle() }
    }

    private var words: AttributedString {
        fold.pieces.reduce(into: AttributedString()) { all, piece in
            var own = AttributedString(piece.text)
            if piece.styles.contains(.code) {
                own.font = Font(Fonts.look(.code, metrics: metrics))
                own.backgroundColor = Look.raised.color
            }
            var intent: InlinePresentationIntent = []
            if piece.styles.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if piece.styles.contains(.italic) { intent.insert(.emphasized) }
            if piece.styles.contains(.struck) { intent.insert(.strikethrough) }
            if !intent.isEmpty { own.inlinePresentationIntent = intent }
            if let link = piece.link {
                own.link = link
                own.foregroundColor = Look.accent.color
                own.underlineStyle = .single
            }
            all += own
        }
    }
}

private struct ProseText: NSViewRepresentable {
    let blocks: [ProseBlock]
    let isQuiet: Bool
    let label: String?
    let most: Double?
    var panel: CanvasMetrics?
    @Environment(\.openURL) private var openURL

    func makeNSView(context: Context) -> ProseArea { ProseArea(label: label, most: most) }

    func updateNSView(_ view: ProseArea, context: Context) {
        view.open = { openURL($0) }
        view.show(blocks, isQuiet: isQuiet, panel: panel)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ProseArea, context: Context)
        -> CGSize?
    {
        view.size(in: proposal)
    }
}

// A text that's shown letter for letter, such as what's sent.
package struct ExactText: NSViewRepresentable {
    private let text: String
    private let label: String

    package init(text: String, label: String) {
        self.text = text
        self.label = label
    }

    package func makeNSView(context: Context) -> ProseArea {
        ProseArea(label: label, most: WritingLook.mostText)
    }

    package func updateNSView(_ view: ProseArea, context: Context) {
        view.show(exactly: text, font: WritingLook.codeFont)
    }

    package func sizeThatFits(
        _ proposal: ProposedViewSize, nsView view: ProseArea, context: Context
    ) -> CGSize? {
        view.size(in: proposal)
    }
}

@MainActor
struct ProseLetters {
    // The size everywhere but in a panel.
    static let page = CanvasMetrics(interfaceScale: 100)

    private enum Size {
        static let step = 20.0
        static let quote = 12.0
        static let codePadding = 8.0
        static let cell = NSSize(width: 8, height: 4)
        // About a letter of the prose, to share out the columns without laying each cell out.
        static let letter = 7.2
        static let wideLetter = 8.8
        static let column = 44.0...380.0
        static let word = 150.0
        static let after = 8.0
    }

    // A table and what tells how wide its columns are.
    struct Table {
        let table: NSTextTable
        var cells: [[NSTextTableBlock]]
        var least: [Double]
        var best: [Double]
        // What a cell has round its text.
        let around: Double
        // Under this it scrolls sideways.
        var needs: Double { least.reduce(1, +) }

        @MainActor
        func fit(_ width: Double) {
            let room = max(needs, min(best.reduce(1, +), width)) - 1
            let (small, large) = (least.reduce(0, +), best.reduce(0, +))
            let share = large > small ? (room - small) / (large - small) : 0
            table.setContentWidth(room + 1, type: .absoluteValueType)
            for (at, column) in cells.enumerated() {
                let own = least[at] + (best[at] - least[at]) * share
                for cell in column {
                    cell.setContentWidth(own - around, type: .absoluteValueType)
                }
            }
        }
    }

    let text = NSMutableAttributedString()
    private(set) var tables: [Table] = []
    // The longest line of code, in a panel.
    private(set) var widestCode = 0.0
    private let isQuiet: Bool
    private let panel: CanvasMetrics?
    private var metrics: CanvasMetrics { panel ?? Self.page }
    // Behind code. What's on the canvas is lighter than the page of a window.
    private var ground: TokenColour { panel == nil ? Look.raised : SoftLook.raised }
    // What the paragraphs are in when a table is wider than what you see, so that they aren't.
    private var page: NSTextBlock?
    private var lines: [Int: NSTextBlock] = [:]

    init(
        _ blocks: [ProseBlock], isQuiet: Bool = false, limit: Double? = nil,
        panel: CanvasMetrics? = nil
    ) {
        self.isQuiet = isQuiet
        self.panel = panel
        page = limit.map {
            let page = NSTextBlock()
            page.setContentWidth($0, type: .absoluteValueType)
            return page
        }
        for (at, block) in blocks.enumerated() {
            add(block, next: at + 1 < blocks.count ? blocks[at + 1] : nil)
        }
        // The last line has none below it.
        if text.length > 0 {
            text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1))
        }
    }

    // How far in a fold starts, which is where its text would.
    static func indent(_ block: ProseBlock) -> Double {
        let depth = min(block.depth, ProseMarkdown.maxDepth) - (block.marker == nil ? 0 : 1)
        let quotes = min(block.quotes.count, ProseMarkdown.maxDepth)
        return Double(max(0, depth)) * Size.step + Double(quotes) * Size.quote
    }

    private mutating func add(_ block: ProseBlock, next: ProseBlock?) {
        let around = (page.map { [$0] } ?? []) + quotes(block)
        let indent = points(Double(min(block.depth, ProseMarkdown.maxDepth)) * Size.step)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = WritingLook.leading
        style.baseWritingDirection = Self.direction(block.text)
        style.textBlocks = around
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        let isInList = block.depth > 0 && next?.marker != nil
        let after = next == nil ? 0 : isInList ? 3 : Size.after
        switch block.kind {
        case .text, .raw, .fold:
            var pieces = block.pieces
            if let marker = block.marker {
                style.firstLineHeadIndent = max(0, indent - points(Size.step))
                style.tabStops = [NSTextTab(textAlignment: .natural, location: indent)]
                pieces.insert(ProseBlock.Piece(text: "\(marker)\t"), at: 0)
            }
            paragraphs(pieces, style, after: after, font: font(.prose), colour(block))
        case .heading(let level):
            if text.length > 0 { style.paragraphSpacingBefore = 6 }
            paragraphs(
                mark(block), style, after: min(after, 5),
                font: level < 3 ? font(.heading) : font(.prose, .semibold),
                isQuiet ? Look.second.nsColor : Look.strong.nsColor)
        case .code(let language):
            let box = NSTextBlock()
            box.backgroundColor = ground.nsColor
            box.setWidth(Size.codePadding, type: .absoluteValueType, for: .padding)
            box.setContentWidth(100, type: .percentageValueType)
            style.textBlocks = around + (indent > 0 ? [inset(indent)] : []) + [box]
            (style.headIndent, style.firstLineHeadIndent) = (0, 0)
            // The name of the language looks like a line of the code. That it's a suggestion is
            // something you have to know.
            let name = [block.marker, language == "suggestion" ? language : nil]
                .compactMap { $0 }.joined(separator: " ")
            if !name.isEmpty {
                paragraphs(
                    [ProseBlock.Piece(text: name)], style, after: 2, font: font(.second),
                    Look.second.nsColor)
            }
            var code = block.text
            if code.last?.isNewline == true { code.removeLast() }
            paragraphs(
                [ProseBlock.Piece(text: code)], style, after: 0, font: font(.code),
                colour(block))
            if panel != nil {
                let line = NSAttributedString(string: code, attributes: [.font: font(.code)])
                widestCode = line.size().width.rounded(.up) + indent + 2 * Size.codePadding
            }
        case .rule:
            let line = NSTextBlock()
            line.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            line.setBorderColor(Look.controlEdge.nsColor)
            line.setContentWidth(100, type: .percentageValueType)
            style.textBlocks = around + [line]
            paragraphs(
                [ProseBlock.Piece(text: " ")], style, after: 0,
                font: .systemFont(ofSize: 2), .clear)
        case .table(let sides): table(block, sides)
        }
        guard next != nil else { return }
        switch block.kind {
        case .code, .rule: space(after, around)
        case .table: space(after, [])
        case .text, .raw, .fold, .heading: break
        }
    }

    // What comes after a block of the text would be right against it, whatever its margin is.
    private func space(_ height: Double, _ around: [NSTextBlock]) {
        let style = NSMutableParagraphStyle()
        style.textBlocks = around
        (style.minimumLineHeight, style.maximumLineHeight) = (height, height)
        text.append(
            NSAttributedString(
                string: "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: style]))
    }

    private func inset(_ width: Double) -> NSTextBlock {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(width, type: .absoluteValueType, for: .padding, edge: .minX)
        return block
    }

    // The first letter decides, as macOS would start a Hebrew or Arabic line at the left otherwise.
    private static func direction(_ text: String) -> NSWritingDirection {
        guard let first = text.unicodeScalars.first(where: \.properties.isAlphabetic) else {
            return .natural
        }
        return switch first.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: .rightToLeft
        default: .leftToRight
        }
    }

    private func mark(_ block: ProseBlock) -> [ProseBlock.Piece] {
        (block.marker.map { [ProseBlock.Piece(text: "\($0) ")] } ?? []) + block.pieces
    }

    private func colour(_ block: ProseBlock) -> NSColor {
        isQuiet || !block.quotes.isEmpty ? Look.second.nsColor : Look.text.nsColor
    }

    // The same quote is one block of the text, so its line runs on between two paragraphs.
    private mutating func quotes(_ block: ProseBlock) -> [NSTextBlock] {
        block.quotes.prefix(ProseMarkdown.maxDepth).map { id in
            if let made = lines[id] { return made }
            let quote = NSTextBlock()
            quote.setContentWidth(100, type: .percentageValueType)
            quote.setWidth(2, type: .absoluteValueType, for: .border, edge: .minX)
            quote.setBorderColor(Look.controlEdge.nsColor)
            quote.setWidth(
                points(Size.quote) - 2, type: .absoluteValueType, for: .padding, edge: .minX)
            lines[id] = quote
            return quote
        }
    }

    // MARK: - Tables

    // AppKit stops the app when it draws a table inside of another block of the text. So one in a
    // quote stands beside the quote's line, and only its colour says that it's quoted.
    private mutating func table(_ block: ProseBlock, _ sides: [ProseBlock.Side]) {
        let table = NSTextTable()
        table.numberOfColumns = sides.count
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        var made = Table(
            table: table, cells: Array(repeating: [], count: sides.count),
            least: Array(repeating: Size.column.lowerBound, count: sides.count),
            best: Array(repeating: Size.column.lowerBound, count: sides.count),
            around: 2 * Size.cell.width + 1)
        for (row, cells) in block.rows.enumerated() {
            for (column, pieces) in cells.enumerated() {
                let cell = NSTextTableBlock(
                    table: table, startingRow: row, rowSpan: 1, startingColumn: column,
                    columnSpan: 1)
                cell.setWidth(1, type: .absoluteValueType, for: .border)
                cell.setBorderColor(Look.controlEdge.nsColor)
                for edge in [NSRectEdge.minX, .maxX] {
                    cell.setWidth(
                        Size.cell.width, type: .absoluteValueType, for: .padding, edge: edge)
                }
                for edge in [NSRectEdge.minY, .maxY] {
                    cell.setWidth(
                        Size.cell.height, type: .absoluteValueType, for: .padding, edge: edge)
                }
                let isHeading = row == 0 && block.hasHeading
                if isHeading { cell.backgroundColor = Look.band.nsColor }
                let style = NSMutableParagraphStyle()
                style.lineSpacing = WritingLook.leading
                style.baseWritingDirection = Self.direction(pieces.map(\.text).joined())
                style.textBlocks = [cell]
                style.alignment =
                    switch sides[column] {
                    case .left: .natural
                    case .centre: .center
                    case .right: .right
                    }
                // A cell with nothing in it would be gone at the end of the text.
                paragraphs(
                    pieces.isEmpty ? [ProseBlock.Piece(text: " ")] : pieces, style, after: 0,
                    font: isHeading ? font(.prose, .semibold) : font(.prose), colour(block))
                made.cells[column].append(cell)
                measure(pieces, column, &made)
            }
        }
        tables.append(made)
    }

    private func measure(_ pieces: [ProseBlock.Piece], _ column: Int, _ table: inout Table) {
        let text = pieces.map(\.text).joined()
        let line = text.split(whereSeparator: \.isNewline).map(\.count).max() ?? 0
        let word = text.split { $0.isWhitespace || $0 == "/" || $0 == "-" }.map(\.count).max() ?? 0
        let best = points(Double(line) * Size.letter) + table.around
        table.best[column] = max(table.best[column], min(best, points(Size.column.upperBound)))
        table.least[column] = max(
            table.least[column],
            points(min(Double(word) * Size.wideLetter, Size.word)) + table.around)
        table.best[column] = max(table.best[column], table.least[column])
    }

    // MARK: - Letters

    private func points(_ units: Double) -> Double { metrics.points(units) }

    private func font(_ role: Look.Role, _ weight: NSFont.Weight? = nil) -> NSFont {
        Fonts.look(role, weight: weight, metrics: metrics)
    }

    // A line that ends inside of the pieces is a paragraph of its own, so a copy has plain ends.
    private func paragraphs(
        _ pieces: [ProseBlock.Piece], _ style: NSMutableParagraphStyle, after: Double,
        font: NSFont, _ colour: NSColor
    ) {
        let made = NSMutableAttributedString()
        for piece in pieces {
            made.append(
                NSAttributedString(
                    string: piece.text, attributes: attributes(piece, font: font, colour)))
        }
        made.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        let whole = made.string as NSString
        let first = NSMaxRange(whole.paragraphRange(for: NSRange(location: 0, length: 0)))
        let last = whole.paragraphRange(for: NSRange(location: made.length - 1, length: 0)).location
        func set(_ from: Int, _ to: Int, isFirst: Bool, isLast: Bool) {
            guard from < to, let own = style.mutableCopy() as? NSMutableParagraphStyle else {
                return
            }
            if !isFirst {
                (own.firstLineHeadIndent, own.paragraphSpacingBefore) = (own.headIndent, 0)
            }
            own.paragraphSpacing = isLast ? after : 0
            made.addAttribute(
                .paragraphStyle, value: own, range: NSRange(location: from, length: to - from))
        }
        set(0, first, isFirst: true, isLast: first == made.length)
        set(first, last, isFirst: false, isLast: false)
        set(max(first, last), made.length, isFirst: false, isLast: true)
        text.append(made)
    }

    private func attributes(_ piece: ProseBlock.Piece, font: NSFont, _ colour: NSColor)
        -> [NSAttributedString.Key: Any]
    {
        var font = font
        var all: [NSAttributedString.Key: Any] = [.foregroundColor: colour]
        let isBold = piece.styles.contains(.bold)
        if piece.styles.contains(.code) {
            font = self.font(.code, isBold ? .semibold : nil)
            all[.backgroundColor] = ground.nsColor
        } else if isBold {
            font = .systemFont(ofSize: font.pointSize, weight: .semibold)
        }
        if piece.styles.contains(.italic) {
            let slanted = font.fontDescriptor.withSymbolicTraits(
                font.fontDescriptor.symbolicTraits.union(.italic))
            font = NSFont(descriptor: slanted, size: font.pointSize) ?? font
        }
        if piece.styles.contains(.struck) {
            all[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = piece.link {
            all[.link] = link
            // The words of a link can say anything, so this is where it really goes.
            all[.toolTip] = link.absoluteString
        }
        all[.font] = font
        return all
    }
}

// The preview of a link loads its page, and nothing here loads without a click. Looking up a word
// is still there.
final class ProseWords: NSTextView {
    override func quickLook(with event: NSEvent) {
        guard !isLink(at: convert(event.locationInWindow, from: nil)) else { return }
        super.quickLook(with: event)
    }

    func isLink(at point: NSPoint) -> Bool {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else {
            return false
        }
        let at = layoutManager.characterIndex(
            for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        return at < textStorage.length
            && textStorage.attribute(.link, at: at, effectiveRange: nil) != nil
    }
}

// The text fades into the card where there's more of it below.
final class MoreBelow: NSView {
    static let height = 28.0

    override func draw(_ dirty: NSRect) {
        let card = Look.sideBar.nsColor
        NSGradient(starting: card.withAlphaComponent(0), ending: card)?.draw(in: bounds, angle: 270)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// As high as its text is, up to a height you can give it. A longer one scrolls in itself, and one
// with a table that's too wide scrolls sideways, which in a panel goes for code too.
package final class ProseArea: NSScrollView, NSTextViewDelegate {
    // The older text system, as only that one draws tables and tells how high a text is before
    // it's drawn.
    let text = ProseWords(usingTextLayoutManager: false)
    var open: (URL) -> Void = { _ in }
    private let most: Double?
    private var blocks: [ProseBlock]?
    private var isQuiet = false
    private var panel: CanvasMetrics?
    private var tables: [ProseLetters.Table] = []
    private var widestCode = 0.0
    private var laid: (width: Double, height: Double)?
    // What it came to in each width. A stack asks for several of them each time something around
    // the text changes, and laying it out takes a few milliseconds.
    private var heights: [Double: Double] = [:]
    private var isWide = false
    private let more = MoreBelow()
    // Which way the fingers went first, which holds until they're lifted.
    private var goesSideways: Bool?

    init(label: String?, most: Double? = nil) {
        self.most = most
        super.init(frame: .zero)
        text.isEditable = false
        text.isRichText = false
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = false
        text.isVerticallyResizable = false
        text.isHorizontallyResizable = false
        text.linkTextAttributes = [
            .foregroundColor: Look.accent.nsColor, .cursor: NSCursor.pointingHand,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        text.delegate = self
        if let label { text.setAccessibilityLabel(label) }
        documentView = text
        drawsBackground = false
        hasVerticalScroller = most != nil
        hasHorizontalScroller = true
        autohidesScrollers = true
        // One you always see, as you have to know that there's more before you say yes to it.
        scrollerStyle = most == nil ? .overlay : .legacy
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        if most != nil { addSubview(more) }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { nil }

    func show(_ blocks: [ProseBlock], isQuiet: Bool = false, panel: CanvasMetrics? = nil) {
        guard blocks != self.blocks || isQuiet != self.isQuiet || panel != self.panel else {
            return
        }
        (self.blocks, self.isQuiet, self.panel) = (blocks, isQuiet, panel)
        // Half of a table's top line is above it, so one that's a text of its own needs the room.
        var isTable = false
        if panel != nil, case .table = blocks.first?.kind { isTable = true }
        text.textContainerInset = NSSize(width: 0, height: isTable ? 1 : 0)
        isWide = false
        heights = [:]
        set(letters(blocks))
    }

    private func letters(_ blocks: [ProseBlock], limit: Double? = nil) -> ProseLetters {
        ProseLetters(blocks, isQuiet: isQuiet, limit: limit, panel: panel)
    }

    // A text that has to show letter for letter.
    func show(exactly words: String, font: NSFont) {
        guard text.string != words else { return }
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = WritingLook.leading
        blocks = nil
        tables = []
        widestCode = 0
        isWide = false
        heights = [:]
        laid = nil
        text.textStorage?.setAttributedString(
            NSAttributedString(
                string: words,
                attributes: [
                    .font: font, .foregroundColor: Look.text.nsColor, .paragraphStyle: lines,
                ]))
    }

    private func set(_ letters: ProseLetters) {
        tables = letters.tables
        widestCode = letters.widestCode
        laid = nil
        text.textStorage?.setAttributedString(letters.text)
    }

    // As wide as there's room for. SwiftUI also asks without a width.
    func size(in proposal: ProposedViewSize) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 400
        return CGSize(width: width, height: height(at: width))
    }

    func height(at width: Double) -> Double {
        if let known = heights[width] { return known }
        // It may only have been asked, and then the text goes back to the width it has.
        needsLayout = true
        var height = lay(width)
        if let most, height > most {
            lay(width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
            height = most
        }
        heights[width] = height
        return height
    }

    package override func layout() {
        super.layout()
        lay(contentView.bounds.width)
    }

    @discardableResult
    private func lay(_ width: Double) -> Double {
        if let laid, laid.width == width { return laid.height }
        guard width > 0, let container = text.textContainer, let layout = text.layoutManager else {
            return 0
        }
        let needs = max(widestCode, tables.map(\.needs).max() ?? 0)
        let isWide = needs > width
        // In a panel nothing else is in the same text.
        if panel == nil, let blocks, isWide || self.isWide {
            set(letters(blocks, limit: isWide ? width : nil))
        }
        self.isWide = isWide
        for table in tables { table.fit(width) }
        let whole = max(width, needs)
        container.size = NSSize(width: whole, height: .greatestFiniteMagnitude)
        if !tables.isEmpty {
            layout.invalidateLayout(
                forCharacterRange: NSRange(location: 0, length: text.string.utf16.count),
                actualCharacterRange: nil)
        }
        layout.ensureLayout(for: container)
        let height =
            layout.usedRect(for: container).height.rounded(.up)
            + 2 * text.textContainerInset.height
        text.setFrameSize(NSSize(width: whole, height: height))
        laid = (width, height)
        return height
    }

    package override func tile() {
        super.tile()
        lay(contentView.bounds.width)
    }

    package override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard most != nil else { return }
        let (seen, height) = (contentView.frame, MoreBelow.height)
        more.isHidden = contentView.bounds.maxY >= text.frame.height - 1
        more.frame = NSRect(
            x: seen.minX, y: isFlipped ? seen.maxY - height : seen.minY, width: seen.width,
            height: height)
    }

    package func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        if let link = link as? URL { open(link) }
        return true
    }

    // The wheel is for what's round this, unless there's more of the text that way.
    package override func scrollWheel(with event: NSEvent) {
        let isWheel = event.phase.isEmpty && event.momentumPhase.isEmpty
        if isWheel || !event.phase.isDisjoint(with: [.began, .mayBegin]) { goesSideways = nil }
        let (across, down) = (abs(event.scrollingDeltaX), abs(event.scrollingDeltaY))
        if goesSideways == nil, across > 0 || down > 0 { goesSideways = across > down }
        let isMine =
            goesSideways == true
            ? isWide : text.frame.height > contentView.bounds.height + 0.5 && most != nil
        if isMine {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}
