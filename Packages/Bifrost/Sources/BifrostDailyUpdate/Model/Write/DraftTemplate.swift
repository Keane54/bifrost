import BifrostFoundation
import Foundation

// The user's format, taken apart: Bifrost owns the title, the headings and the fixed lines, and the
// writer only fills in what goes under each heading. So a draft always has the format's own words,
// and the panel knows which sentence is where.
package struct DraftTemplate: Sendable, Equatable {
    enum Line: Sendable, Equatable {
        case fixed(String)
        case heading(Int, String)
    }

    let lines: [Line]
    // The words of each heading, with no marks. A format with none has one part with no name.
    package let headings: [String]

    package init(_ template: String) {
        let raw = template.replacing("\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let filled = raw.indices.filter { !raw[$0].trimmed().isEmpty }
        var title: Int?
        if filled.count > 1, Self.isTitle(raw[filled[0]], before: raw[filled[1]]) {
            title = filled[0]
        }
        var lines: [Line] = []
        var headings: [String] = []
        for (index, line) in raw.enumerated() {
            if index != title, let words = Self.heading(line) {
                lines.append(.heading(headings.count, line))
                headings.append(words)
            } else if headings.isEmpty || !Self.isPlaceholder(line) {
                lines.append(.fixed(line))
            }
        }
        while case .fixed(let line)? = lines.last, line.trimmed().isEmpty { lines.removeLast() }
        if headings.isEmpty {
            lines.append(.heading(0, ""))
            headings = [""]
        }
        self.lines = lines
        self.headings = headings
    }

    // The words of a heading, or none for one that the format doesn't have any more: the sentences
    // of an older draft keep their numbers when the user cuts the format.
    func heading(_ index: Int) -> String { Self.heading(index, in: headings) }

    static func heading(_ index: Int, in headings: [String]) -> String {
        headings.indices.contains(index) ? headings[index] : ""
    }

    // A title has another heading straight after it, and it's marked in another way or says what
    // the whole thing is. "Yesterday" over "Today" is a heading like the rest, and so is "Done
    // since my last update".
    private static func isTitle(_ line: String, before next: String) -> Bool {
        guard let words = heading(line), heading(next) != nil else { return false }
        func mark(_ line: String) -> Substring { line.trimmed().prefix { "#*".contains($0) } }
        if mark(line) != mark(next) { return true }
        let lower = words.lowercased()
        return lower.firstMatch(of: /\b(?:update|stand-?up|daily)\b/) != nil
            && lower.firstMatch(of: /\b(?:since|last)\b/) == nil
    }

    // The words of "**What's moved**", "*What's moved*", "## What's moved" or "What's moved:".
    private static func heading(_ line: String) -> String? {
        let line = line.trimmed()
        let match =
            line.wholeMatch(of: /\*\*([^*]+)\*\*:?/)?.output.1
            ?? line.wholeMatch(of: /\*([^*]+)\*:?/)?.output.1
            ?? line.wholeMatch(of: /#{1,6}\s+(.+)/)?.output.1
            ?? line.wholeMatch(of: /([A-Za-z][^.!]{1,80}):/)?.output.1
        return match.map { String($0).trimmed() }
    }

    // "- ..." or "(one or two sentences)" under a heading shows where the text goes.
    private static func isPlaceholder(_ line: String) -> Bool {
        guard let first = line.trimmed().first else { return false }
        return "-•<([…".contains(first) || line.trimmed().hasPrefix("...")
    }

    // The draft of the sentences, each under its heading.
    package func draft(_ sentences: [DraftSentence]) -> String {
        var output: [String] = []
        for line in lines {
            switch line {
            case .fixed(let text): output.append(text)
            case .heading(let index, let text):
                if !text.isEmpty { output.append(text) }
                output += Self.lines(of: sentences.filter { $0.heading == index })
            }
        }
        return output.joined(separator: "\n")
    }

    static func lines(of sentences: [DraftSentence]) -> [String] {
        var lines: [String] = []
        var text: [String] = []
        for sentence in sentences {
            if sentence.isItem {
                if !text.isEmpty { lines.append(text.joined(separator: " ")) }
                text = []
                lines.append("- " + sentence.text)
            } else {
                text.append(sentence.text)
            }
        }
        if !text.isEmpty { lines.append(text.joined(separator: " ")) }
        return lines
    }
}

// One sentence of a draft, as Bifrost wrote it. The user's own edits are in the draft's text.
package struct DraftSentence: Sendable, Equatable, Codable, Identifiable {
    package var id: String
    package var heading: Int
    package var isItem: Bool
    package var text: String
    // The IDs of the pieces it rests on.
    package var work: [String]
    // Bifrost wrote it from the facts, as the writer's own wouldn't do, or its work has moved on.
    package var needsCheck: Bool

    package init(
        id: String, heading: Int, isItem: Bool = false, text: String, work: [String],
        needsCheck: Bool = false
    ) {
        self.id = id
        self.heading = heading
        self.isItem = isItem
        self.text = text
        self.work = work
        self.needsCheck = needsCheck
    }
}

// New words for a sentence that the user changed. It's only offered.
package struct NewerSentence: Sendable, Equatable, Codable, Identifiable {
    // The ID of the sentence as Bifrost wrote it.
    package var base: String
    package var sentence: DraftSentence

    package var id: String { sentence.id }
}

// What's behind the draft of one area.
package struct AreaWork: Sendable, Equatable, Codable {
    package var pieces: [Piece]
    package var sentences: [DraftSentence]
    package var newer: [NewerSentence]
    // The notes that the user closed, by what they're about. Older files have none.
    package var closedNotes: [String]?

    package init(
        pieces: [Piece] = [], sentences: [DraftSentence] = [], newer: [NewerSentence] = []
    ) {
        self.pieces = pieces
        self.sentences = sentences
        self.newer = newer
    }

    package func pieces(of sentence: DraftSentence) -> [Piece] {
        sentence.work.compactMap { id in pieces.first { $0.id == id } }
    }

    // True for a sentence that's only what the user typed in, so it stays as they typed it.
    func isNote(_ sentence: DraftSentence) -> Bool {
        !sentence.work.isEmpty
            && sentence.work.allSatisfy { id in
                pieces.contains { $0.id == id && $0.kind == .said }
            }
    }

    // Put sentences of the user's own words under their heading, where they take the place of
    // Bifrost's "Nothing".
    mutating func add(notes: [DraftSentence]) {
        for note in notes {
            sentences.removeAll { $0.heading == note.heading && $0.work.isEmpty }
            var note = note
            note.isItem = sentences.contains { $0.heading == note.heading && $0.isItem }
            sentences.append(note)
        }
    }

    // The pieces that no sentence names.
    package var unused: [Piece] {
        let used = Set(sentences.flatMap(\.work))
        return pieces.filter { !used.contains($0.id) }
    }
}
