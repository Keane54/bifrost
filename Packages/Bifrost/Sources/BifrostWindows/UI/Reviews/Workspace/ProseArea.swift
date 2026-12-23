// The text of ProseMarkdown as one text you can select and copy (docs/behaviour/review-window.md,
// "What's been written"). It's the Mac's own text view, as that draws tables and any length.
import AppKit
import BifrostLook
import SwiftUI

// What somebody wrote, as it was meant. Only the look is made here: what's quoted, edited and sent
// is the text itself.
struct Prose: View {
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
    @State private var isAll = false

    init(
        _ text: String, isQuiet: Bool = false, lines: Int? = nil, label: String? = nil,
        most: Double? = nil, hidesHints: Bool = false
    ) {
        self.text = text
        self.isQuiet = isQuiet
        self.lines = lines
        self.label = label
        self.most = most
        self.hidesHints = hidesHints
    }

    var body: some View {
        let start = isAll ? nil : ProseMarkdown.start(text)
        VStack(alignment: .leading, spacing: WritingLook.space) {
            ProseText(
                blocks: shown(start ?? text), isQuiet: isQuiet, label: label,
                most: most)
            if start != nil, lines == nil {
                Button("Show all") {
                    let one = ProseMemory.One(text: text, hidesHints: hidesHints)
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

    static func isLong(_ text: String, lines: Int, hidesHints: Bool = false) -> Bool {
        guard ProseMarkdown.start(text) == nil else { return true }
        let all = ProseMemory.blocks(ProseMemory.One(text: text, hidesHints: hidesHints))
        return ProseMarkdown.short(all, lines: lines) != nil
    }

    private func shown(_ text: String) -> [ProseBlock] {
        let all = ProseMemory.blocks(ProseMemory.One(text: text, hidesHints: hidesHints))
        return lines.flatMap { ProseMarkdown.short(all, lines: $0) } ?? all
    }
}

// What has been read, as a card is made anew each time it comes back on the screen.
@MainActor
private enum ProseMemory {
    struct One: Hashable, Sendable {
        let text: String
        let hidesHints: Bool

        nonisolated func read() -> [ProseBlock] {
            ProseMarkdown.blocks(text, hidesHints: hidesHints)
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

private struct ProseText: NSViewRepresentable {
    let blocks: [ProseBlock]
    let isQuiet: Bool
    let label: String?
    let most: Double?
    @Environment(\.openURL) private var openURL

    func makeNSView(context: Context) -> ProseArea { ProseArea(label: label, most: most) }

    func updateNSView(_ view: ProseArea, context: Context) {
        view.open = { openURL($0) }
        view.show(blocks, isQuiet: isQuiet)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ProseArea, context: Context)
        -> CGSize?
    {
        view.size(in: proposal)
    }
}

// A text that's shown letter for letter, such as what's sent.
struct ExactText: NSViewRepresentable {
    let text: String
    let label: String

    func makeNSView(context: Context) -> ProseArea {
        ProseArea(label: label, most: WritingLook.mostText)
    }

    func updateNSView(_ view: ProseArea, context: Context) {
        view.show(exactly: text, font: WritingLook.codeFont)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ProseArea, context: Context)
        -> CGSize?
    {
        view.size(in: proposal)
    }
}

@MainActor
struct ProseLetters {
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
                    cell.setContentWidth(own - 2 * Size.cell.width - 1, type: .absoluteValueType)
                }
            }
        }
    }

    let text = NSMutableAttributedString()
    private(set) var tables: [Table] = []
    private let isQuiet: Bool
    // What the paragraphs are in when a table is wider than what you see, so that they aren't.
    private var page: NSTextBlock?
    private var lines: [Int: NSTextBlock] = [:]

    init(_ blocks: [ProseBlock], isQuiet: Bool = false, limit: Double? = nil) {
        self.isQuiet = isQuiet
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

    private mutating func add(_ block: ProseBlock, next: ProseBlock?) {
        let around = (page.map { [$0] } ?? []) + quotes(block)
        let indent = Double(min(block.depth, ProseMarkdown.maxDepth)) * Size.step
        let style = NSMutableParagraphStyle()
        style.lineSpacing = WritingLook.leading
        style.baseWritingDirection = Self.direction(block.text)
        style.textBlocks = around
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        let isInList = block.depth > 0 && next?.marker != nil
        let after = next == nil ? 0 : isInList ? 3 : Size.after
        switch block.kind {
        case .text, .raw:
            var pieces = block.pieces
            if let marker = block.marker {
                style.firstLineHeadIndent = max(0, indent - Size.step)
                style.tabStops = [NSTextTab(textAlignment: .natural, location: indent)]
                pieces.insert(ProseBlock.Piece(text: "\(marker)\t"), at: 0)
            }
            paragraphs(pieces, style, after: after, font: WritingLook.proseFont, colour(block))
        case .heading(let level):
            if text.length > 0 { style.paragraphSpacingBefore = 6 }
            let font =
                level < 3 ? Fonts.look(.heading) : Fonts.look(.prose, weight: .semibold)
            paragraphs(
                mark(block), style, after: min(after, 5), font: font,
                isQuiet ? Look.second.nsColor : Look.strong.nsColor)
        case .code(let language):
            let box = NSTextBlock()
            box.backgroundColor = Look.raised.nsColor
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
                    [ProseBlock.Piece(text: name)], style, after: 2, font: Fonts.look(.second),
                    Look.second.nsColor)
            }
            var code = block.text
            if code.last?.isNewline == true { code.removeLast() }
            paragraphs(
                [ProseBlock.Piece(text: code)], style, after: 0, font: WritingLook.codeFont,
                colour(block))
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
        case .text, .raw, .heading: break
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
            quote.setWidth(Size.quote - 2, type: .absoluteValueType, for: .padding, edge: .minX)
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
            best: Array(repeating: Size.column.lowerBound, count: sides.count))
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
                if row == 0 { cell.backgroundColor = Look.band.nsColor }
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
                    font: row == 0
                        ? Fonts.look(.prose, weight: .semibold) : WritingLook.proseFont,
                    colour(block))
                made.cells[column].append(cell)
                measure(pieces, column, &made)
            }
        }
        tables.append(made)
    }

    private func measure(_ pieces: [ProseBlock.Piece], _ column: Int, _ table: inout Table) {
        let text = pieces.map(\.text).joined()
        let around = 2 * Size.cell.width + 1
        let line = text.split(whereSeparator: \.isNewline).map(\.count).max() ?? 0
        let word = text.split { $0.isWhitespace || $0 == "/" || $0 == "-" }.map(\.count).max() ?? 0
        let best = Double(line) * Size.letter + around
        table.best[column] = max(table.best[column], min(best, Size.column.upperBound))
        table.least[column] = max(
            table.least[column], min(Double(word) * Size.wideLetter, Size.word) + around)
        table.best[column] = max(table.best[column], table.least[column])
    }

    // MARK: - Letters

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
            font = Fonts.look(.code, weight: isBold ? .semibold : nil)
            all[.backgroundColor] = Look.raised.nsColor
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
// with a table that's too wide scrolls sideways.
final class ProseArea: NSScrollView, NSTextViewDelegate {
    // The older text system, as only that one draws tables and tells how high a text is before
    // it's drawn.
    let text = ProseWords(usingTextLayoutManager: false)
    var open: (URL) -> Void = { _ in }
    private let most: Double?
    private var blocks: [ProseBlock]?
    private var isQuiet = false
    private var tables: [ProseLetters.Table] = []
    private var laid: (width: Double, height: Double)?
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
    required init?(coder: NSCoder) { nil }

    func show(_ blocks: [ProseBlock], isQuiet: Bool = false) {
        guard blocks != self.blocks || isQuiet != self.isQuiet else { return }
        (self.blocks, self.isQuiet) = (blocks, isQuiet)
        isWide = false
        set(ProseLetters(blocks, isQuiet: isQuiet))
    }

    // A text that has to show letter for letter.
    func show(exactly words: String, font: NSFont) {
        guard text.string != words else { return }
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = WritingLook.leading
        blocks = nil
        tables = []
        isWide = false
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
        laid = nil
        text.textStorage?.setAttributedString(letters.text)
    }

    // As wide as there's room for. SwiftUI also asks without a width.
    func size(in proposal: ProposedViewSize) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 400
        return CGSize(width: width, height: height(at: width))
    }

    func height(at width: Double) -> Double {
        let height = lay(width)
        guard let most, height > most else { return height }
        lay(width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
        return most
    }

    @discardableResult
    private func lay(_ width: Double) -> Double {
        if let laid, laid.width == width { return laid.height }
        guard width > 0, let container = text.textContainer, let layout = text.layoutManager else {
            return 0
        }
        let needs = tables.map(\.needs).max() ?? 0
        let isWide = needs > width
        if let blocks, isWide || self.isWide {
            set(ProseLetters(blocks, isQuiet: isQuiet, limit: isWide ? width : nil))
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
        let height = layout.usedRect(for: container).height.rounded(.up)
        text.setFrameSize(NSSize(width: whole, height: height))
        laid = (width, height)
        return height
    }

    override func tile() {
        super.tile()
        lay(contentView.bounds.width)
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard most != nil else { return }
        let (seen, height) = (contentView.frame, MoreBelow.height)
        more.isHidden = contentView.bounds.maxY >= text.frame.height - 1
        more.frame = NSRect(
            x: seen.minX, y: isFlipped ? seen.maxY - height : seen.minY, width: seen.width,
            height: height)
    }

    func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        if let link = link as? URL { open(link) }
        return true
    }

    // The wheel is for what's round this, unless there's more of the text that way.
    override func scrollWheel(with event: NSEvent) {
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
