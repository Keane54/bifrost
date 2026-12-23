// The words about a fix in the review window (docs/behaviour/review-window.md, "A fix"). What a
// card of the Proposals panel says already is in ProposalTexts.
import BifrostFoundation
import BifrostReviews
import Foundation

package enum FixText {
    // The answer that goes with a fix in your draft, for you to change. It's public, and it only
    // goes once the fix is on the branch.
    package static let reply = "Fixed."
    // What an Apply posts (ReplyText.fixedBy), before its commit has an ID.
    package static let fixedBy = "Fixed by \u{2026}"
    package static let namesCommit = "Ends with the ID of the new commit"
    package static let asksAgain =
        "Asks for another review once their conversations are resolved"
    // Nobody knows who that is before the conversations are loaded.
    package static let asksSomebody =
        "Asks whoever requested changes for another review once their conversations are resolved"
    package static let notIncluded = "Fix no longer included"
    package static let isUnused =
        "The conversation was resolved, so this fix isn\u{2019}t needed any more."
    package static let isTurnedOff = "Off in this version"
    package static let savesFirst = "Save or cancel the commit message first"
    package static let readsFirst = "The conversations haven\u{2019}t loaded yet"

    // The first line of its commit message.
    package static func name(_ message: String) -> String {
        message.trimmed().split(separator: "\n").first.map(String.init) ?? ""
    }

    // How it stands, where its reason is.
    package static func state(_ fix: ReviewFixes.Fix, isInDraft: Bool) -> String {
        if isInDraft { return "Fix in your draft" }
        if fix.isUnused { return "Fix unused" }
        return switch fix.card.phase {
        case .applying: "Applying fix\u{2026}"
        case .reworking, .working: "Revising fix\u{2026}"
        case .done: "Fix pushed"
        case .outOfDate, .gone, .lost: "Fix no longer applies"
        case .ready: "Fix ready"
        case .blocked, .noWorkflowScope: "Fix needs a look"
        }
    }

    // Why it's there, in the agent's words. The card puts the size before it, which the page shows
    // by itself.
    package static func reason(_ fix: ReviewFixes.Fix) -> String? {
        guard let line = fix.card.line else { return nil }
        let size = ProposalTexts.changesReady(fix.change.stat, nil)
        guard line.hasPrefix(size) else { return line }
        let reason = String(line.dropFirst(size.count)).trimmed()
        return reason.isEmpty ? nil : reason
    }

    package static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    // What Add to draft does. The replies and what they resolve are listed on the page.
    package static func adds(comments: Int) -> String {
        let what = "Add to draft keeps it until you submit."
        return comments == 0 ? what : "\(what) " + noReply(comments)
    }

    private static func noReply(_ comments: Int) -> String {
        comments == 1
            ? "The comment gets no reply." : "\(comments) comments get no reply."
    }

    package static func isIn(comments: Int) -> String {
        let what = "In your draft. It\u{2019}s pushed when you submit."
        return comments == 0 ? what : "\(what) " + noReply(comments)
    }

    package static func joins(_ others: Int) -> String {
        let fixes = others == 1 ? "the other fix" : "the \(others) other fixes"
        return "It goes as one commit with \(fixes) in your draft, with their messages joined."
    }

    // Under the reply that goes with it.
    package static func reply(_ answer: ReviewFixes.Answer) -> String {
        if !answer.isFinished { return "Your reply isn\u{2019}t finished, so it isn\u{2019}t sent" }
        return switch (answer.text == nil, answer.resolves) {
        case (false, true): "Goes with the fix and resolves the conversation"
        case (false, false): "Goes with the fix"
        case (true, true): "No reply, but it resolves the conversation"
        case (true, false): "No reply"
        }
    }

    package static func discards(_ fix: ReviewFixes.Fix, isShared: Bool) -> String {
        if fix.card.isCI { return "Deletes this fix" }
        let what =
            isShared
            ? "Takes this fix off this comment. It stays on the other one it\u{2019}s for."
            : "Deletes this fix."
        return "\(what) The agent won\u{2019}t take this comment up again by itself."
    }

    package static func problem(_ problem: ReviewFixes.Problem) -> String {
        switch problem {
        case .newCommit(let commit):
            "New commit \(commit.short). This fix doesn\u{2019}t apply on top of it."
        case .gone: "This fix is no longer available."
        case .notRead(let why): why ?? "Couldn\u{2019}t load this fix"
        }
    }

    package static func url(_ commit: CommitID, in pr: PRKey) -> URL? {
        URL(
            string: "https://github.com/\(pr.repo.owner)/\(pr.repo.name)/commit/\(commit.hex)")
    }
}
