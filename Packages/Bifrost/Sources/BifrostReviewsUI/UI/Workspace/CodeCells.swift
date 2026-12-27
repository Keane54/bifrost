// The views of the code: one for each row of lines, drawn by hand, and SwiftUI for everything else.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

// A row of code. It draws what its owner says it is, and is used again for another one.
final class CodeCell: NSView {
    struct Side: Equatable {
        let side: DiffSide
        let range: Range<Double>
        // nil: this side has nothing in the row.
        let text: DrawnText?
        let changed: [Range<Int>]
        var found: [Range<Int>] = []
        // The one of those you're at.
        var foundNow: Range<Int>?
        var selected: Range<Int>?
        // The selection has the line's end as well, and goes on in the next line.
        var goesOn = false
        // The caret is on this line, on this side.
        var isCurrent = false
        // You're writing about it.
        var isPicked = false
        // Something's said about it.
        var marked: LineMark?
        // The line that goes down to the card of that, also beside a line in between.
        var stripe: LineMark?

        static func == (one: Side, other: Side) -> Bool {
            one.side == other.side && one.range == other.range && one.text === other.text
                && one.changed == other.changed && one.found == other.found
                && one.foundNow == other.foundNow && one.selected == other.selected
                && one.goesOn == other.goesOn && one.isCurrent == other.isCurrent
                && one.isPicked == other.isPicked && one.marked == other.marked
                && one.stripe == other.stripe
        }
    }

    struct Shows: Equatable {
        let row: CodeRow
        let look: CodeLook
        let sides: [Side]
        // The code has the keyboard.
        var isActive = false
        // The file ends here.
        var isEnd = false

        static func == (one: Shows, other: Shows) -> Bool {
            one.row == other.row && one.look.size == other.look.size
                && one.look.gutter == other.look.gutter && one.sides == other.sides
                && one.isActive == other.isActive && one.isEnd == other.isEnd
        }
    }

    // Holding an arrow key asks this of every row there is, and only two have changed.
    var shows: Shows? { didSet { if shows != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // Everything about the pointer is the whole view's business, as a drag crosses rows.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirty: NSRect) {
        // What's to be drawn can be more than this view, and the rest is another row's.
        let dirty = dirty.intersection(bounds)
        CodeLook.background.setFill()
        dirty.fill()
        guard let shows, let context = NSGraphicsContext.current?.cgContext else { return }
        for side in shows.sides { draw(side, shows, dirty, context) }
        if shows.sides.count == 2 {
            fill(
                NSRect(
                    x: shows.sides[1].range.lowerBound, y: 0, width: 1, height: bounds.height),
                CodeLook.hairline)
        }
        if shows.isEnd {
            fill(
                NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1),
                CodeLook.hairline)
        }
    }

    // Side by side, where the other side has a line and this one doesn't.
    private func hatch(_ rect: NSRect, _ context: CGContext) {
        context.saveGState()
        context.clip(to: rect)
        context.setStrokeColor(CodeLook.hairline.cgColor)
        context.setLineWidth(1)
        // The lines go on from one row to the next, as the step is a part of every row's height.
        let step = shows.map { $0.look.row / (($0.look.row / 8).rounded()) } ?? 8
        for x in stride(from: rect.minX - rect.height, to: rect.maxX, by: step) {
            context.move(to: CGPoint(x: x, y: rect.maxY))
            context.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
        }
        context.strokePath()
        context.restoreGState()
    }

    private func draw(_ side: Side, _ shows: Shows, _ dirty: NSRect, _ context: CGContext) {
        let (row, look, left) = (shows.row, shows.look, side.range.lowerBound)
        let whole = NSRect(
            x: left, y: 0, width: side.range.upperBound - left, height: bounds.height)
        defer {
            if let stripe = side.stripe {
                fill(
                    NSRect(
                        x: left + look.column, y: 0, width: Look.stripe, height: bounds.height),
                    CodeLook.stripe(stripe))
            }
        }
        // Unified shows an old line in the column of both.
        let own: DiffSide = shows.sides.count == 1 && row.new == 0 ? .left : side.side
        guard row.line(own) != nil else {
            hatch(whole, context)
            return
        }
        if row.isChanged { fill(whole, own == .left ? CodeLook.removed : CodeLook.added) }
        // The lines you're writing about are one block of colour.
        if !side.isPicked {
            let numbers = whole.divided(atDistance: look.column, from: .minXEdge).slice
            if let mark = side.marked {
                // In place of the green or the red, and not over it.
                fill(numbers, CodeLook.background)
                fill(numbers, CodeLook.behindNumber(mark))
            } else if row.isChanged {
                fill(numbers, own == .left ? CodeLook.removedNumber : CodeLook.addedNumber)
            }
        }
        if side.isPicked {
            fill(whole, CodeLook.picked)
            fill(
                whole.divided(atDistance: CodeLook.stripe, from: .minXEdge).slice,
                CodeLook.pickedStripe)
        } else if side.isCurrent {
            fill(whole, CodeLook.current)
        }
        // Only the first piece of a long line says which one it is.
        if row.number == 0 {
            let numbers =
                shows.sides.count == 1 ? [row.line(.left), row.line(.right)] : [row.line(own)]
            for (number, right) in zip(numbers, look.numbers) {
                guard let number else { continue }
                let text = String(number)
                let quiet =
                    row.isChanged || side.isPicked ? CodeLook.changedNumber : CodeLook.number
                let width = Double(text.count) * look.character * (look.size - 1) / look.size
                write(
                    text, at: left + right - width, look, look.numberFont,
                    side.isPicked ? quiet : side.marked.map(CodeLook.number) ?? quiet)
            }
            if row.isChanged {
                let isOld = own == .left
                write(
                    isOld ? "\u{2212}" : "+", at: left + look.sign, look, look.font,
                    isOld ? CodeLook.removedSign : CodeLook.addedSign)
            }
        }
        guard let text = side.text else { return }
        let code = left + look.gutter
        let word = own == .left ? CodeLook.removedWord : CodeLook.addedWord
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in text.rows.enumerated() {
            let top = Double(index) * look.row
            guard top < dirty.maxY, top + look.row > dirty.minY else { continue }
            func rects(_ parts: [Range<Int>]) -> [NSRect] {
                parts.flatMap { text.stretches($0, row: index) }.map { stretch in
                    NSRect(
                        x: code + stretch.lowerBound, y: top,
                        width: stretch.upperBound - stretch.lowerBound, height: look.row)
                }
            }
            func mark(_ parts: [Range<Int>], _ colour: NSColor) -> [NSRect] {
                let found = rects(parts)
                for rect in found { fill(rect, colour) }
                return found
            }
            let words = mark(side.changed, word)
            var marked = mark(side.found, CodeLook.found)
            let selected = shows.isActive ? CodeLook.selected : CodeLook.selectedAside
            // The lines you're writing or asking about were selected for that, and one colour says
            // it. A part of such a line that you select shows while the code has the keyboard.
            let isAll =
                side.selected.map { $0.lowerBound == 0 && $0.upperBound >= text.end } == true
                || text.end == 0
            let showsSelection = !side.isPicked || shows.isActive && !isAll
            var chosen = showsSelection ? rects([side.selected].compactMap { $0 }) : []
            marked += chosen
            // Up to the edge where it goes on in the next row.
            let ending = NSMaxRange(line.range)
            let goesOn =
                index == text.lastRow
                ? side.goesOn
                : side.selected.map { $0.lowerBound < ending && $0.upperBound > ending } == true
            if showsSelection, goesOn {
                let end = code + max(0, text.x(of: min(ending, text.end), row: index) - 1)
                chosen.append(
                    NSRect(
                        x: end, y: top, width: max(0, side.range.upperBound - end),
                        height: look.row))
            }
            // All at once, as two of them on top of each other would show a line in between.
            selected.setFill()
            context.addRects(chosen)
            context.fillPath()
            // It's over a selection, as find is what you're looking at then.
            marked += mark([side.foundNow].compactMap { $0 }, CodeLook.foundNow)
            func write(_ tone: DrawnText.Tone) {
                context.textPosition = CGPoint(x: code + line.inset, y: top + look.baseline)
                CTLineDraw(text.line(index, tone), context)
            }
            func write(_ tone: DrawnText.Tone, in rects: [NSRect], except others: [NSRect] = []) {
                guard !rects.isEmpty else { return }
                context.saveGState()
                context.clip(to: rects)
                for rect in others {
                    context.addRects([whole, rect])
                    context.clip(using: .evenOdd)
                }
                write(tone)
                context.restoreGState()
            }
            // The colours of the code can't all be read on what's marked, nor the comments on the
            // words that differ.
            let own: DrawnText.Tone = side.isPicked ? .light : .own
            if marked.isEmpty, words.isEmpty {
                write(own)
                continue
            }
            write(own, in: [whole], except: words + marked)
            write(side.isPicked ? .marked : .light, in: words, except: marked)
            write(.marked, in: marked)
        }
    }

    private func fill(_ rect: NSRect, _ colour: NSColor) {
        colour.setFill()
        rect.fill(using: .sourceOver)
    }

    private func write(
        _ text: String, at x: Double, _ look: CodeLook, _ font: NSFont, _ colour: NSColor
    ) {
        // A string is drawn from the top of its line, and the code from its baseline.
        (text as NSString).draw(
            at: NSPoint(x: x, y: look.baseline - font.ascender),
            withAttributes: [.font: font, .foregroundColor: colour])
    }

    // What a line says, for whoever has it read out.
    override func isAccessibilityElement() -> Bool { shows != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? {
        shows?.sides.compactMap { side in
            side.text?.rows.map(\.text).joined()
        }.joined(separator: "\n")
    }
}

// A row with a SwiftUI view in it. It says when its height may have changed, as a box does while
// somebody types.
final class HostedRow: NSHostingView<AnyView> {
    var onResize: (() -> Void)?
    // Where it was when it was last made to fit.
    var spot: CardSpot?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onResize?()
    }
}

// Lines that are left out. A click shows them. There are many of these on a screen, and a SwiftUI
// view for each makes a fast scroll stutter.
final class GapRow: NSButton {
    var open: () -> Void = {}
    private var look: CodeLook?
    private var heading = ""
    // What's above it has no line of its own.
    private var hasTop = false
    private var isHovered = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(press)
        clipsToBounds = true
        addHoverArea(.activeInKeyWindow)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // heading: where the lines below it are, in Git's words.
    func show(_ count: Int, _ look: CodeLook, heading: String?, hasTop: Bool) {
        self.look = look
        self.heading = heading.map(CodeText.visible) ?? ""
        self.hasTop = hasTop
        let text = count == 1 ? "Expand 1 line" : "Expand \(count) lines"
        if title != text { title = text }
        needsDisplay = true
    }

    // The space bar and the letters are for the code and the window.
    override var acceptsFirstResponder: Bool { false }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirty: NSRect) {
        guard let look else { return }
        if isHovered {
            CodeLook.hover.setFill()
            bounds.fill(using: .sourceOver)
        }
        CodeLook.gapEdge.setFill()
        for y in (hasTop ? [0] : []) + [bounds.height - 1] {
            NSRect(x: 0, y: y, width: bounds.width, height: 1).fill(using: .sourceOver)
        }
        let colour = isHovered ? CodeLook.text : CodeLook.number
        if let arrows = Self.arrows(look.size, colour) {
            let size = arrows.size
            arrows.draw(
                in: NSRect(
                    x: look.column - 8 - size.width, y: (bounds.height - size.height) / 2,
                    width: size.width, height: size.height))
        }
        let text = NSAttributedString(
            string: title, attributes: [.font: look.font, .foregroundColor: colour])
        let size = text.size()
        let y = (bounds.height - size.height) / 2
        text.draw(at: NSPoint(x: look.gutter, y: y))
        let left = look.gutter + size.width + 2 * look.character
        guard !heading.isEmpty, left < bounds.width - look.margin else { return }
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byTruncatingTail
        NSAttributedString(
            string: heading,
            attributes: [
                .font: look.font, .foregroundColor: CodeLook.note, .paragraphStyle: line,
            ]
        ).draw(
            in: NSRect(x: left, y: y, width: bounds.width - look.margin - left, height: size.height)
        )
    }

    private static func arrows(_ size: Double, _ colour: NSColor) -> NSImage? {
        NSImage(
            systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(
                .init(pointSize: size - 2, weight: .medium)
                    .applying(.init(paletteColors: [colour])))
    }

    @objc private func press() { open() }
}

// The grey line that stands where there's no code.
struct DiffNote: View {
    let text: String

    // A text file only gets one when none of its lines changed.
    static func text(_ diff: FileDiff) -> String {
        switch diff.kind {
        case .text:
            diff.lineCount(.left) + diff.lineCount(.right) == 0
                ? "This file is empty." : "No lines changed."
        case .binary: "Binary file"
        case .submodule: "Submodule"
        case .lfs(let size): "Stored with Git LFS \u{00b7} \(bytes(size))"
        case .tooLarge(let size): "Too large to display \u{00b7} \(bytes(size))"
        }
    }

    private static func bytes(_ size: Int) -> String { size.formatted(.byteCount(style: .file)) }

    var body: some View {
        Text(text)
            .font(WritingLook.name)
            .foregroundStyle(SoftLook.second.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// Where a card stands among the lines. Its row goes from edge to edge, and the card starts at the
// column of the code. Cards under the same line are one strip. Everything but the code has a line
// below it, so there's one above only where the code or another card is.
struct CardSpot: Equatable {
    var column = 0.0
    // Where the line beside its lines comes down, when that's on the new side of side by side.
    var stripe: Double?
    var hasTop = true
    var hasBottom = true
}

extension EnvironmentValues {
    @Entry var cardSpot = CardSpot()
}
