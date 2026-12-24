// Every word about the agent's work in the PR Workspace (docs/behaviour/review-window.md, "The
// agent's work"). The user chose most of them, so the rules they follow go for a new one too: the
// agent is never "it", and a line says what's going on and not what Bifrost doesn't do or how
// anything works inside.
import BifrostReviews
import BifrostSessions
import Foundation

package enum AgentText {
    // MARK: - Somebody else's

    static let reviewLine = "Carries out the review in a separate worktree."
    static let review = "Agent review"
    static let reviewWithAgent = "Review with agent"
    static let reviewAgain = "Review again"
    static let reviewing = "Reviewing"
    static let updating = "Updating findings"
    static let updatingShort = "Updating"
    static let checksFailed = "An agent can review this once required checks have passed."
    static let needsYou = "Agent needs you"
    static let needsYouShort = "Needs you"
    static let asked =
        "The review couldn\u{2019}t be completed because the agent has outstanding questions."
    static let waitsForAnswer = "The agent is waiting for your answer in the session."
    static let reviewFailed = "Review failed"
    static let noReason = "Agent was unable to complete the review."
    static let newCommits = "New commits since last review"
    static let newCommitsShort = "New commits"
    static let reviewed = "Reviewed"

    static func suggests(_ verdict: Recommendation) -> String {
        "Suggests: \(RowText.recommendation(verdict))"
    }

    static func notReviewed(_ commits: Int?) -> String {
        switch commits {
        case 1?: "The agent hasn\u{2019}t reviewed the latest commit."
        case let count?: "The agent hasn\u{2019}t reviewed the latest \(count) commits."
        case nil: "The agent hasn\u{2019}t reviewed the latest commits."
        }
    }

    static func findings(_ left: Int) -> String { count(left, "finding") }

    static func findings(_ left: Int, of all: Int) -> String {
        if all == 0 { return "No findings." }
        return left == 0 ? "All findings checked." : "\(findings(left)) to check."
    }

    // MARK: - Your own

    static let fromCopilot = "From Copilot\u{2019}s latest review."
    static let addressingShort = "Addressing"
    static let resolving = "Resolving conflicts"
    static let resolvingShort = "Resolving"
    static let fixing = "Fixing the failed checks"
    static let fixingShort = "Fixing"
    static let copying = "Copying the repository"
    static let copyingShort = "Copying"
    static let conflicts = "Conflicts"
    static let resolves = "The agent can resolve this for you to review."
    static let resolvesAlone = "The agent can resolve this and push the merge."
    static let resolveConflicts = "Resolve conflicts"
    static let resolved = "Conflicts resolved"
    static let reviewMerge = "Review the merge before pushing it."
    static let unpushed = "Unpushed changes"
    static let notApplied = "Change not applied"
    static let askAgain = "Ask the agent again once the conflicts are resolved."
    static let couldNotFinish = "Agent couldn\u{2019}t finish"
    static let noReasonOwn = "Agent was unable to complete the work."

    private static let address = "Address with agent"

    static func comments(_ all: Int) -> String { count(all, "new comment") }
    static func address(_ all: Int) -> String { "Address \(count(all, "comment"))" }
    static func addressing(_ all: Int) -> String {
        all == 0 ? "Addressing comments" : "Addressing \(count(all, "comment"))"
    }

    static func questions(_ all: Int) -> String {
        all == 1 ? "Review agent has a question" : "\(all) questions"
    }

    // "1 fix ready", "Reply ready", "1 fix and 2 replies ready".
    static func ready(_ ready: AgentWork.Ready) -> String {
        if ready.isOneKind, ready.all == 1, ready.fixes == 0 {
            return ready.replies == 1 ? "Reply ready" : "Ticket edit ready"
        }
        let kinds = [
            (ready.fixes, "fix", "fixes"), (ready.replies, "reply", "replies"),
            (ready.ticketEdits, "ticket edit", "ticket edits"),
        ].filter { $0.0 > 0 }.map { $0.0 == 1 ? "1 \($0.1)" : "\($0.0) \($0.2)" }
        return "\(MergeNeed.joined(kinds)) ready"
    }

    // The bar has no room for a list.
    static func readyShort(_ ready: AgentWork.Ready) -> String {
        ready.isOneKind ? self.ready(ready) : "\(ready.all) to review"
    }

    static func review(_ ready: AgentWork.Ready) -> String {
        let isOne = ready.all == 1
        if !ready.isOneKind { return "Review each one before you apply it." }
        if ready.fixes > 0 {
            return isOne
                ? "Review the fix before pushing it." : "Review the fixes before pushing them."
        }
        if ready.replies > 0 {
            return isOne
                ? "Review the reply before posting it."
                : "Review the replies before posting them."
        }
        return isOne
            ? "Review the edit before it\u{2019}s made."
            : "Review the edits before they\u{2019}re made."
    }

    static func notOnGitHub(_ files: Int) -> String {
        files == 0
            ? "Some changes aren\u{2019}t on GitHub yet."
            : "Changes in \(count(files, "file")) aren\u{2019}t on GitHub yet."
    }

    // "From user-b and user-c, 4 minutes ago."
    static func from(_ names: [String], _ at: Date?, _ now: Date) -> String? {
        guard let first = names.first else { return nil }
        let who =
            switch names.count {
            case 1: first
            case 2: "\(first) and \(names[1])"
            default: "\(first), \(names[1]) and \(count(names.count - 2, "other"))"
            }
        return "From \([who, at.map { ago($0, now) }].compactMap(\.self).joined(separator: ", "))."
    }

    // The file is set in the code font, and only when it's the only one.
    static func conflictLine(_ files: [String], _ rest: String) -> String {
        switch files.count {
        case 0: rest
        case 1:
            "In `\(files[0].split(separator: "/").last.map(String.init) ?? files[0])`. \(rest)"
        default: "In \(files.count) files. \(rest)"
        }
    }

    // MARK: - Both

    static let waiting = "Waiting"
    static let slotShort = "Waiting for a slot"
    static let somethingElse = "Something else on this pull request is still running."
    static let notTrusted = "Repository not trusted"
    static let notTrustedShort = "Not trusted"
    static let trust = "Trust this repository in the Reviews panel to start."
    static let session = "Agent session"
    static let sessionLine = "Open the session to see what the agent did."
    static let isOff = "The agent is off in this version."
    static let more = "More for the agent"

    static func slot(isReview: Bool) -> String {
        isReview ? "Waiting for a review slot" : "Waiting for a session slot"
    }

    static func running(_ others: Int, isReview: Bool) -> String? {
        guard others > 0 else { return nil }
        let one = isReview ? "review" : "session"
        return "\(count(others, one)) \(others == 1 ? "is" : "are") already running."
    }

    static func elapsed(_ minutes: Int) -> String {
        if minutes < 1 { return "Just started" }
        return minutes < 60
            ? "\(count(minutes, "minute")) elapsed" : "\(count(minutes / 60, "hour")) elapsed"
    }

    static func shortTime(_ minutes: Int) -> String? {
        minutes < 1 ? nil : minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
    }

    // MARK: - In the session

    static let toMain = "Open in main window"
    static let toSide = "Move to the side"
    static let toBottom = "Move to the bottom"
    static let noRoom = "Make the window wider to move the session to the side"
    static let closeSession = "Close session"
    static let listening = "Listening"
    static let update = "Update findings"
    static let notInFindings = "Findings don\u{2019}t include this conversation yet."
    static let notUpdated = "The findings couldn\u{2019}t be updated. Try again."
    static let discussTip = "Opens the session with this finding in the prompt"

    static func sessionTitle(isYours: Bool) -> String { isYours ? "Session" : "Review session" }

    static func state(_ state: SessionState) -> String {
        switch state {
        case .working: "Working"
        case .needsYou: needsYouShort
        case .error: "Failed"
        case .idle, .parked: "Idle"
        }
    }

    // What a message sent now is for. nil: there's nothing you'd have to know.
    static func hint(_ work: AgentWork, isYours: Bool) -> String? {
        switch work.icon {
        case .needsYou where !isYours && work.naming.isWorking: "Reply to continue the review."
        case .running where !isYours: "Messages sent now are included in the review."
        case .running where work.title != resolving: "Messages sent now are included in the fixes."
        case .commit: "The agent hasn\u{2019}t seen the latest commits."
        case .agent where work.says.contains(.findings): "Ask about a finding, or correct it."
        default: nil
        }
    }

    // What Discuss puts in the prompt. You finish it.
    static func about(_ title: String?, _ place: FindingPlace?) -> String {
        let what = title.map { "\u{201c}\($0)\u{201d}" } ?? "the finding"
        guard let place else { return "About \(what): " }
        let lines = place.startLine.map { "\($0)-\(place.line)" } ?? "\(place.line)"
        return "About \(what) (\(place.path):\(lines)): "
    }

    static func notPut(_ refusal: InputRefusal) -> String {
        refusal == .prompt
            ? "Answer the agent first, then press Discuss again."
            : "Couldn\u{2019}t add the finding. Press Discuss again."
    }

    // MARK: - The buttons

    package static func button(_ action: AgentAction, _ naming: AgentWork.Naming) -> String {
        switch action {
        case .findings: "View findings"
        case .fixes: naming.ready.fixes == 1 ? "Review fix" : "Review fixes"
        case .replies: naming.ready.replies == 1 ? "Review reply" : "Review replies"
        case .ticketEdits:
            naming.ready.ticketEdits == 1 ? "Review ticket edit" : "Review ticket edits"
        case .merge: "View merge"
        case .item(let item):
            switch item {
            case .review: naming.isAgain ? reviewAgain : "Start review"
            case .cancelReview, .cancel: "Cancel"
            case .stopSession: "Stop"
            // With no comments the agent looks again at what stopped the last round.
            case .handleNow: naming.hasComments ? address : "Check again"
            case .handleCopilot: address
            case .answerClaude: "Answer"
            default: item.label
            }
        }
    }

    // In the menu each one stands by itself, and it's the same words whatever there is to do.
    package static func menu(_ action: AgentAction, _ work: AgentWork) -> String {
        switch action {
        case .item(.review) where !work.naming.isAgain: reviewWithAgent
        case .item(.tryAgain) where !work.naming.isYours: reviewAgain
        case .item(.handleNow) where work.naming.hasComments || work.grey.contains(action):
            "Address comments"
        case .item(.handleCopilot): ReviewsMenuItem.handleCopilot.label
        case .item(.resolveNow): resolveConflicts
        case .item(.stopSession): ReviewsMenuItem.stopSession.label
        default: button(action, work.naming)
        }
    }

    // As the menu of a row says it.
    package static func off(_ name: String) -> String { "\(name) (off in this version)" }

    private static func count(_ all: Int, _ one: String) -> String {
        all == 1 ? "1 \(one)" : "\(all) \(one)s"
    }

    private static func ago(_ date: Date, _ now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date)) / 60
        return switch minutes {
        case ..<1: "just now"
        case ..<60: "\(count(minutes, "minute")) ago"
        case ..<1440: "\(count(minutes / 60, "hour")) ago"
        default: "\(count(minutes / 1440, "day")) ago"
        }
    }
}
