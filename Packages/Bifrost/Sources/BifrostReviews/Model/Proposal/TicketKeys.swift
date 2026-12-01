// The ticket keys a PR names (docs/behaviour/reviews.md, "The result and the outcome"). A ticket
// proposal comes from a session that read the PR's comments, so its key is only trusted when the
// PR itself names it in its title, its branch name or the visible part of its body. That way a
// comment can never point an edit at some other ticket.
import Foundation

package enum TicketKeys {
    // Every key in the three texts: a capital letter, at least one more capital or digit, a hyphen
    // and digits, with a word edge on each side and the case as written, so "PTF-0808" and
    // "feature/WEB-12-x" give keys but "ptf-0808" doesn't. The edges are the plain ones between a
    // word character and anything else, so "_PTF-1" and "PTF-1x" give none either. The body's
    // hidden HTML comments don't count (withoutComments).
    package static func of(title: String, branch: String, body: String) -> Set<String> {
        let key = /\b[A-Z][A-Z0-9]+-[0-9]+\b/.wordBoundaryKind(.simple)
        var keys: Set<String> = []
        for text in [title, branch, withoutComments(body)] {
            for match in text.matches(of: key) { keys.insert(String(match.output)) }
        }
        return keys
    }

    // The body without its <!-- ... --> comments. PR templates often keep a placeholder key in
    // one, and GitHub doesn't show them: a closed comment inside a line is inline HTML, and a
    // "<!--" that starts a line opens an HTML block that hides the rest of the body when it never
    // closes. So a key nobody can see on the PR mustn't become a ticket a comment can edit. GitHub
    // does show an unclosed "<!--" inside a line as text, and any comment inside a code span or a
    // code block, but the strip takes those too. That fails closed, since a visible key that goes
    // only turns its proposal into the unrelated-ticket question. The match runs on Unicode
    // scalars, so a combining mark after "<!--" can't hide the opener from it.
    static func withoutComments(_ body: String) -> String {
        body.replacing(
            /<!--.*?(?:-->|\z)/.dotMatchesNewlines().matchingSemantics(.unicodeScalar), with: "")
    }

    // True when the whole text is one key of that shape, at most TicketEdit.maxKey long.
    package static func isKey(_ text: String) -> Bool {
        text.utf16.count <= TicketEdit.maxKey && text.wholeMatch(of: /[A-Z][A-Z0-9]+-[0-9]+/) != nil
    }
}
