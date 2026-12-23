import BifrostFoundation
import Foundation

// Puts a new draft into one that the user changed (docs/behaviour/daily-update.md, "A refresh after
// an edit"). A sentence they didn't touch gets its new words, one they changed stays as they left
// it with the new one offered beside it, one they deleted stays away, and work that wasn't in the
// draft at all is added. What they typed in themselves stays word for word.
enum DraftMerge {
    // offers is false when the facts are the same and only the length is another.
    static func merge(
        _ new: AreaWork, into old: AreaWork, draft: String, _ template: DraftTemplate,
        offers: Bool = true
    ) -> (draft: String, work: AreaWork) {
        var text = DraftText(draft, template)
        // What rests only on something the user typed in has the user's own words, so it stays as
        // it is. A new sentence about that and other work is only about the other work.
        let said = Set(old.pieces.filter { $0.kind == .said }.map(\.id))
        func isOwn(_ sentence: DraftSentence) -> Bool {
            !sentence.work.isEmpty && said.isSuperset(of: sentence.work)
        }
        let notes = Set(old.sentences.filter(isOwn).flatMap(\.work))
        // A new sentence can't have the name of one that stays.
        var fresh = new.sentences.compactMap { sentence -> DraftSentence? in
            var sentence = sentence
            sentence.id = UUID().uuidString
            guard !notes.isDisjoint(with: sentence.work) else { return sentence }
            sentence.work.removeAll(where: notes.contains)
            let rest = new.pieces(of: sentence)
            sentence.text = DraftBuilder.plain(rest, under: template.headings[sentence.heading])
            return rest.isEmpty ? nil : sentence
        }
        var kept: [DraftSentence] = []
        var newer: [NewerSentence] = []
        let untouched = old.sentences.filter(text.has)
        // The headings with words of the user's own. With none, a sentence that isn't there was
        // deleted.
        let edited = Set(
            template.headings.indices.filter { !text.ownWords($0, besides: untouched).isEmpty })
        for sentence in old.sentences {
            if isOwn(sentence) {
                kept.append(sentence)
                continue
            }
            let match = fresh.firstIndex { isSame($0, sentence) }
            let isUntouched = untouched.contains(sentence)
            if isUntouched, let match {
                let next = fresh.remove(at: match)
                text.replace(sentence, with: next.text)
                kept.append(next)
            } else if isUntouched {
                // The new draft has nothing for it, so it keeps its words, and it's marked when its
                // work has moved on.
                var sentence = sentence
                let now = new.pieces(of: sentence)
                let before = old.pieces(of: sentence).filter { now.map(\.id).contains($0.id) }
                if stages(now) != stages(before) { sentence.needsCheck = true }
                kept.append(sentence)
            } else {
                kept.append(sentence)
                guard let match else { continue }
                let next = fresh.remove(at: match)
                if offers, edited.contains(sentence.heading), next.text != sentence.text,
                    !text.has(next)
                {
                    newer.append(NewerSentence(base: sentence.id, sentence: next))
                }
            }
        }
        let told = Set(old.sentences.flatMap(\.work))
        for sentence in fresh where !sentence.work.isEmpty && told.isDisjoint(with: sentence.work) {
            // "Nothing" isn't true any more.
            for empty in kept
            where empty.heading == sentence.heading && empty.work.isEmpty && text.has(empty) {
                text.remove(empty)
                kept.removeAll { $0.id == empty.id }
            }
            text.add(sentence)
            kept.append(sentence)
        }
        let named = Set(kept.flatMap(\.work))
        let before = old.pieces.filter { piece in
            named.contains(piece.id) && !new.pieces.contains { $0.id == piece.id }
        }
        return (
            text.text, AreaWork(pieces: new.pieces + before, sentences: kept, newer: newer)
        )
    }

    // The same place and the same work.
    private static func isSame(_ one: DraftSentence, _ other: DraftSentence) -> Bool {
        guard one.heading == other.heading else { return false }
        if one.work.isEmpty || other.work.isEmpty { return one.work.isEmpty == other.work.isEmpty }
        return !Set(one.work).isDisjoint(with: other.work)
    }

    // How far the work had got, to tell whether there's news since the sentence was written.
    private static func stages(_ pieces: [Piece]) -> [[FactState]] {
        pieces.map { piece in FactName.allCases.map { piece.facts[$0].state } }
    }
}
