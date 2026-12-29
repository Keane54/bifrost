// Every word about the agent's work in the PR Workspace (docs/behaviour/review-window.md,
// "Huginn's work"). The user chose most of them, so the rules they follow go for a new one too: the
// agent is never "it", and a line says what's going on and not what Bifrost doesn't do or how
// anything works inside.
import BifrostReviews
import BifrostSessions
import Foundation

package enum AgentText {
    // MARK: - Somebody else's

    static let reviewLine = "Carries out the review in a separate worktree."
    static let review = "Huginn review"
    static let reviewWithAgent = "Review with Huginn"
    static let reviewChanges = "Review changes"
    static let reviewing = "Reviewing"
    static let updating = "Updating findings"
    static let updatingShort = "Updating"
    static let checksFailed = "Huginn can review this once required checks have passed."
    static let notRequested = "Huginn can review this again once a review is requested."
    static let needsYou = RowText.requiresAttention
    static let question = RowText.question
    static let asked =
        "The review couldn\u{2019}t be completed because Huginn has outstanding questions."
    static let waitsForAnswer = "Answer in the session."
    static let reviewFailed = RowText.reviewFailed
    static let noReason = "Huginn was unable to complete the review."
    static let newCommits = "New commits since last review"
    static let newCommitsShort = "New commits"
    static let reviewed = "Reviewed"

    static func suggests(_ verdict: Recommendation) -> String {
        RowText.suggests(verdict)
    }

    static func notReviewed(_ commits: Int?) -> String {
        switch commits {
        case 1?: "Latest commit not reviewed."
        case let count?: "Latest \(count) commits not reviewed."
        case nil: "Latest commits not reviewed."
        }
    }

    static func findings(_ left: Int) -> String { count(left, "finding") }

    static func findings(_ left: Int, of all: Int) -> String {
        if all == 0 { return "No findings." }
        return left == 0 ? "All findings checked." : "\(findings(left)) to check."
    }

    // MARK: - In the card

    static let huginn = "Huginn"
    static let answer = "Answer"
    static let notReviewed = "Not reviewed"

    static func commitsNotReviewed(_ commits: Int?) -> String {
        "\(commits.map { count($0, "commit") } ?? newCommitsShort) not reviewed"
    }

    // "Question", or "2 questions, 1 fix ready" with something to look at besides.
    static func asks(_ questions: Int, _ ready: AgentWork.Ready) -> String {
        let asked = questions == 1 ? question : self.questions(questions)
        if ready.all == 0 { return asked }
        let rest = self.ready(ready)
        return "\(asked), \(rest.prefix(1).lowercased())\(rest.dropFirst())"
    }

    // "a.ts", "3 files".
    static func files(_ paths: [String]) -> String? {
        guard let path = paths.first else { return nil }
        return paths.count == 1
            ? path.split(separator: "/").last.map(String.init) : "\(paths.count) files"
    }

    // The card says what's ready, so its button only has to say that you'll see it. Beside a list
    // of the fixes it says what else there is.
    static func card(_ action: AgentAction, _ naming: AgentWork.Naming) -> String {
        switch action {
        case .replies, .ticketEdits: naming.ready.fixes > 0 ? button(action, naming) : "View"
        case .fixes where naming.ready.all > 1: "View"
        default: button(action, naming)
        }
    }

    // MARK: - Your own

    static let fromCopilot = "From Copilot\u{2019}s latest review."
    static let addressingShort = "Addressing"
    static let resolving = "Resolving conflicts"
    static let resolvingShort = "Resolving"
    static let fixing = "Fixing checks"
    static let fixingShort = "Fixing"
    static let copying = "Copying the repository"
    static let copyingShort = "Copying"
    static let conflicts = "Conflicts"
    static let resolves = "Huginn can resolve this for you to review."
    static let resolvesAlone = "Huginn can resolve this and push the merge."
    static let resolveConflicts = "Resolve conflicts"
    static let resolved = RowText.conflictsResolved
    static let reviewMerge = "Review the merge before pushing it."
    static let unpushed = RowText.unpushed
    static let notApplied = RowText.notApplied
    static let askAgain = "Ask Huginn again once the conflicts are resolved."
    static let couldNotFinish = RowText.agentError

    private static let address = "Address with Huginn"

    static func comments(_ all: Int) -> String { count(all, "comment") }
    static func address(_ all: Int) -> String { "Address \(count(all, "comment"))" }
    static func addressing(_ all: Int) -> String {
        all == 0 ? "Addressing comments" : "Addressing \(count(all, "comment"))"
    }

    static func questions(_ all: Int) -> String {
        all == 1 ? "1 question" : "\(all) questions"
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
    static let slotShort = "Queued"
    static let somethingElse = "Waiting for other work on this pull request"
    static let notTrusted = RowText.requiresTrust
    static let trust = "Trust this repository to start."
    static let trustInPanel = "Trust this repository in the Reviews panel to start."
    static let session = "Huginn session"
    static let isOff = "Huginn is off in this version."
    static let more = "More for Huginn"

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
    static let newOnGitHub = "New comments on GitHub"
    static let notUpdated = "The findings couldn\u{2019}t be updated."

    static func says(_ update: FindingsUpdate, hasNews: Bool) -> String {
        if update.hasFailed {
            return [notUpdated, update.why ?? "Try again."].joined(separator: " ")
        }
        if !update.canStart, let why = update.why { return why }
        if update.hasTalked { return notInFindings }
        return hasNews ? newOnGitHub : changed(update.change ?? FindingsChange())
    }

    // "No changes", or "1 new, 2 changed, 1 gone".
    static func changed(_ change: FindingsChange) -> String {
        let parts = [(change.new, "new"), (change.changed, "changed"), (change.gone, "gone")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        if !parts.isEmpty { return parts.joined(separator: ", ") }
        return change.isOtherVerdict ? "Suggestion changed" : "No changes"
    }
    static let discussTip = "Opens the session with this finding in the prompt"

    static func sessionTitle(isYours: Bool) -> String { isYours ? "Session" : "Review session" }

    static func state(_ state: SessionState) -> String {
        switch state {
        case .working: "Working"
        case .needsYou: needsYou
        case .error: "Error"
        case .idle, .parked: "Idle"
        }
    }

    // What a message sent now is for. nil: there's nothing you'd have to know.
    static func hint(_ work: AgentWork, isYours: Bool) -> String? {
        switch work.icon {
        case .needsYou where !isYours && work.naming.isWorking: "Reply to continue the review."
        case .running where !isYours: "Messages sent now are included in the review."
        case .running where work.title != resolving: "Messages sent now are included in the fixes."
        case .commit: "Huginn hasn\u{2019}t seen the latest commits."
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
            ? "Answer Huginn first, then press Discuss again."
            : "Couldn\u{2019}t add the finding. Press Discuss again."
    }

    // MARK: - The buttons

    package static func button(_ action: AgentAction, _ naming: AgentWork.Naming) -> String {
        switch action {
        case .findings: "View findings"
        case .fixes: naming.ready.fixes == 1 ? "View fix" : "View fixes"
        case .replies: naming.ready.replies == 1 ? "View reply" : "View replies"
        case .ticketEdits: naming.ready.ticketEdits == 1 ? "View ticket edit" : "View ticket edits"
        case .merge: "View merge"
        case .applyAll: ApplyAllText.open(naming.applyAll)
        case .trust: "Trust"
        case .item(let item):
            switch item {
            case .review: naming.hasNewCommits ? reviewChanges : item.label
            case .cancelReview, .cancel: "Cancel"
            case .stopSession: "Stop"
            // With no comments the agent looks again at what stopped the last round.
            case .handleNow: naming.hasComments ? address : "Check again"
            case .handleCopilot: address
            case .answerClaude: answer
            default: item.label
            }
        }
    }

    // In the menu each one stands by itself, and it's the same words whatever there is to do.
    package static func menu(_ action: AgentAction, _ work: AgentWork) -> String {
        switch action {
        case .item(.handleNow) where work.naming.hasComments || work.grey.contains(action):
            "Address comments"
        case .item(.handleCopilot): ReviewsMenuItem.handleCopilot.label
        case .item(.resolveNow): resolveConflicts
        case .item(.stopSession): ReviewsMenuItem.stopSession.label
        default: button(action, work.naming)
        }
    }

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
