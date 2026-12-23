import BifrostFoundation
import Foundation

// A quiet note about a sentence that goes further than the evidence
// (docs/behaviour/daily-update.md, "The notes"). It only points: it never changes a draft, and it's
// worked out when the evidence is shown, so its words are in no file and in nothing that's copied
// or sent.
package struct DraftNote: Sendable, Equatable, Identifiable {
    // What it's about, such as the merge of one piece, and what the user closes.
    package var id: String
    package var text: String
    package var sentence: DraftSentence
}

package enum DraftNotes {
    // One for each thing, also when several sentences say it. What Bifrost can't see gets one in
    // the whole draft, as it isn't a sign that the sentence is wrong.
    package static func notes(
        on work: AreaWork, draft: String, _ template: DraftTemplate = DraftTemplate("")
    ) -> [DraftNote] {
        var notes: [DraftNote] = []
        func note(_ id: String, _ text: String, _ sentence: DraftSentence) {
            if !notes.contains(where: { $0.id == id }) {
                notes.append(DraftNote(id: id, text: text, sentence: sentence))
            }
        }
        let text = DraftText(draft, template)
        let edited = work.sentences.filter { !text.has($0) }
        for var sentence in work.sentences {
            let claims = Claim.allCases.filter { $0.isMade(in: sentence.text) }
            let percentages = shares(in: sentence.text)
            // The only one under its heading that the user edited goes by their words there, and
            // only for what it said before. With two of them, whose words are whose isn't known.
            if edited.contains(sentence) {
                guard edited.count(where: { $0.heading == sentence.heading }) == 1 else { continue }
                sentence.text = text.ownWords(sentence.heading, besides: work.sentences)
            }
            let pieces = work.pieces(of: sentence)
            for claim in claims where claim.isMade(in: sentence.text) {
                let own = pieces.filter {
                    claim == .approved ? $0.kind != .said : $0.kind == .work
                }
                let states = own.map(claim.state)
                let holds =
                    claim == .approved
                    ? states.contains(.yes) : states.allSatisfy { $0 == .yes }
                if own.isEmpty || holds { continue }
                if let index = states.firstIndex(of: .no) {
                    let (about, text) = claim.no(own[index])
                    note("\(about) \(own[index].id)", text, sentence)
                } else {
                    note("unseen", "\(claim.name) couldn't be verified.", sentence)
                }
            }
            for share in shares(in: sentence.text)
            where percentages.contains(share) && !pieces.contains(where: share.isIn) {
                note("share \(share.text)", "\(share.text) couldn't be verified.", sentence)
            }
        }
        let closed = work.closedNotes ?? []
        return notes.filter { !closed.contains($0.id) }
    }

    // MARK: - What a sentence claims

    private enum Claim: CaseIterable {
        case released, merged, approved

        var name: String {
            switch self {
            case .released: "Release status"
            case .merged: "Merge status"
            case .approved: "Approval"
            }
        }

        private var words: Regex<Substring> {
            switch self {
            case .released:
                #/
                    \b(?:released|shipped|deployed|launched|rolled\ out|gone\ out|went\ out|
                    went\ live|in\ production|can\ now)\b|
                    \b(?:is|are|it's|that's|now)\ (?:now\ )?(?:live|out)\b(?!\ of)
                /#
            case .merged: /\bmerged\b/
            case .approved: /\b(?:approved|signed off)\b/
            }
        }

        // "Merged, just not released yet" only claims the merge, and "once it's out" nothing.
        func isMade(in text: String) -> Bool {
            let text = text.lowercased().replacing("\u{2019}", with: "'")
            let clauses = text.split(
                separator: /[,;:()]| - |\. |\b(?:but|and|so|though|although|while)\b/)
            return clauses.contains { clause in
                guard let match = clause.firstMatch(of: words) else { return false }
                return clause[..<match.range.lowerBound].firstMatch(
                    of: #/
                        \b(?:not|never|no|nothing|neither|once|until|when|before|after|if|will|
                        would|should|needs?|waiting|awaiting|ready|to\ be|since)\b|n't\b|'ll\b
                    /#) == nil
            }
        }

        func state(_ piece: Piece) -> FactState {
            switch self {
            case .released: piece.facts.released.state
            case .merged: piece.facts.merged.state
            case .approved where piece.kind == .review: piece.yourReview == "approved" ? .yes : .no
            case .approved: piece.facts.reviewed.state
            }
        }

        // What the evidence says instead, and what that's about. An open pull request is one thing,
        // whether the sentence says merged or released.
        func no(_ piece: Piece) -> (about: String, text: String) {
            if self == .approved {
                if piece.kind == .review { return ("approval", "Your review didn't approve it.") }
                return (
                    "approval",
                    piece.changedSinceApproval
                        ? "It changed after it was approved." : "Nobody has approved it yet."
                )
            }
            guard piece.facts.merged.state == .no else {
                return ("release", "It isn't in a release yet.")
            }
            let isOpen = piece.facts.merged.source?.hasPrefix("PR #") == true
            return ("merge", isOpen ? "The PR is still open." : "It isn't merged yet.")
        }
    }

    // MARK: - Percentages

    // Only a percentage that's nowhere in the evidence gets a note. Any other number is an ordinary
    // one: a count, a date, a time or a version.
    private struct Share: Equatable {
        var number: String
        var text: String { number + "%" }

        func isIn(_ piece: Piece) -> Bool {
            let texts =
                [piece.what, piece.why, piece.said, piece.next, piece.milestone?.name,
                    piece.milestone?.why].compactMap(\.self) + piece.commits
            return texts.contains { text in
                text.matches(of: /[0-9]+(?:[.,][0-9]+)*/).contains { $0.output == number }
            }
        }
    }

    private static func shares(in text: String) -> [Share] {
        text.matches(of: /([0-9]+(?:[.,][0-9]+)*) ?(?:%|per ?cent\b)/).map {
            Share(number: String($0.output.1))
        }
    }
}
