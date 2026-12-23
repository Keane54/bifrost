import BifrostFoundation
import Foundation

// Checks what a sentence of a draft may never have and which work it rests on
// (docs/behaviour/daily-update.md, "The check of each sentence"). What it says about that work is
// the writer's and the user's: a sentence that goes too far gets a note (DraftNotes).
package enum SentenceCheck {
    static let maxLength = 400
    // The most words of an answer that rests on nothing.
    private static let shortAnswer = 4
    // The longer answers for an area with nothing new.
    private static let fixedAnswers = [
        "nothing new here", "nothing new since my last update", "nothing new since the last update",
    ]

    // What's wrong with the sentence, in words for the writer, or nil.
    package static func problem(_ sentence: DraftSentence, pieces: [Piece]) -> String? {
        let text = sentence.text
        if text.count > maxLength { return "It's too long." }
        if let problem = names(in: text) { return problem }
        return pieces.isEmpty && !isNothing(text) ? "It doesn't name the work it rests on." : nil
    }

    // Only an answer that says there's nothing may rest on nothing, and each part of it has to.
    // "Released the new dashboard." is as short, and it's news.
    private static func isNothing(_ text: String) -> Bool {
        let answer = plain(text)
        if fixedAnswers.contains(answer) { return true }
        return answer.split(separator: " ").count <= shortAnswer
            && answer.split(separator: /[.,;:]\s*|\s-\s/).allSatisfy { part in
                part.prefixMatch(
                    of: #/
                        (?:nothing|none|nope|n/a|no(?!\ (?:more|longer)\b)|
                        not\ (?:much|a\ lot|directly|really|yet|today))\b
                    /#) != nil
            }
    }

    // A "Yes" with no reason names no work. It's about all that the draft tells.
    static func isYes(_ text: String) -> Bool { plain(text) == "yes" }

    private static func plain(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    // The most words of a draft before it's called too long: half as many again as asked.
    package static func isTooLong(_ sentences: [DraftSentence], words: Int) -> Bool {
        let count = sentences.reduce(0) { $0 + $1.text.split(separator: " ").count }
        return count * 2 > words * 3
    }

    private static func names(in text: String) -> String? {
        if !TicketNames.find(in: text).isEmpty || text.firstMatch(of: /#[0-9]+/) != nil {
            return "It has a ticket or pull request number."
        }
        if text.firstMatch(of: /https?:\/\/|www\./) != nil { return "It has a link." }
        // What Scrub would take out is something a sentence may not have.
        if Scrub.example(text) != text || Scrub.hasFile(text) {
            return "It names a file or a secret."
        }
        if text.firstMatch(of: /(?:^|\s)@[A-Za-z0-9]/) != nil { return "It names a person." }
        return nil
    }
}

// The sentence that Bifrost writes when the writer's own won't do, and the piece that the user adds
// by hand. It's plain, and true by the facts.
package enum PlainSentence {
    package static func text(_ pieces: [Piece]) -> String {
        pieces.map(text).joined(separator: " ")
    }

    package static func text(_ piece: Piece) -> String {
        if let said = piece.said { return said.hasSuffix(".") ? said : said + "." }
        let what = String(piece.what.reversed().drop { ".!?:;, ".contains($0) }.reversed())
        return stage(piece).map { "\(what) - \($0)." } ?? "\(what)."
    }

    // How far it got, by the furthest stage that's known. nil when nothing is.
    static func stage(_ piece: Piece) -> String? {
        if piece.kind == .review {
            switch piece.yourReview {
            case "approved": return "reviewed and approved"
            case "changes_requested": return "reviewed, with a few things to change"
            default: return "reviewed"
            }
        }
        if let blocker = piece.blockedBy {
            let text = blocker.hasSuffix(".") ? String(blocker.dropLast()) : blocker
            return "waiting for \(text)"
        }
        let facts = piece.facts
        if facts.released.state == .yes { return "released" }
        if facts.merged.state == .yes {
            if piece.isInTest { return "merged, still being tested" }
            let known = facts.confirmed.state == .yes ? "finished and merged" : "merged"
            return facts.released.state == .no ? known + ", not released yet" : known
        }
        if facts.confirmed.state == .yes { return "finished" }
        if facts.reviewed.state == .yes { return "approved, not merged yet" }
        if piece.changedSinceApproval {
            return "changed since the approval, so it needs another look"
        }
        if facts.inReview.state == .yes { return "up for review" }
        if piece.pushed == .no { return "in progress, locally" }
        if piece.hasCode || piece.pushed == .yes { return "in progress" }
        // A ticket with nothing to show for it. Only the board says anything about it.
        return piece.state.map { "\($0) on the board" }
    }
}
