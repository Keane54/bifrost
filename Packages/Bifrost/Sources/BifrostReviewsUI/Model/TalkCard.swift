// The cards of what's been said, for Overview (docs/behaviour/review-window.md, "Conversations"):
// a review with the conversations it started, a conversation nobody knows the review of, and a
// comment on the whole pull request.
import BifrostReviews
import Foundation

// What a fold is about.
enum TalkFold: Hashable {
    // What a review or a comment on the whole says, and a conversation.
    case words(String)
    case talk(NodeID)
    // The same conversation between the lines in Files.
    case inCode(NodeID)
    // A long text the agent wrote: the reply, and the new text of a ticket.
    case held(CardID), ticket(CardID)
    // The rows of Overview that open: how the merge stands, the new commits and one of those, and
    // what was said to you.
    case merge, commits, commit(CommitID), said
    // The rows under Huginn's heading, and what its menu opens under them.
    case finding(String), summary, note, list(HuginnListID)
    // What you haven't sent, with the summary of your review and new words for a sent comment, and
    // a fix that goes with it.
    case draft(UUID), fix(NodeID)
}

// What Huginn's menu opens under the findings. It's also what Feedback scrolls to.
enum HuginnListID: Hashable, Sendable, CaseIterable { case dismissed, rules, unused }

package struct TalkCard: Sendable, Equatable, Identifiable {
    package enum Kind: Sendable, Equatable {
        case review(ReviewState)
        case conversation, comment
    }

    package var id: String
    package var kind: Kind
    package var at: Date
    // Who the review or the comment is from, and the words, which a review can be without. nil for
    // a conversation by itself, as that has its own.
    package var said: PRText.Talk.Said?
    package var talks: [PRText.Talk] = []

    // The newest first. In a review they're in the order they were written, so it reads from the
    // top. Only what GitHub says belongs to a review hangs from it.
    package static func all(_ pr: FullPR) -> [TalkCard] {
        let talks = pr.threads.filter { !$0.thread.comments.isEmpty }
        var started = Dictionary(grouping: talks) { $0.thread.reviewID }
        var cards = pr.reviews.compactMap { review -> TalkCard? in
            guard review.state != .pending, let at = review.submittedAt else { return nil }
            let own = started.removeValue(forKey: review.id) ?? []
            // GitHub makes one of these for every answer in a conversation.
            if review.state == .commented, own.isEmpty, PRText.body(review.body).isEmpty {
                return nil
            }
            return TalkCard(
                id: review.id.text, kind: .review(review.state), at: at,
                said: PRText.Talk.Said(
                    id: review.id.text, author: review.author.login, at: at, typed: review.body,
                    isBot: review.author.isBot),
                talks: own.sorted { began($0) < began($1) }.map(PRText.talk))
        }
        cards += started.values.joined().map {
            TalkCard(
                id: $0.thread.id.text, kind: .conversation, at: began($0), talks: [PRText.talk($0)])
        }
        cards += pr.comments.map {
            TalkCard(id: $0.id.text, kind: .comment, at: $0.createdAt, said: PRText.said($0))
        }
        return cards.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    private static func began(_ full: FullThread) -> Date {
        full.thread.comments.first?.createdAt ?? .distantPast
    }
}

// A line of the code a conversation is about, from the piece of the diff that comes with it.
package struct HunkLine: Sendable, Equatable {
    package enum Kind: Sendable { case both, added, removed }

    package var kind: Kind
    // In the new file, or in the old one for a line that's gone.
    package var number: Int
    package var text: String

    package static let shown = 4
    // Of a finding, which can be about a whole function.
    static let most = 12
    // A line in a card is cut off long before this.
    static let longest = 400

    // Nothing for one on a whole file, as its lines would be about nothing in particular.
    package static func of(_ full: FullThread) -> [HunkLine] {
        full.thread.line == nil && !full.isOutdated ? [] : last(full.diffHunk)
    }

    // How many of these last lines the conversation is about. Those of the other side in between
    // don't count for its own lines, and the numbers can be from before a push, so it's the
    // distance that counts.
    static func marked(by full: FullThread, in lines: [HunkLine]) -> Int {
        guard !full.isOutdated, let line = full.thread.line, let start = full.startLine,
            start < line
        else { return 1 }
        let other: Kind = full.side == .left ? .added : .removed
        var left = line - start + 1
        return lines.reversed().prefix { line in
            guard left > 0 else { return false }
            if line.kind != other { left -= 1 }
            return true
        }.count
    }

    // The first lines that a change is about, with the one above them. It's worked out while it's
    // drawn, so it never goes through the whole file.
    static func first(of diff: FileDiff, _ count: Int = 8) -> [HunkLine] {
        guard let change = diff.changes.first else { return [] }
        func line(_ number: Int, _ side: DiffSide, _ kind: Kind) -> HunkLine {
            let text = diff.line(number, side).prefix(longest)
            return HunkLine(kind: kind, number: number, text: String(text))
        }
        let above = change.new.lowerBound - 1
        let lines =
            (above > 0 ? [line(above, .right, .both)] : [])
            + change.old.prefix(count).map { line($0, .left, .removed) }
            + change.new.prefix(count).map { line($0, .right, .added) }
        return Array(lines.prefix(count))
    }

    // The lines a finding is about, from the top. diff: the file's, once it's here, as only that
    // says which of them are new.
    static func of(_ place: FindingPlace, _ text: String, in diff: FileDiff?) -> [HunkLine] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(most)
        return lines.enumerated().map { at, text in
            let number = (place.startLine ?? place.line) + at
            let isChanged =
                diff?.changes.contains {
                    (place.side == .left ? $0.old : $0.new).contains(number)
                } == true
            return HunkLine(
                kind: !isChanged ? .both : place.side == .left ? .removed : .added,
                number: number, text: String(text.prefix(longest)))
        }
    }

    // The last lines, as a comment is on the last one. Nothing when it doesn't start as Git's do,
    // as nobody knows the numbers then.
    package static func last(_ hunk: String, _ count: Int = shown) -> [HunkLine] {
        let lines = hunk.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        guard let first = lines.first,
            let start = Substring(first).prefixMatch(of: /@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/),
            var old = Int(start.output.1), var new = Int(start.output.2)
        else { return [] }
        // Far more than any file has, and still room to count on.
        guard max(old, new) < Int.max / 2 else { return [] }
        var found: [HunkLine] = []
        for line in lines.dropFirst() {
            let kind: Kind
            switch line.first {
            case UInt8(ascii: "+"): kind = .added
            case UInt8(ascii: "-"): kind = .removed
            case UInt8(ascii: " "): kind = .both
            // "\ No newline at end of file", or nothing after the last line.
            default: continue
            }
            if found.count == count { found.removeFirst() }
            let text = Substring(line.dropFirst())
            let end = text.utf8.last == UInt8(ascii: "\r") ? 1 : 0
            found.append(
                HunkLine(
                    kind: kind, number: kind == .removed ? old : new,
                    text: String(
                        decoding: text.utf8.dropLast(end).prefix(longest * 4), as: UTF8.self
                    ).prefix(longest).description))
            if kind != .added { old += 1 }
            if kind != .removed { new += 1 }
        }
        return found
    }
}
