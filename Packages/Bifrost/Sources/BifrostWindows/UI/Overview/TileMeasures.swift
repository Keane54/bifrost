// The widths of the texts in the tiles, which TileLayout goes by. A text is measured once, in
// layout units, and forgotten when it's in no tile any more.
import AppKit
import BifrostLook

@MainActor
final class TileMeasures {
    private struct Key: Hashable {
        var text: String
        var role: Look.Role
        var weight: NSFont.Weight
    }

    private var known: [Key: TileText] = [:]
    private var used: [Key: TileText] = [:]

    // What's measured inside of it stays known, and the rest goes.
    func measure<Result>(_ all: () -> Result) -> Result {
        used = [:]
        defer { (known, used) = (used, [:]) }
        return all()
    }

    func width(_ text: String, _ weight: NSFont.Weight = .regular) -> Double {
        let text = self.text(text, .name, weight)
        return text.words.reduce(0, +) + Double(max(0, text.words.count - 1)) * text.space
    }

    func text(_ text: String, _ role: Look.Role, _ weight: NSFont.Weight = .regular) -> TileText {
        let key = Key(text: text, role: role, weight: weight)
        let found = used[key] ?? known[key] ?? Self.measured(key)
        used[key] = found
        return found
    }

    // As one line, so a long text takes hardly more time than a short one.
    private static func measured(_ key: Key) -> TileText {
        let look: [NSAttributedString.Key: Any] = [
            .font: Fonts.look(key.role, weight: key.weight), .kern: key.role.tracking,
        ]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: key.text, attributes: look))
        let words = key.text.split(separator: " ").map { word in
            let place = NSRange(word.startIndex..<word.endIndex, in: key.text)
            let start = CTLineGetOffsetForStringIndex(line, place.lowerBound, nil)
            return Double(abs(CTLineGetOffsetForStringIndex(line, place.upperBound, nil) - start))
        }
        let space = (" " as NSString).size(withAttributes: look).width
        return TileText(words: words, space: Double(space))
    }
}
