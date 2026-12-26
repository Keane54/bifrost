// The Event log's records of the rounds that failed (docs/behaviour/reviews.md, "Why something
// failed"). What to do next comes from the rule of the row (NextStep), so the row and the log never
// say two different things. A record is nil for an end that isn't a failure (the user stopped it,
// the PR closed, something else goes first) and for a step of the writes that has its own record
// (WritesFailure), such as a push that GitHub refused. It never holds what somebody wrote on the
// PR, or what the session wrote.
import BifrostFoundation

extension LogTask {
    // One kind of round on the pull request. A round that ends well says that this one worked.
    static func round(_ kind: PRSessionKind, _ pr: PRKey) -> LogTask {
        let doing =
            switch kind {
            case .review: "Reviewing"
            case .request: "Addressing the comments"
            case .conflict: "Resolving the conflicts"
            case .ci: "Fixing checks"
            }
        return LogTask(.github, doing, about: .pr(pr.text))
    }

    // The writes of an outbox. A run of them that ends well says that this one worked.
    static func writes(of owner: WritesOwner, _ pr: PRKey) -> LogTask {
        switch owner {
        case .round: .round(.request, pr)
        case .apply: LogTask(.github, "Applying a proposal", about: .pr(pr.text))
        case .ownRequest:
            LogTask(.github, "Sending the change you asked for", about: .pr(pr.text))
        }
    }

    // The commit and the push of the agent's fix. A round can end well while its fix waits on a
    // card, so only a push says that this one worked.
    static func sendingFix(_ pr: PRKey) -> LogTask {
        LogTask(.github, "Sending Huginn's fix", about: .pr(pr.text))
    }
}

extension RoundFailure {
    package func record(for pr: PRKey, kind: PRSessionKind) -> LogRecord? {
        guard let cause else { return nil }
        let text =
            switch kind {
            case .review: "The review of \(pr.text) failed."
            case .request: "Huginn's work on the comments of \(pr.text) failed."
            case .conflict: "Bifrost couldn't resolve the conflicts of \(pr.text)."
            case .ci: "Bifrost couldn't fix the failed checks of \(pr.text)."
            }
        return LogRecord(
            .round(kind, pr), fault: cause.fault, text, why: cause.why, next: advice(for: kind),
            detail: cause.detail, said: cause.said)
    }

    // The record of what you applied and that didn't go on by itself after a quit, or nil when a
    // step of the writes has it already. One that only needs another look isn't a problem. The card
    // quotes a new comment and the record never does, as it stays on disk.
    func heldRecord(for pr: PRKey) -> LogRecord? {
        guard !isWrittenDown else { return nil }
        let why: String? =
            switch self {
            case .pushFailed(.unknown): ProposalTexts.notOnBranch
            case .newComment(_, isYours: false, isEdit: false):
                "Somebody has written in the conversation since."
            case .newComment(_, isYours: false, isEdit: true):
                "Somebody has changed their comment in the conversation since."
            default: quotesOthers ? cause?.why : message(for: .request)
            }
        return LogRecord(
            .writes(of: .apply, pr), cause == nil ? .info : .warning, fault: cause?.fault,
            "Bifrost didn't go on with what you applied on \(pr.text).", why: why,
            detail: cause?.detail, said: cause?.said)
    }

    // True when the row's words can hold somebody's comment, or a line of GitHub, git or Claude
    // Code. A record then only takes the reason in Bifrost's words, with the line apart (Cause).
    fileprivate var quotesOthers: Bool {
        switch self {
        case .newComment(_, isYours: false, _), .readFailed, .inputFailed, .prepareFailed,
            .startFailed, .writesStopped, .writesRefused:
            true
        default: false
        }
    }

    // True when the step of the writes that failed has its own record (WritesFailure).
    fileprivate var isWrittenDown: Bool {
        switch self {
        case .pushFailed(let refusal): refusal.detail != nil
        case .commitFailed, .fixHadEdits, .writesStopped, .writesRefused: true
        default: false
        }
    }

    fileprivate var cause: Cause? {
        switch self {
        case .prepareFailed(let why), .startFailed(let why): Cause(why)
        // The app holds its own instructions, so this isn't the disk.
        case .inputFailed(let why) where self == Self.skillsMissing: Cause(.bifrost, why.log)
        case .inputFailed(let why): Cause(why)
        case .readFailed(let error): Cause(error)
        case .timeout: Cause(.agent, "The session took more than 30 minutes.")
        case .noResult: Cause(.agent, "The session ended without a result.")
        case .sessionEnded: Cause(.agent, "The session went away before it finished.")
        case .sessionNeedsYou:
            Cause(nil, "The session needs something from you, such as a sign-in.")
        case .sessionFailed: Cause(.agent, "The session ran into an error.")
        case .blocked: Cause(.agent, "The session stopped to ask for something.")
        case .badResult(let refusal):
            Cause(.agent, "Bifrost couldn't use the session's result (\(refusal.message)).")
        case .fixNotCommitted(let refusal?), .commitRefused(let refusal):
            Cause(.bifrost, refusal.message)
        case .pushFailed(let refusal): refusal.detail == nil ? Cause(refusal) : nil
        case .tooLarge: Cause(.bifrost, "It's too big for a review session.")
        case .prChanged: Cause(.outside, "It changed while Bifrost got it ready.")
        case .closedWhilePosting: Cause(.bifrost, "Bifrost closed while it was posting.")
        case .endFailed: Cause(.bifrost, "Bifrost couldn't finish it.")
        case .homeStaysOpen:
            Cause(
                .bifrost, "The path of Bifrost's copy has a character such as * or [ in it.")
        case .notSaved: Cause(.bifrost, "Bifrost couldn't save its state.")
        case .shut(.later):
            Cause(.bifrost, "A newer Bifrost saved something for it that this one can't read.")
        case .shut(.unreadable): Cause(.bifrost, "Bifrost can't read what it saved for it.")
        case .tooManyComments: Cause(.bifrost, "It has too many comments for Bifrost to check.")
        case .notYours: Cause(.bifrost, "It isn't yours.")
        case .fork: Cause(.bifrost, "It comes from a fork, where Bifrost can't push.")
        case .ownPending: Cause(nil, "You have a pending review on it.")
        case .replyPending: Cause(nil, "A reply went into your pending review on GitHub.")
        case .sessionBusy: Cause(nil, "A session is still working in Bifrost's copy of it.")
        case .stopped, .stoppedAfterEarlierWrites, .prClosed, .ciFailing, .notTrusted,
            .ownRequestWaits, .changesNotOnGitHub, .ownFilesChanged, .alreadyResolved,
            .commentGone, .notChecked, .newComment, .commitFailed, .fixHadEdits,
            .fixNotCommitted(nil), .writesStopped, .writesRefused, .ownWaits:
            nil
        }
    }

    // What the row says to do: what puts it right, then the step.
    fileprivate func advice(for kind: PRSessionKind) -> String? {
        let first: String? =
            switch self {
            // The step alone would leave out that Try again sends the rest.
            case .ownPending: "Submit or delete it on GitHub, then choose Try again."
            case .replyPending: "Submit or delete it, then choose Try again."
            case .readFailed(let error): error.cure
            case .pushFailed(.unknown):
                "Check the pull request on GitHub, then choose Try again."
            case .pushFailed(let refusal): refusal.cure
            case .sessionNeedsYou: "Open the session to see what it needs."
            case .sessionFailed: "Open the session to see what happened."
            case .shut(.later): "Update Bifrost, or review on GitHub."
            case .shut(.unreadable): "Reopen Bifrost, or review on GitHub."
            case .endFailed: "Check the pull request on GitHub."
            case .closedWhilePosting where kind == .request: "Check the pull request on GitHub."
            case .fixNotCommitted:
                "Ask Huginn in its session to finish it, or discard the changes."
            case .fixHadEdits:
                "Ask Huginn in its session to commit or undo the changes, then choose "
                    + "Address comments."
            case .blocked where kind == .request || kind == .conflict:
                "Make that change yourself."
            default: nil
            }
        switch self {
        case .ownPending, .replyPending: return first
        case .pushFailed(.unknown) where kind == .request: return first
        default:
            let step =
                kind == .ci
                ? CIStop.session(self).advice : next(for: kind).sentence(for: kind)
            return joined(first, step)
        }
    }
}

extension OwnRequestStop {
    // The reason is the row's, word for word, unless it quotes somebody. nil when a step of the
    // writes has its own record. fromRound: the change came from the turn of a round, so you may
    // not have asked for it.
    func record(for pr: PRKey, fromRound: Bool) -> LogRecord? {
        let fault: LogFault?
        var severity = LogSeverity.error
        var (why, cause) = (Optional(message), Cause?.none)
        switch self {
        case .badFile: fault = .agent
        case .noWorktree: fault = .outside
        case .notSaved: fault = .bifrost
        case .conflictMerge: (fault, severity) = (nil, .warning)
        case .wrote(let failure):
            guard !failure.isWrittenDown else { return nil }
            cause = failure.cause
            fault = cause?.fault
            // The PR closed for example, which nobody has to put right.
            if cause == nil { severity = .info }
            if case .ownWaits = failure { severity = .warning }
            if failure.quotesOthers { why = cause?.why }
        }
        let change =
            fromRound
            ? "a change that Huginn made while it worked on" : "the change you asked for on"
        return LogRecord(
            .writes(of: .ownRequest, pr), severity, fault: fault,
            "Bifrost didn't push \(change) \(pr.text).", why: why, detail: cause?.detail,
            said: cause?.said)
    }
}

// Whose writes an outbox holds.
enum WritesOwner {
    case round, apply, ownRequest

    init(_ outbox: Outbox) {
        self = outbox.own ? .ownRequest : outbox.applying ? .apply : .round
    }
}

// What stopped the writes of an outbox (RoundWrites), where the line of git or of GitHub is still
// at hand. The failure that the round ends with then has no record of its own.
enum WritesFailure {
    // git couldn't make the commit, with its line.
    case commit(String)
    // git couldn't move a commit back that somebody's edit got into.
    case commitStays
    // Files of the fix changed after the agent's turn, so nothing was committed.
    case edited([String])
    // git couldn't keep a fix for its card, with its line.
    case notKept(String)
    case push(PushRefusal)
    case read(GitHubError)
    case write(GitHubError)

    func record(of owner: WritesOwner, _ pr: PRKey) -> LogRecord {
        let isOwn = owner == .ownRequest
        let fix = isOwn ? "the change you asked for on \(pr.text)" : "Huginn's fix on \(pr.text)"
        let ask = Self.askAgain(.again)
        let whole = LogTask.writes(of: owner, pr)
        func made(
            _ cause: Cause, _ text: String, next: String?, severity: LogSeverity = .error,
            task: LogTask? = nil
        ) -> LogRecord {
            LogRecord(
                task ?? (isOwn ? whole : .sendingFix(pr)), severity, fault: cause.fault, text,
                why: cause.why, next: next, detail: cause.detail)
        }
        switch self {
        case .commit(let line):
            return made(
                Cause(line: line), "Bifrost couldn't commit \(fix).",
                next: isOwn ? ask : RoundFailure.fixNotCommitted(nil).advice(for: .request))
        case .commitStays:
            return made(
                Cause(.outside, "git couldn't move the commit back."),
                "Bifrost couldn't commit \(fix).",
                next: isOwn ? ask : RoundFailure.commitFailed.advice(for: .request))
        case .edited(let files):
            var cause = Cause(nil, "A file of it changed before Bifrost could commit it.")
            cause.detail = files.prefix(3).joined(separator: ", ")
            // An own request goes again by itself, with the files as they are then.
            return made(
                cause, "Bifrost didn't commit \(fix).",
                next: isOwn
                    ? "Bifrost will send it at the end of the next turn."
                    : RoundFailure.fixHadEdits.advice(for: .request),
                severity: isOwn ? .warning : .error)
        case .notKept(let line):
            return made(
                Cause(line: line), "Bifrost couldn't save \(fix).",
                next: "Choose Try again, or handle that comment yourself.")
        case .push(let refusal):
            let next: String?
            switch refusal {
            case .unknown:
                return made(
                    Cause(refusal), "Bifrost can't tell whether \(fix) reached GitHub.",
                    next: RoundFailure.pushFailed(refusal).advice(for: .request))
            // It stays for Try again.
            case .git: next = Self.tryAgain(refusal.next)
            // The others would stop the same way each time, so your own change goes back to the
            // copy and any other fix waits on its card.
            default:
                next = isOwn
                    ? Self.askAgain(refusal.next)
                    : refusal.next.sentence(for: .request, action: "Apply")
            }
            return made(
                Cause(refusal), "Bifrost couldn't push \(fix).", next: joined(refusal.cure, next))
        case .read(let error):
            return made(
                Cause(error), "Bifrost couldn't read \(pr.text) on GitHub.",
                next: Self.next(error, owner), task: whole)
        case .write(let error):
            return made(
                Cause(error), "GitHub stopped the updates of \(pr.text).",
                next: Self.next(error, owner), task: whole)
        }
    }

    // An error that comes again each time drops the rest of the writes (OutboxRules.lasts), and
    // after any other one they wait for Try again.
    private static func next(_ error: GitHubError, _ owner: WritesOwner) -> String? {
        let step = error.next
        let next =
            switch owner {
            case _ where !OutboxRules.lasts(error): tryAgain(step)
            case .round: step.sentence(for: .request)
            case .apply: step.sentence(for: .request, action: "Apply")
            case .ownRequest: askAgain(step)
            }
        return joined(error.cure, next)
    }

    // It looks for each write on GitHub first, so it's the way on for every step.
    private static func tryAgain(_ step: NextStep) -> String? {
        let step = step == .onGitHub || step == .byHand ? .again : step
        return step.sentence(for: .request, action: "Try again")
    }

    private static func askAgain(_ step: NextStep) -> String {
        step == .afterChange
            ? "Ask Huginn in its session to try again once that's sorted."
            : "Ask Huginn in its session to try again."
    }
}

extension CIStop {
    // The record of a round that a poll starts again by itself, so there's nothing to do about it.
    func retryRecord(for pr: PRKey) -> LogRecord? {
        guard var record = record(for: pr) else { return nil }
        record.severity = .warning
        record.next = LogRecord.retrying
        return record
    }

    package func record(for pr: PRKey) -> LogRecord? {
        let task = LogTask.round(.ci, pr)
        func made(
            _ cause: Cause, _ text: String, next: String?, severity: LogSeverity = .error
        ) -> LogRecord {
            LogRecord(
                task, severity, fault: cause.fault, text, why: cause.why, next: next,
                detail: cause.detail)
        }
        let look = NextStep.onGitHub.sentence(for: .ci)
        switch self {
        // The agent did its part and CI still fails, so it's a question and not a failure.
        case .limits, .push(.moved), .push(.rewritten): return nil
        case .session(let failure): return failure.record(for: pr, kind: .ci)
        case .commit(let failure):
            let cause =
                switch failure {
                case .refused(let refusal): Cause(.bifrost, refusal.message)
                case .git(let line): Cause(line: line)
                case .uncommitFailed: Cause(.outside, "git couldn't move the commit back.")
                }
            return made(cause, "Bifrost couldn't commit the CI fix of \(pr.text).", next: advice)
        case .push(let refusal):
            if case .unknown = refusal {
                return made(
                    Cause(refusal),
                    "Bifrost can't tell whether the CI fix of \(pr.text) reached GitHub.",
                    next: joined(look, advice))
            }
            return made(
                Cause(refusal), "Bifrost couldn't push the CI fix of \(pr.text).",
                next: joined(refusal.cure, advice))
        case .rerun(let error) where error.writeMayHaveHappened:
            return made(
                Cause(error),
                "Bifrost can't tell whether GitHub re-ran the failed jobs of \(pr.text).",
                next: look)
        case .rerun(let error):
            return made(
                Cause(error), "Bifrost couldn't re-run the failed jobs of \(pr.text).",
                next: joined(error.cure, advice))
        case .unread(let line):
            return made(
                Cause(line: line),
                "Bifrost couldn't read its finished CI fix for \(pr.text).",
                next: "Bifrost will keep trying, or you can tell it what to try next.",
                severity: .warning)
        }
    }
}

extension ConflictFailure {
    // kept: the merge is still there, so Push merge is what goes on. shown: false when no row can
    // hold the reason, so a click that started nothing leaves a trace here.
    package func record(for pr: PRKey, kept: Bool = false, shown: Bool = true) -> LogRecord? {
        let task = LogTask.round(.conflict, pr)
        let couldNot = "Bifrost couldn't resolve the conflicts of \(pr.text)."
        let step = next.sentence(for: .conflict, action: kept ? "Push merge" : nil)
        let byHand = "Resolve them yourself."
        let orAgain = "Resolve them yourself, or choose Resolve conflicts to try again."
        func made(_ cause: Cause, _ text: String? = nil, next: String?) -> LogRecord {
            LogRecord(
                task, fault: cause.fault, text ?? couldNot, why: cause.why, next: next,
                detail: cause.detail)
        }
        switch self {
        case .noConflict, .notWorkedOut:
            if shown { return nil }
            return LogRecord(
                task, .info, fault: nil, "Bifrost didn't start on the conflicts of \(pr.text).",
                why: self == .noConflict
                    ? "The base branch merged without any."
                    : "GitHub hasn't worked out yet whether it still has conflicts.",
                next: step)
        case .session(let failure): return failure.record(for: pr, kind: .conflict)
        case .tooMany: return made(Cause(.bifrost, "More than 50 files have one."), next: byHand)
        case .notText:
            return made(
                Cause(.bifrost, "Some of them aren't plain text changes."), next: byHand)
        case .forbidden(let refusal), .commitRefused(let refusal):
            return made(Cause(.bifrost, refusal.message), next: byHand)
        // What the session said is only on the row, as it can hold text of the PR.
        case .claude:
            return made(
                Cause(.agent, "The session said that it can't resolve them."), next: orAgain)
        case .markersLeft:
            return made(
                Cause(.agent, "The session left conflict markers in a file."), next: step)
        case .otherFiles:
            return made(
                Cause(.agent, "The session changed files that had no conflict."), next: step)
        case .mayHold(let hit, _):
            return made(Cause(nil, "The merge may contain \(hit.words)."), next: orAgain)
        case .git(let line): return made(Cause(line: line), next: step)
        case .push(.moved), .push(.rewritten): return nil
        case .push(.unknown(let line)):
            return made(Cause(PushRefusal.unknown(line)), Self.unsure(pr), next: step)
        case .push(let refusal):
            return made(
                Cause(refusal), "Bifrost couldn't push the merge of \(pr.text).",
                next: joined(refusal.cure, step))
        case .notOnBranch:
            return made(
                Cause(nil, "It was removed, or it never got there."),
                "The merge Bifrost pushed to \(pr.text) isn't on the branch.",
                next: "Choose Push merge to push it.")
        case .maybePushed:
            return made(
                Cause(.outside, "Bifrost couldn't look on the branch."), Self.unsure(pr),
                next: "Choose Push merge to check again, and push it if it isn't there.")
        }
    }

    private static func unsure(_ pr: PRKey) -> String {
        "Bifrost can't tell whether the merge of \(pr.text) reached GitHub."
    }
}

// Whose it was, why in Bifrost's words, and the line of git or GitHub as it came. What Claude Code
// printed is said, so it never reaches the disk (LogRecord).
private struct Cause {
    var fault: LogFault?
    var why: String?
    var detail: String?
    var said: String?

    init(_ fault: LogFault?, _ why: String) {
        self.fault = fault
        self.why = why
    }

    // A step of git, of the disk or of the claude command. With nothing known, it's nobody's.
    init(_ reason: StepReason) {
        fault = reason.log.isEmpty ? nil : .outside
        why = reason.isQuoted ? nil : reason.words
        let line = reason.log.isEmpty || reason.log == why ? nil : reason.log
        if reason.isQuoted { said = line } else { detail = line }
    }

    init(line: String) { self.init(StepReason(line)) }

    init(_ error: GitHubError) {
        switch error {
        case .notInstalled: self.init(.outside, "Bifrost can't find GitHub CLI (gh).")
        case .notLoggedIn: self.init(.outside, "GitHub CLI (gh) isn't logged in.")
        case .notSent: self.init(.bifrost, error.message)
        case .readOnly: self.init(.setting, error.message)
        case .timedOut, .badAnswer: self.init(.outside, error.message)
        case .refused(let line):
            self.init(.outside, GitHubError.refused("").message)
            detail = line.isEmpty ? nil : line
        case .unknownOutcome(let line):
            self.init(.outside, GitHubError.unknownOutcome("").message)
            detail = line.isEmpty ? nil : line
        }
    }

    init(_ refusal: PushRefusal) {
        switch refusal {
        case .target: self.init(.bifrost, "Bifrost won't push to this branch.")
        case .fork: self.init(.bifrost, "It comes from a fork, where Bifrost can't push.")
        case .rewritten: self.init(.outside, "Someone rewrote the branch in the meantime.")
        case .conflict: self.init(.outside, "Someone else changed the same files.")
        case .moved: self.init(.outside, "The branch kept changing while Bifrost pushed.")
        case .deleted(madeAgain: false): self.init(.outside, "The branch is gone from GitHub.")
        case .deleted(madeAgain: true):
            self.init(
                .outside, "The branch was deleted during the push, so the push made it again.")
        case .tooLarge:
            self.init(.setting, "It's over 4 MB, too large for a commit that GitHub signs.")
        case .fileMode:
            self.init(
                .setting,
                "It changes a link or an executable file, which a commit that GitHub signs can't "
                    + "keep.")
        case .refused: self.init(.outside, "GitHub didn't accept it.")
        case .workflowScope:
            self.init(.outside, "Your GitHub login can't push workflow changes.")
        case .git(let line): self.init(line: line)
        case .unknown: self.init(.outside, "The push ended without a clear answer.")
        }
        detail = refusal.detail
    }
}

extension GitHubError {
    fileprivate var cure: String? {
        switch self {
        case .notInstalled:
            "Install it with Homebrew (brew install gh), and log in with gh auth login -s workflow."
        case .notLoggedIn: "Run gh auth login -s workflow in a terminal."
        default: nil
        }
    }
}

extension PushRefusal {
    fileprivate var cure: String? {
        switch self {
        case .workflowScope: "Run \(Self.refreshCommand) in a terminal."
        case .tooLarge, .fileMode:
            "Turn off Sign commits through GitHub, or make the change yourself."
        default: nil
        }
    }
}

private func joined(_ one: String?, _ other: String?) -> String? {
    let both = [one, other].compactMap { $0 }
    return both.isEmpty ? nil : both.joined(separator: " ")
}
