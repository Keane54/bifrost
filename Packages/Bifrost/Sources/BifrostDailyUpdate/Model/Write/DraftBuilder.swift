import BifrostFoundation
import Foundation

// Makes the drafts out of what the writer gave: each sentence is checked, what doesn't pass is
// written again once, and what still doesn't gets a plain sentence from the facts.
struct DraftBuilder {
    // The headings under which something that's held up belongs.
    private static let blockedWords = ["block", "risk", "waiting", "stuck", "help"]

    private(set) var pieces: [Piece]
    private(set) var sentences: [String: [DraftSentence]]
    let headings: [String]
    let words: Int
    // Only one heading is written again, so the rest of the draft isn't here.
    private let isPart: Bool
    // Sentences that are only too long. They stay as they are when a shorter one doesn't come.
    private var tooLong = Set<String>()

    init(_ answer: WriterAnswer, input: WriterInput) {
        headings = input.headings
        words = input.words
        isPart = if case .part = input.task { true } else { false }
        sentences = answer.sentences
        // A piece goes to the area that the writer put it in, or else wrote about it under, or else
        // to the one that takes the rest.
        let rest = input.areas.first(where: \.takesRest)?.id
        pieces = input.pieces.map { piece in
            guard piece.area == nil else { return piece }
            var piece = piece
            let written = answer.sentences.sorted { $0.key < $1.key }
                .first { $0.value.contains { $0.work.contains(piece.id) } }
            piece.area = answer.placed[piece.id] ?? written?.key ?? rest
            return piece
        }
    }

    private func pieces(of sentence: DraftSentence) -> [Piece] {
        pieces.filter { sentence.work.contains($0.id) }
    }

    private func problem(_ sentence: DraftSentence, in area: String) -> String? {
        let own = pieces(of: sentence)
        if own.contains(where: { $0.area != area }) { return "It's about work of another area." }
        if own.isEmpty, SentenceCheck.isYes(sentence.text), hasMoved(sentences[area] ?? [], area) {
            return nil
        }
        return SentenceCheck.problem(sentence, pieces: own)
    }

    // Whether the draft tells of any work. A part goes by the work itself.
    private func hasMoved(_ list: [DraftSentence], _ area: String) -> Bool {
        isPart
            ? pieces.contains { $0.area == area && !$0.news.isEmpty }
            : list.contains { pieces(of: $0).contains { $0.area == area } }
    }

    // What has to be written again.
    mutating func fixes() -> [WriterInput.Fix] {
        var fixes: [WriterInput.Fix] = []
        for (area, list) in sentences.sorted(by: { $0.key < $1.key }) {
            func fix(_ sentence: DraftSentence, _ problem: String) -> WriterInput.Fix {
                WriterInput.Fix(
                    id: sentence.id, area: area, heading: sentence.heading, work: sentence.work,
                    text: sentence.text, problem: problem)
            }
            let own = list.compactMap { sentence -> WriterInput.Fix? in
                if let tested = nothingNext(sentence, in: area) { return tested }
                return problem(sentence, in: area).map { fix(sentence, $0) }
            }
            fixes += own
            if own.isEmpty, SentenceCheck.isTooLong(list, words: words),
                let longest = list.max(by: { $0.text.count < $1.text.count })
            {
                tooLong.insert(longest.id)
                fixes.append(fix(longest, "The update is too long. Say this in half the words."))
            }
        }
        return fixes
    }

    // "Nothing" is next while somebody's still testing something merged: that is what's next.
    private func nothingNext(_ sentence: DraftSentence, in area: String) -> WriterInput.Fix? {
        guard sentence.work.isEmpty,
            DraftTemplate.heading(sentence.heading, in: headings).lowercased()
                .firstMatch(of: /\bnext\b/) != nil
        else { return nil }
        let tested = pieces.filter {
            $0.area == area && $0.isInTest && $0.facts.merged.state == .yes
        }
        guard !tested.isEmpty else { return nil }
        return WriterInput.Fix(
            id: sentence.id, area: area, heading: sentence.heading, work: tested.map(\.id),
            text: sentence.text, problem: "It's still being tested, so say that.")
    }

    // Put the new wording in. better is empty when the run for it failed.
    mutating func apply(_ better: [String: DraftSentence], to fixes: [WriterInput.Fix]) {
        for fix in fixes {
            guard var list = sentences[fix.area],
                let index = list.firstIndex(where: { $0.id == fix.id })
            else { continue }
            let old = list[index]
            if var new = better[fix.id], problem(new, in: fix.area) == nil {
                new.isItem = old.isItem
                list[index] = new
            } else if !tooLong.contains(fix.id) {
                let own = pieces.filter { fix.work.contains($0.id) && $0.area == fix.area }
                let plain = Self.plain(
                    own, under: DraftTemplate.heading(old.heading, in: headings))
                // With no work of the area behind it there's nothing true to put in its place.
                if own.isEmpty || list.contains(where: { $0.text == plain }) {
                    list.remove(at: index)
                } else {
                    list[index] = DraftSentence(
                        id: old.id, heading: old.heading, isItem: old.isItem, text: plain,
                        work: own.map(\.id), needsCheck: true)
                }
            }
            sentences[fix.area] = list
        }
    }

    // The work and the sentences of the area. Something that's held up is always in the draft, and
    // no heading stays empty. only is the one heading of a part.
    func work(of area: String, only: Int? = nil) -> AreaWork {
        var list = sentences[area] ?? []
        let own = pieces.filter { $0.area == area }
        if only == nil {
            let told = Set(list.flatMap(\.work))
            let heading = Self.blockedHeading(headings)
            for piece in own where piece.blockedBy != nil && !told.contains(piece.id) {
                list.removeAll { $0.heading == heading && $0.work.isEmpty }
                list.append(
                    DraftSentence(
                        id: "b-\(piece.id)", heading: heading, text: PlainSentence.text(piece),
                        work: [piece.id]))
            }
        }
        let moved = hasMoved(list, area)
        for heading in headings.indices where only == nil || only == heading {
            if !list.contains(where: { $0.heading == heading }) {
                list.append(
                    DraftSentence(
                        id: "n-\(heading)", heading: heading,
                        text: Self.nothing(under: headings[heading], moved: moved), work: []))
            }
        }
        // By heading, and under one in the order they came.
        let ordered = headings.indices.flatMap { heading in list.filter { $0.heading == heading } }
        return AreaWork(pieces: own, sentences: ordered)
    }

    // The draft of an area in which nothing happened, with no agent asked.
    static func quiet(_ headings: [String]) -> [DraftSentence] {
        headings.indices.map { heading in
            DraftSentence(
                id: "n-\(heading)", heading: heading,
                text: heading == 0
                    ? "Nothing new since my last update"
                    : nothing(under: headings[heading], moved: false),
                work: [])
        }
    }

    // What Bifrost puts under a heading that has nothing. moved says if the draft tells of work.
    static func nothing(under heading: String, moved: Bool) -> String {
        isYesOrNo(heading) ? (moved ? "Yes" : "Not much today") : "Nothing"
    }

    // Bifrost's own sentence about the work, in place of one that won't do.
    static func plain(_ work: [Piece], under heading: String) -> String {
        isYesOrNo(heading) ? "Yes" : PlainSentence.text(work)
    }

    // "Does it move us closer to the outcome?" wants a yes or a no, and neither "Nothing" nor how
    // far something got is an answer to it.
    static func isYesOrNo(_ heading: String) -> Bool {
        heading.hasSuffix("?")
            && heading.lowercased().prefixMatch(
                of: /(?:do|does|did|is|are|was|were|has|have|will|can)\b/) != nil
    }

    static func blockedHeading(_ headings: [String]) -> Int {
        headings.firstIndex { heading in
            blockedWords.contains { heading.lowercased().contains($0) }
        } ?? 0
    }
}
