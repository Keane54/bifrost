// The word diff of a ticket edit, for the open fold of its card (docs/behaviour/reviews.md, "The
// Proposals panel"). Words are compared and white space isn't, so the kept and inserted pieces
// give back the new text exactly, line breaks and all, while a removed piece holds the old words
// that went, with the old spacing between them. A run of letters and digits is one word, and
// every other mark is a word of its own, so "repository," and "repository" still share
// "repository".
import Foundation

package struct TextPiece: Sendable, Equatable {
    package enum Mark: Sendable, Equatable {
        case kept, inserted, removed
    }

    package var text: String
    package var mark: Mark

    package init(_ text: String, _ mark: Mark) {
        self.text = text
        self.mark = mark
    }
}

package enum TextDiff {
    // The most words a side the diff takes, counting only the runs of letters and digits. A
    // longer text gives nil, and the card shows the new text plain, so the table of the diff
    // stays small.
    package static let maxWords = 2_000
    // The most cells of the table for the changed middle of the two texts. Marks don't count as
    // words, so a text full of them (a markdown table, say) could still need a huge table, and
    // that gives nil too.
    package static let maxCells = 4_000_000

    // The new text as kept and inserted pieces, with a removed piece before what replaced it, or
    // nil when either text has more than maxWords words or the table would pass maxCells. White
    // space at the edge of an insertion counts as kept, so the insertion reads as the words that
    // came in.
    package static func pieces(_ old: String, _ new: String) -> [TextPiece]? {
        let before = tokens(old)
        let after = tokens(new)
        guard before.count(where: \.word) <= maxWords, after.count(where: \.word) <= maxWords
        else { return nil }
        let oldWords = before.indices.filter { !before[$0].space }
        let newWords = after.indices.filter { !after[$0].space }
        // Each word as a number, so the table compares numbers rather than strings.
        var numbers: [String: Int] = [:]
        func number(_ word: String) -> Int {
            if let known = numbers[word] { return known }
            numbers[word] = numbers.count
            return numbers.count - 1
        }
        guard
            let pairs = matches(
                oldWords.map { number(before[$0].text) }, newWords.map { number(after[$0].text) })
        else { return nil }
        var pieces: [TextPiece] = []
        var (oldAt, newAt) = (0, 0)
        for (oldWord, newWord) in pairs + [(oldWords.count, newWords.count)] {
            let oldEnd = oldWord < oldWords.count ? oldWords[oldWord] : before.count
            let newEnd = newWord < newWords.count ? newWords[newWord] : after.count
            gap(before[oldAt..<oldEnd], after[newAt..<newEnd], into: &pieces)
            guard newEnd < after.count else { break }
            add(TextPiece(after[newEnd].text, .kept), to: &pieces)
            (oldAt, newAt) = (oldEnd + 1, newEnd + 1)
        }
        return pieces
    }

    // MARK: - The steps

    private struct Token {
        var text: String
        var kind: Kind

        var space: Bool { kind == .space }
        var word: Bool { kind == .word }
    }

    private enum Kind {
        case space, word, mark

        init(_ character: Character) {
            if character.isWhitespace {
                self = .space
            } else if character.isLetter || character.isNumber {
                self = .word
            } else {
                self = .mark
            }
        }
    }

    // The text as runs of white space, runs of letters and digits, and single other marks.
    private static func tokens(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var run = ""
        var kind = Kind.mark
        for character in text {
            let next = Kind(character)
            if !run.isEmpty, next != kind || next == .mark {
                tokens.append(Token(text: run, kind: kind))
                run = ""
            }
            run.append(character)
            kind = next
        }
        if !run.isEmpty { tokens.append(Token(text: run, kind: kind)) }
        return tokens
    }

    // The pairs of the longest common run of words, as (old index, new index) in order, or nil
    // when the table for the changed middle would pass maxCells. The shared start and end go
    // first, so an edit in a long text only needs a small table.
    private static func matches(_ old: [Int], _ new: [Int]) -> [(Int, Int)]? {
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var end = 0
        while end < old.count - start, end < new.count - start,
            old[old.count - 1 - end] == new[new.count - 1 - end]
        {
            end += 1
        }
        let (rows, columns) = (old.count - start - end, new.count - start - end)
        guard rows * columns <= maxCells else { return nil }
        // lengths[i * width + j]: the longest common run of old[start + i...] and
        // new[start + j...] in the middle part.
        let width = columns + 1
        var lengths = [UInt16](repeating: 0, count: (rows + 1) * width)
        for i in stride(from: rows - 1, through: 0, by: -1) {
            for j in stride(from: columns - 1, through: 0, by: -1) {
                lengths[i * width + j] =
                    old[start + i] == new[start + j]
                    ? lengths[(i + 1) * width + j + 1] + 1
                    : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
            }
        }
        var pairs = (0..<start).map { ($0, $0) }
        var (i, j) = (0, 0)
        while i < rows, j < columns {
            if old[start + i] == new[start + j] {
                pairs.append((start + i, start + j))
                (i, j) = (i + 1, j + 1)
            } else if lengths[(i + 1) * width + j] >= lengths[i * width + j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        for k in 0..<end { pairs.append((old.count - end + k, new.count - end + k)) }
        return pairs
    }

    // The pieces between two shared words: the new side's white space before the first new word,
    // the old words that went, the new words that came, then the new side's white space after
    // the last new word.
    private static func gap(
        _ old: ArraySlice<Token>, _ new: ArraySlice<Token>, into pieces: inout [TextPiece]
    ) {
        let first = new.firstIndex { !$0.space }
        let last = new.lastIndex { !$0.space }
        let removed = old.drop { $0.space }.reversed().drop { $0.space }.reversed()
        add(TextPiece(join(new[new.startIndex..<(first ?? new.endIndex)]), .kept), to: &pieces)
        add(TextPiece(join(removed), .removed), to: &pieces)
        guard let first, let last else { return }
        add(TextPiece(join(new[first...last]), .inserted), to: &pieces)
        add(TextPiece(join(new[(last + 1)...]), .kept), to: &pieces)
    }

    private static func join(_ tokens: some Sequence<Token>) -> String {
        tokens.map(\.text).joined()
    }

    // Add the piece, joined to the last one when it has the same mark. An empty piece adds
    // nothing.
    private static func add(_ piece: TextPiece, to pieces: inout [TextPiece]) {
        guard !piece.text.isEmpty else { return }
        if pieces.last?.mark == piece.mark {
            pieces[pieces.count - 1].text += piece.text
        } else {
            pieces.append(piece)
        }
    }
}
