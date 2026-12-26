// The text of a line, cut to the width it's shown in and ready to draw. How many rows a line takes
// is asked for far more often than its drawing, and both come from the same cut (CodeText.cut), so
// a row's height always fits what's in it.
import AppKit
import BifrostFoundation
import BifrostReviews
import CoreText

@MainActor
struct CodeText {
    // A longer line goes on in pieces of this many UTF-16 units, each in a row of its own. A view
    // as high as a whole minified file couldn't be drawn, and macOS takes a third of a second to
    // lay out one line with a million characters.
    nonisolated static let piece = 4000

    let look: CodeLook
    // How wide the code of one side is.
    let width: Double
    let attributes: [NSAttributedString.Key: Any]

    // How many characters fit, all of them being equally wide.
    var fits: Int { Int((width + 0.01) / look.character) }

    init(look: CodeLook, width: Double) {
        self.look = look
        self.width = width
        let paragraph = NSMutableParagraphStyle()
        // Code reads from the left, also when a line begins with a word that doesn't.
        paragraph.baseWritingDirection = .leftToRight
        paragraph.alignment = .left
        paragraph.tabStops = []
        paragraph.defaultTabInterval = Double(look.tab) * look.character
        attributes = [
            .font: look.font, .foregroundColor: CodeLook.text, .paragraphStyle: paragraph,
        ]
    }

    // How wide a line is that isn't cut, in points.
    func natural(_ text: String) -> Double {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: attributes))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    // How many characters further in the rows after the first one start: a bit more than the line
    // itself does. A narrow side keeps most of its width for the text.
    func hang(_ text: String) -> Int {
        var columns = 0
        for letter in text.utf8 {
            if letter == UInt8(ascii: "\t") {
                columns += look.tab - columns % look.tab
            } else if letter == UInt8(ascii: " ") {
                columns += 1
            } else {
                break
            }
            if columns >= look.mostHang { break }
        }
        return max(0, min(columns + look.hang, look.mostHang, fits / 3))
    }

    // Where each row of a text starts, in UTF-16 units. The first is always 0. A row ends after a
    // space where there is one, and otherwise in the middle of the word, as a path or a hash may be
    // longer than a row. isPlain: ASCII only, which is counted and doesn't need to be measured.
    func cut(_ text: String, isPlain: Bool) -> [Int] {
        let hang = hang(text)
        if isPlain {
            var text = text
            return text.withUTF8 { Self.cut($0, fits: max(1, fits), tab: look.tab, hang: hang) }
        }
        let whole = NSAttributedString(string: text, attributes: attributes)
        let setter = CTTypesetterCreateWithAttributedString(whole)
        var (starts, at) = ([0], 0)
        while true {
            let width = at == 0 ? width : width - Double(hang) * look.character
            at += max(1, CTTypesetterSuggestLineBreak(setter, at, width))
            guard at < whole.length else { return starts }
            starts.append(at)
        }
    }

    nonisolated static func cut(
        _ text: UnsafeBufferPointer<UInt8>, fits: Int, tab: Int, hang: Int = 0
    ) -> [Int] {
        var starts = [0]
        // The row's first letter, as a cut inside its indentation would leave an empty row.
        var hasLetter = false
        var (columns, lastSpace) = (0, -1)
        var at = 0
        while at < text.count {
            let isTab = text[at] == UInt8(ascii: "\t")
            let isSpace = isTab || text[at] == UInt8(ascii: " ")
            columns += isTab ? tab - columns % tab : 1
            // Spaces that don't fit any more hang over the edge, where nobody misses them.
            let fits = starts.count == 1 ? fits : fits - hang
            if columns > fits, !isSpace, at > starts[starts.count - 1] {
                let start = lastSpace >= 0 ? lastSpace + 1 : at
                starts.append(start)
                (at, columns, lastSpace, hasLetter) = (start, 0, -1, false)
                continue
            }
            if !isSpace {
                hasLetter = true
            } else if hasLetter {
                lastSpace = at
            }
            at += 1
        }
        return starts
    }

    // A line as it's drawn: a character that would start a new line inside it, a control character,
    // one that turns the reading direction round and one that shows as nothing have a sign in their
    // place, as each can make code read as something it isn't. A sign is as long as what it stands
    // for, so every place in the line stays where it is.
    nonisolated static func visible(_ text: String) -> String {
        func sign(_ letter: Unicode.Scalar, after last: Unicode.Scalar?) -> String? {
            switch letter.value {
            case 0x09: nil
            case 0..<0x20: Unicode.Scalar(0x2400 + letter.value).map { String($0) }
            case 0x7F: "\u{2421}"
            case 0x85, 0x2028, 0x2029: "\u{2424}"
            case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: "\u{21C4}"
            // Emoji and some scripts need the joiners, but nothing does after a Latin letter, a
            // digit or a sign of code.
            case 0x200C, 0x200D: (last?.value ?? 0) < 0x250 ? "\u{FFFD}" : nil
            default:
                isUnsafeInText(letter)
                    ? String(repeating: "\u{FFFD}", count: UTF16.width(letter)) : nil
            }
        }
        var (shown, last, isChanged) = (String.UnicodeScalarView(), Unicode.Scalar?.none, false)
        for letter in text.unicodeScalars {
            if let sign = sign(letter, after: last) {
                shown.append(contentsOf: sign.unicodeScalars)
                isChanged = true
            } else {
                shown.append(letter)
            }
            last = letter
        }
        return isChanged ? String(shown) : text
    }

    // What stands behind a line, in Git's own words where it has some.
    nonisolated static func note(_ end: LineEnd) -> String {
        switch end {
        case .missing: "  No newline at end of file"
        case .crlf: "  CRLF"
        case .lf: "  LF"
        }
    }

    // The pieces of a long line. They never cut a character in two.
    nonisolated static func pieces(_ text: String) -> [NSRange] {
        let text = text as NSString
        var (pieces, at) = ([NSRange](), 0)
        while text.length - at > piece {
            let whole = text.rangeOfComposedCharacterSequence(at: at + piece)
            let end = whole.location > at ? whole.location : NSMaxRange(whole)
            pieces.append(NSRange(location: at, length: end - at))
            at = end
        }
        return pieces + [NSRange(location: at, length: text.length - at)]
    }
}

// A line, or a piece of one, as it's drawn.
@MainActor
final class DrawnText {
    struct Row {
        let line: CTLine
        let text: String
        // Where it is in the line, in UTF-16 units.
        let range: NSRange
        // How far in it starts.
        let inset: Double
    }

    // The colours of a row: its own, with the comments lighter for a stronger tint behind them, or
    // the one that can be read on every mark.
    enum Tone: Hashable {
        case own, light, marked
    }

    let rows: [Row]
    // Where the piece ends in its line. What's drawn after it is a note and no part of the text.
    let end: Int
    private let start: Int
    private let attributes: [NSAttributedString.Key: Any]
    private var toned: [Tone: [Int: CTLine]] = [:]

    // start: where the piece starts in its line. colours: of the whole line. They change nothing
    // about where a character is.
    init(
        _ text: String, note: String = "", start: Int = 0, isPlain: Bool,
        colours: [CodeColour] = [], in code: CodeText
    ) {
        let starts = code.cut(text + note, isPlain: isPlain)
        let whole = NSMutableAttributedString(string: text, attributes: code.attributes)
        self.start = start
        attributes = code.attributes
        end = start + whole.length
        for colour in colours {
            let part = colour.range.clamped(to: start..<end)
            guard !part.isEmpty else { continue }
            whole.addAttribute(
                .foregroundColor, value: CodeLook.colour(colour.kind),
                range: NSRange(location: part.lowerBound - start, length: part.count))
        }
        if !note.isEmpty {
            whole.append(NSAttributedString(string: note, attributes: code.attributes))
            whole.addAttribute(
                .foregroundColor, value: CodeLook.note,
                range: NSRange(location: end - start, length: whole.length - (end - start)))
        }
        let hang = starts.count > 1 ? Double(code.hang(text + note)) * code.look.character : 0
        rows = starts.indices.map { index in
            let end = index + 1 < starts.count ? starts[index + 1] : whole.length
            let own = NSRange(location: starts[index], length: end - starts[index])
            // Each row is a line of its own, so its tabs count from its own beginning.
            let row = whole.attributedSubstring(from: own)
            return Row(
                line: CTLineCreateWithAttributedString(row), text: row.string,
                range: NSRange(location: start + own.location, length: own.length),
                inset: index == 0 ? 0 : hang)
        }
    }

    func line(_ index: Int, _ tone: Tone) -> CTLine {
        let own = rows[index].line
        if tone == .own { return own }
        if let made = toned[tone]?[index] { return made }
        let text = NSMutableAttributedString(string: rows[index].text, attributes: attributes)
        if tone == .marked {
            text.addAttribute(
                .foregroundColor, value: CodeLook.marked,
                range: NSRange(location: 0, length: text.length))
        } else {
            for run in CTLineGetGlyphRuns(own) as? [CTRun] ?? [] {
                let all = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any]
                guard let colour = all?[.foregroundColor] as? NSColor else { continue }
                let range = CTRunGetStringRange(run)
                text.addAttribute(
                    .foregroundColor,
                    value: colour == CodeLook.comment ? CodeLook.lightComment : colour,
                    range: NSRange(location: range.location, length: range.length))
            }
        }
        let line = CTLineCreateWithAttributedString(text)
        toned[tone, default: [:]][index] = line
        return line
    }

    // The last row that has some of the text, and not only a note.
    var lastRow: Int { row(of: end) }

    // The row a place in the line is on. isLate: at the end of the row before, for a place where
    // one row ends and the next one starts.
    func row(of at: Int, isLate: Bool = false) -> Int {
        let row = rows.lastIndex { $0.range.location <= at } ?? 0
        return isLate && row > 0 && rows[row].range.location == at ? row - 1 : row
    }

    // How far from the left a place in the line is.
    func x(of at: Int, row: Int) -> Double {
        let row = rows[row]
        return row.inset
            + Double(CTLineGetOffsetForStringIndex(row.line, at - row.range.location, nil))
    }

    // The nearest place in the text, never in the middle of a character.
    func place(at x: Double, row index: Int) -> Int {
        let index = min(index, lastRow)
        let row = rows[index]
        let found = CTLineGetStringIndexForPosition(row.line, CGPoint(x: x - row.inset, y: 0))
        var at = found == kCFNotFound ? 0 : found
        // The end of a row is where the next one starts, and a click isn't meant for that.
        if index < lastRow, at >= row.range.length { at = max(0, row.range.length - 1) }
        guard at < row.range.length else { return min(end, NSMaxRange(row.range)) }
        let text = row.text as NSString
        return min(end, row.range.location + text.rangeOfComposedCharacterSequence(at: at).location)
    }

    // Where a part of the line is on one row, from the left. Text that's read from the right can
    // make it more than one stretch.
    func stretches(_ part: Range<Int>, row index: Int) -> [ClosedRange<Double>] {
        let row = rows[index]
        // What stands behind the line is no part of it.
        let part = part.clamped(to: start..<max(start, end))
        guard let cut = NSIntersectionRange(NSRange(part), row.range).nonEmpty else { return [] }
        let within = NSRange(location: cut.location - row.range.location, length: cut.length)
        var stretches: [ClosedRange<Double>] = []
        for run in CTLineGetGlyphRuns(row.line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var letters = [CFIndex](repeating: 0, count: count)
            var places = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetStringIndices(run, CFRange(), &letters)
            CTRunGetPositions(run, CFRange(), &places)
            CTRunGetAdvances(run, CFRange(), &advances)
            let edges = (0..<count).filter { NSLocationInRange(letters[$0], within) }.map {
                (
                    left: row.inset + places[$0].x,
                    right: row.inset + places[$0].x + advances[$0].width
                )
            }
            guard let left = edges.map(\.left).min(), let right = edges.map(\.right).max(),
                right > left
            else { continue }
            if let last = stretches.last, abs(last.upperBound - left) < 0.5 {
                stretches[stretches.count - 1] = last.lowerBound...right
            } else {
                stretches.append(left...right)
            }
        }
        return stretches
    }
}

extension NSRange {
    fileprivate var nonEmpty: NSRange? { length > 0 ? self : nil }
}
