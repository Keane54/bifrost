import BifrostFoundation
import Foundation

// What the writer gave back. A shape that isn't right fails the run. What a sentence says is
// SentenceCheck's work.
package struct WriterAnswer: Sendable, Equatable {
    package static let version = 1
    static let maxSentences = 80

    // The sentences of each area, with the IDs of the pieces in place of the short names.
    package var sentences: [String: [DraftSentence]] = [:]
    // The area that the writer chose for a piece that had none.
    package var placed: [String: String] = [:]

    // The answer for whole drafts, or for one part, which only has that area and heading.
    package init?(_ text: String, input: WriterInput) {
        guard let fields = Self.object(text), let list = fields["areas"]?.array else { return nil }
        var areas = input.areas.map(\.id)
        var headings = Array(input.headings.indices)
        if case .part(let area, let heading, _) = input.task {
            areas = [area]
            headings = [heading]
        }
        var number = 0
        for item in list {
            guard let area = item.object, let id = area["id"]?.string, areas.contains(id),
                sentences[id] == nil, let sections = area["sections"]?.array
            else { return nil }
            var found: [Int: [DraftSentence]] = [:]
            for item in sections {
                guard let section = item.object, let heading = section["heading"]?.wholeNumber,
                    headings.contains(heading), found[heading] == nil,
                    let form = section["form"]?.string, form == "text" || form == "list",
                    let texts = section["sentences"]?.array
                else { return nil }
                var own: [DraftSentence] = []
                for item in texts {
                    guard let sentence = item.object, let text = sentence["text"]?.string,
                        let work = Self.work(sentence["work"], input)
                    else { return nil }
                    number += 1
                    guard number <= Self.maxSentences else { return nil }
                    own.append(
                        DraftSentence(
                            id: "s\(number)", heading: heading, isItem: form == "list",
                            text: Self.tidy(text), work: work))
                }
                found[heading] = own.filter { !$0.text.isEmpty }
            }
            guard found.count == headings.count else { return nil }
            sentences[id] = headings.flatMap { found[$0] ?? [] }
        }
        guard sentences.count == areas.count else { return nil }
        for (name, area) in fields["placed"]?.object ?? [:] {
            guard let piece = Self.piece(name, input), piece.area == nil, let id = area.string,
                areas.contains(id)
            else { continue }
            placed[piece.id] = id
        }
    }

    // The new wording of each sentence that had to be put right, by its ID. It can name fewer
    // pieces than before and never others.
    package static func fixes(_ text: String, input: WriterInput) -> [String: DraftSentence]? {
        guard case .fix(let fixes) = input.task, let fields = object(text),
            let list = fields["sentences"]?.array
        else { return nil }
        var found: [String: DraftSentence] = [:]
        for item in list {
            guard let sentence = item.object, let id = sentence["id"]?.string,
                let text = sentence["text"]?.string, let work = work(sentence["work"], input),
                let fix = fixes.first(where: { $0.id == id })
            else { continue }
            let own = work.filter(fix.work.contains)
            found[id] = DraftSentence(
                id: id, heading: fix.heading, text: tidy(text), work: own.isEmpty ? fix.work : own)
        }
        return found
    }

    // The one object of the reply, also inside a code fence.
    private static func object(_ text: String) -> [String: JSONValue]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
            let value = try? JSONDecoder().decode(
                JSONValue.self, from: Data(text[start...end].utf8)),
            let fields = value.object, fields["version"]?.wholeNumber == version
        else { return nil }
        return fields
    }

    private static func piece(_ name: String, _ input: WriterInput) -> Piece? {
        input.pieces.indices.first { WriterInput.name($0) == name }.map { input.pieces[$0] }
    }

    // nil when it isn't a list of names of the input.
    private static func work(_ value: JSONValue?, _ input: WriterInput) -> [String]? {
        guard let list = value?.array else { return nil }
        var pieces: [String] = []
        for item in list {
            guard let name = item.string, let piece = piece(name, input) else { return nil }
            if !pieces.contains(piece.id) { pieces.append(piece.id) }
        }
        return pieces
    }

    // One line of plain text. An em dash reads as machine-made, and a bold mark would break the
    // draft's own.
    private static func tidy(_ text: String) -> String {
        text.replacing("**", with: "").replacing(/\s*—\s*/, with: " - ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(/^[-•]\s+/, with: "")
    }
}
