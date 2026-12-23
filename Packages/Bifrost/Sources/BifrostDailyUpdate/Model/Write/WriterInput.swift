import BifrostFoundation
import Foundation

// The text that the writer gets (docs/behaviour/daily-update.md, "What's sent"). This is all of it:
// the run has no tools, no servers and none of the user's files or settings. Scrub has taken out
// the names, links, numbers and secrets it recognises. "See what's sent" shows this very text.
package struct WriterInput: Sendable, Equatable {
    package enum Task: Sendable, Equatable {
        case draft
        // One heading of one area again, in other words than before.
        case part(area: String, heading: Int, before: [String])
        case fix([Fix])
    }

    // A sentence that said something the facts don't.
    package struct Fix: Sendable, Equatable {
        package var id: String
        package var area: String
        package var heading: Int
        package var work: [String]
        package var text: String
        package var problem: String
    }

    package static let words = 60
    package static let moreWords = 120
    static let maxExamples = 1500

    package var task: Task
    package var words: Int
    package var style: String
    package var examples: [String]
    package var areas: [WorkArea]
    package var headings: [String]
    package var pieces: [Piece]

    package init(
        _ task: Task, settings: DailySettings, areas: [WorkArea], pieces: [Piece], isLonger: Bool
    ) {
        self.task = task
        words = isLonger ? Self.moreWords : Self.words
        style = TokenMask.mask(settings.style.trimmed(), secrets: [])
        // The user's description of how they write is enough by itself.
        examples = style.isEmpty ? Self.pick(settings.allExamples) : []
        self.areas = areas
        headings = DraftTemplate(settings.format.template).headings
        self.pieces = pieces
    }

    // The short name of each piece in the text: w1, w2 and so on.
    static func name(_ index: Int) -> String { "w\(index + 1)" }

    // The rules, then the input. rules is writer.md of the skill, word for word.
    package func text(rules: String) -> String {
        "\(rules.trimmed())\n\nThe input:\n\(json)\n"
    }

    // The newest is how the user writes now, and the shortest is nearly always a quiet day, so the
    // writer sees both ends.
    static func pick(_ all: [String]) -> [String] {
        let texts = all.map(Scrub.example).filter { !$0.isEmpty }
        guard let newest = texts.last else { return [] }
        guard texts.count > 1 else { return [cut(newest, to: maxExamples)] }
        let shortest = texts.indices.min { texts[$0].count < texts[$1].count } ?? 0
        let isBoth = shortest == texts.count - 1
        let first = isBoth ? texts[texts.count - 2] : newest
        let second = cut(texts[shortest], to: maxExamples / 2)
        return [cut(first, to: maxExamples - second.count), second]
    }

    // At the end of a sentence or a line, so no example stops in the middle of a word.
    private static func cut(_ text: String, to max: Int) -> String {
        guard text.count > max else { return text }
        let head = text.prefix(max)
        let end = head.lastIndex { ".!?\n".contains($0) } ?? head.lastIndex(of: " ")
        return String(end.map { head[...$0] } ?? head).trimmed()
    }

    // MARK: - The JSON

    private var json: String {
        var fields: [String: JSONValue] = [
            "version": .int(1), "words": .int(words),
            "areas": .array(
                areas.map { area in
                    .object([
                        "id": .string(area.id), "name": .string(clean(area.name)),
                        "description": .string(clean(area.description)),
                        "takes_rest": .bool(area.takesRest),
                        "headings": .array(headings.map { .string(clean($0)) }),
                    ])
                }),
            "work": .array(
                pieces.enumerated().map { index, piece in Self.work(piece, Self.name(index)) }),
        ]
        if !style.isEmpty { fields["how_you_write"] = .string(style) }
        if !examples.isEmpty { fields["examples"] = .array(examples.map(JSONValue.string)) }
        switch task {
        case .draft: fields["task"] = "draft"
        case .part(let area, let heading, let before):
            fields["task"] = "part"
            fields["part"] = .object([
                "area": .string(area), "heading": .int(heading),
                "before": .array(before.map(JSONValue.string)),
            ])
        case .fix(let fixes):
            fields["task"] = "fix"
            fields["fix"] = .array(
                fixes.map { fix in
                    let names = pieces.indices.filter { fix.work.contains(pieces[$0].id) }
                    return .object([
                        "id": .string(fix.id), "area": .string(fix.area),
                        "heading": .int(fix.heading), "text": .string(fix.text),
                        "problem": .string(fix.problem),
                        "work": .array(names.map { .string(Self.name($0)) }),
                    ])
                })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(fields)) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    // The user typed the areas and the format, and a token can end up anywhere.
    private func clean(_ text: String) -> String { TokenMask.mask(text, secrets: []) }

    private static func text(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }

    private static func progress(_ value: WorkProgress?) -> [String: JSONValue] {
        [
            "done": value.map { .int($0.done) } ?? .null,
            "total": value.map { .int($0.total) } ?? .null,
            "left": value?.left.map { .array($0.map(JSONValue.string)) } ?? .null,
        ]
    }

    private static func work(_ piece: Piece, _ name: String) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(name), "area": text(piece.area), "kind": .string(piece.kind.rawValue),
        ]
        if piece.kind == .said {
            fields["said"] = text(piece.said)
            return .object(fields)
        }
        fields["what"] = .string(piece.what)
        fields["why"] = text(piece.why)
        fields["told_before"] = .int(piece.toldBefore)
        fields["new_since"] = .array(piece.news.map { .string($0.rawValue) })
        if piece.kind == .review {
            fields["your_review"] = text(piece.yourReview)
            return .object(fields)
        }
        var facts: [String: JSONValue] = ["pushed": .string(piece.pushed.rawValue)]
        for fact in FactName.allCases {
            facts[fact.rawValue] = .string(piece.facts[fact].state.rawValue)
        }
        fields["facts"] = .object(facts)
        fields["milestone"] = .null
        if let milestone = piece.milestone {
            var parts = progress(milestone.progress)
            parts["name"] = .string(milestone.name)
            parts["why"] = text(milestone.why)
            fields["milestone"] = .object(parts)
        }
        fields["criteria"] = piece.criteria.map { .object(progress($0)) } ?? .null
        fields["changed_since_approval"] = .bool(piece.changedSinceApproval)
        fields["state"] = text(piece.state)
        fields["shared"] = .bool(piece.shared)
        fields["blocked_by"] = text(piece.blockedBy)
        fields["next"] = text(piece.next)
        fields["commits"] = .array(piece.commits.map(JSONValue.string))
        return .object(fields)
    }
}

extension Scrub {
    // An earlier update of the user's, for its voice: its own lines and bold parts stay, and
    // secrets and links go.
    static func example(_ text: String) -> String {
        TokenMask.mask(text, secrets: [])
            .replacing(/!?\[([^\]]*)\]\([^)]*\)/) { $0.output.1 }
            .replacing(/(https?:\/\/|www\.)[^\s)>\]]+/.ignoresCase(), with: "")
            .trimmed()
    }
}
