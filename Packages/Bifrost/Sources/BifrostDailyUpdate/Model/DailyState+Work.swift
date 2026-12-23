import BifrostFoundation
import Foundation

// What the user does with the work behind a draft (docs/behaviour/daily-update.md, "The evidence").
extension DailyState {
    // All that one of these changes can touch, so an Undo puts it back as it was.
    package struct Before: Sendable, Equatable {
        var view: AreaView?
        var work: AreaWork?
        var covered: [Covered]
        var notes: [Piece]
        var leftOut: [String]
        var day: DayWork?
        var isLonger: Bool
    }

    package func before(_ area: String) -> Before {
        Before(
            view: areas[area], work: work[area], covered: covered, notes: notes, leftOut: leftOut,
            day: day, isLonger: isLonger)
    }

    package mutating func restore(_ before: Before, of area: String) {
        areas[area] = before.view
        setWork(before.work, of: area)
        (covered, notes, leftOut) = (before.covered, before.notes, before.leftOut)
        (day, isLonger) = (before.day, before.isLonger)
    }

    // Take the piece out of the draft until there's something new about it. A sentence that rests
    // on more work than this keeps the rest, in plain words.
    package mutating func leaveOut(
        _ id: String, of area: String, at: Date, _ template: DraftTemplate
    ) {
        guard var own = work[area], let piece = own.pieces.first(where: { $0.id == id }) else {
            return
        }
        change(area, template) { text, sentences in
            for (index, sentence) in sentences.enumerated().reversed()
            where sentence.work.contains(id) {
                let others = own.pieces.filter { $0.id != id && sentence.work.contains($0.id) }
                guard text.has(sentence), !others.isEmpty else {
                    text.remove(sentence)
                    sentences.remove(at: index)
                    continue
                }
                var plain = sentence
                plain.text = DraftBuilder.plain(
                    others, under: template.headings[sentence.heading])
                plain.work = others.map(\.id)
                plain.needsCheck = true
                text.replace(sentence, with: plain.text)
                sentences[index] = plain
            }
            let moved = sentences.contains { !$0.work.isEmpty }
            // A "Yes" of Bifrost's own names no work, so it goes with the last of it.
            for (index, answer) in sentences.enumerated()
            where !moved && answer.work.isEmpty && SentenceCheck.isYes(answer.text) {
                let words = DraftBuilder.nothing(
                    under: template.headings[answer.heading], moved: false)
                text.replace(answer, with: words)
                sentences[index].text = words
            }
            for heading in template.headings.indices
            where text.hasHeading(heading) && text.ownWords(heading, besides: []).isEmpty {
                let empty = DraftSentence(
                    id: UUID().uuidString, heading: heading,
                    text: DraftBuilder.nothing(
                        under: template.headings[heading], moved: moved), work: [])
                text.add(empty)
                sentences.append(empty)
            }
        }
        own.newer.removeAll { $0.sentence.work.contains(id) }
        work[area]?.newer = own.newer
        if !leftOut.contains(id) { leftOut.append(id) }
        // Nothing new ever comes for the user's own words, so a note only waits to be put back.
        if piece.kind != .said {
            covered.append(Covered(area: area, sent: at, told: false, piece: piece))
        }
    }

    // Put a piece in that isn't in the draft, in a plain sentence with no agent asked.
    package mutating func add(_ id: String, to area: String, _ template: DraftTemplate) {
        var piece = work[area]?.pieces.first { $0.id == id }
        if piece == nil, let index = day?.unplaced.firstIndex(where: { $0.id == id }) {
            piece = day?.unplaced.remove(at: index)
            piece?.area = area
            if let piece { work[area]?.pieces.append(piece) }
        }
        guard let piece, work[area] != nil else { return }
        leftOut.removeAll { $0 == id }
        // A piece that was only left out has no send to remember.
        covered.removeAll { !$0.told && $0.piece == piece }
        put(
            piece.kind == .said ? piece.what : PlainSentence.text(piece), of: piece, in: area,
            under: piece.blockedBy == nil ? 0 : DraftBuilder.blockedHeading(template.headings),
            template)
    }

    // Something that Bifrost couldn't know. It's in the draft in the user's own words, all of them,
    // and a refresh leaves them alone. Only what the agent gets is cleaned and cut.
    package mutating func note(_ text: String, in area: String, _ template: DraftTemplate) {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, work[area] != nil else { return }
        var piece = Piece(keys: ["said:\(UUID().uuidString)"], kind: .said, area: area, what: text)
        piece.said = Scrub.note(text, max: Self.maxNote) ?? Scrub.nothing
        notes.append(piece)
        work[area]?.pieces.append(piece)
        put(text, of: piece, in: area, under: 0, template)
    }

    package static let maxNote = 300

    private mutating func put(
        _ words: String, of piece: Piece, in area: String, under heading: Int,
        _ template: DraftTemplate
    ) {
        change(area, template) { text, sentences in
            for (index, empty) in sentences.enumerated().reversed()
            where empty.heading == heading && empty.work.isEmpty && text.has(empty) {
                text.remove(empty)
                sentences.remove(at: index)
            }
            let isItem = sentences.contains { $0.heading == heading && $0.isItem }
            let sentence = DraftSentence(
                id: UUID().uuidString, heading: heading, isItem: isItem, text: words,
                work: [piece.id])
            text.add(sentence)
            sentences.append(sentence)
        }
        // It's the user's own choice, so a refresh keeps it.
        areas[area]?.edited = true
    }

    // Take the new words in place of the user's own. When those are more than one sentence, nobody
    // can say which of them it was, so the new one goes at the end and theirs stay.
    package mutating func useNewer(_ id: String, in area: String, _ template: DraftTemplate) {
        guard let offer = work[area]?.newer.first(where: { $0.id == id }) else { return }
        change(area, template) { text, sentences in
            guard let index = sentences.firstIndex(where: { $0.id == offer.base }) else { return }
            let heading = offer.sentence.heading
            let own = sentences.filter { $0.heading == heading }
            let words = text.ownWords(heading, besides: own.filter(text.has))
            if own.filter({ !text.has($0) }).count > 1 || !Self.isOneSentence(words)
                || !text.replaceOwn(words, under: heading, with: offer.sentence.text)
            {
                text.add(offer.sentence)
            }
            sentences[index] = offer.sentence
        }
        work[area]?.newer.removeAll { $0.id == id }
    }

    private static func isOneSentence(_ text: String) -> Bool {
        text.split(separator: /[.!?]+(?:\s+|$)|\n+/).count == 1
    }

    // Keep the user's own words. The same offer doesn't come again.
    package mutating func keepOwn(_ id: String, in area: String) {
        guard let offer = work[area]?.newer.first(where: { $0.id == id }) else { return }
        if let index = work[area]?.sentences.firstIndex(where: { $0.id == offer.base }) {
            work[area]?.sentences[index].text = offer.sentence.text
        }
        work[area]?.newer.removeAll { $0.id == id }
    }

    // Close a note of the draft (DraftNotes). It stays closed for as long as the draft is there.
    package mutating func closeNote(_ id: String, in area: String) {
        guard let closed = work[area].map({ $0.closedNotes ?? [] }), !closed.contains(id) else {
            return
        }
        work[area]?.closedNotes = closed + [id]
    }

    // Put other work behind the draft of the day.
    mutating func setWork(_ new: AreaWork?, of area: String) {
        let closed = work[area]?.closedNotes
        work[area] = new
        work[area]?.closedNotes = closed
    }

    // Another go at one heading.
    package mutating func rewrite(
        _ heading: Int, of area: String, with new: [DraftSentence], _ template: DraftTemplate
    ) {
        let bases = Set((work[area]?.sentences ?? []).filter { $0.heading == heading }.map(\.id))
        change(area, template) { text, sentences in
            text.set(new, under: heading)
            sentences.removeAll { $0.heading == heading }
            sentences += new.map { sentence in
                var sentence = sentence
                sentence.id = UUID().uuidString
                return sentence
            }
        }
        work[area]?.newer.removeAll { bases.contains($0.base) }
    }

    // The same facts in another length. What the user changed stays.
    package mutating func resize(_ area: String, to new: AreaWork, _ template: DraftTemplate) {
        guard let old = work[area], let view = areas[area] else { return }
        if view.edited {
            let merged = DraftMerge.merge(
                new, into: old, draft: view.draft, template, offers: false)
            areas[area]?.draft = merged.draft
            setWork(merged.work, of: area)
        } else {
            areas[area]?.draft = template.draft(new.sentences)
            setWork(new, of: area)
        }
    }

    // Change the text and the sentences of a draft together.
    private mutating func change(
        _ area: String, _ template: DraftTemplate,
        _ edit: (inout DraftText, inout [DraftSentence]) -> Void
    ) {
        guard var sentences = work[area]?.sentences, let view = areas[area] else { return }
        var text = DraftText(view.draft, template)
        edit(&text, &sentences)
        work[area]?.sentences = sentences
        areas[area]?.draft = text.text
    }

    // MARK: - What was sent

    // Remember what the update says about each piece, so tomorrow's only has what's new.
    mutating func cover(_ id: String, at: Date) {
        // With no read behind the draft, what's sent is the user's own and covers nothing by name.
        guard let own = work[id], let draft = areas[id]?.draft, readTo[id] != nil else { return }
        let present = own.sentences.filter { draft.contains($0.text) }
        let isEdited = areas[id]?.edited == true
        // A sentence that the user changed still tells the work, unless nothing's left under it.
        let told = Set(
            own.sentences.filter { sentence in
                present.contains(sentence)
                    || isEdited && !present.contains { $0.heading == sentence.heading }
            }.flatMap(\.work))
        for piece in own.pieces where !leftOut.contains(piece.id) {
            // Two of a piece are enough: the newest, and the one before for an Undo.
            let older = covered.filter { $0.piece.isSame(as: piece) }.sorted { $0.sent > $1.sent }
                .dropFirst()
            covered.removeAll { older.contains($0) }
            covered.append(
                Covered(area: id, sent: at, told: told.contains(piece.id), piece: piece))
        }
        covered.removeAll { !$0.isKept(at: at) }
        notes.removeAll { $0.area == id && !leftOut.contains($0.id) }
    }

    mutating func uncover(_ id: String, sent: Date) {
        covered.removeAll { $0.area == id && $0.sent == Stamp(sent) }
        let said = (work[id]?.pieces ?? []).filter { $0.kind == .said && !leftOut.contains($0.id) }
        notes += said.filter { note in !notes.contains { $0.id == note.id } }
    }
}
