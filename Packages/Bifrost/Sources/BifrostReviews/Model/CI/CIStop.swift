// Why a CI round ended with no fix, no re-run and no question of Claude (docs/behaviour/
// reviews.md, "My PRs"). A CI round never writes lastError: each stop becomes the CI question of
// the PR for the Proposals panel, so the user can tell Claude what to try next. The question names
// no path and holds no text of git: the Event log has the line of git or GitHub (record).
// An empty question is a quiet end (a branch that moved or that someone rewrote: the new head is
// a new chain). A re-run that GitHub may have made has no text that asks for a new try, because
// Bifrost never sends it again.
import BifrostFoundation

package enum CIStop: Error, Sendable, Equatable {
    // The chain has no fix and no re-run left (CIRule.step).
    case limits
    // The session of the round failed, or a step before or after it.
    case session(RoundFailure)
    // The fix commit did not go.
    case commit(FixCommitFailure)
    // The push of the fix did not go, or Bifrost can't tell.
    case push(PushRefusal)
    // A re-run write of the failed jobs failed.
    case rerun(GitHubError)
    // git couldn't read a finished fix at a start, so the question keeps it for the next poll
    // (CIQuestion.fix). The text is git's line.
    case unread(String)

    // The stop of a re-run that GitHub may have made, with no line (for example, Bifrost quit
    // during the writes).
    package static let unknownRerun = CIStop.rerun(.unknownOutcome(""))

    // The text of the CI question, or "" for a quiet end.
    package var question: String {
        let next = advice.map { " " + $0 } ?? ""
        switch self {
        case .limits:
            return "The agent has already made two fixes and Bifrost has re-run the failed jobs "
                + "once for this commit, but the checks still fail." + next
        case .session(let failure): return Self.question(failure, next)
        case .commit(.refused(let refusal)):
            return "Bifrost didn't commit the agent's fix: \(refusal.message)" + next
        case .commit(.git), .commit(.uncommitFailed):
            return "Bifrost couldn't commit the agent's fix, the Event log has the details." + next
        case .push(let refusal): return Self.question(refusal, next)
        case .rerun(let error) where error.writeMayHaveHappened:
            return "Bifrost can't tell whether GitHub re-ran the failed jobs, so check the pull "
                + "request there."
        case .rerun(let error):
            let line: String
            if case .refused(let text) = error { line = text } else { line = error.message }
            return "GitHub didn't re-run the failed jobs: \(Self.sentence(line))" + next
        case .unread:
            return "There's a finished fix for this, but git couldn't read it just now. Bifrost "
                + "will keep trying, or you can tell it what to try next."
        }
    }

    // The last sentence of the question, and what the Event log says to do.
    package var advice: String? {
        switch step {
        case nil: "Tell the agent what to try next, or fix it yourself."
        case .byHand?: "You'll need to fix them yourself."
        case let step?: step.sentence(for: .ci)
        }
    }

    // What a person can do when it was Bifrost that couldn't do its part, or a session that went
    // or left no result it can use: a hint for the agent changes nothing about that, so the card
    // asks for none. nil when the question is what the agent should try next.
    package var step: NextStep? {
        guard case .session(let failure) = self else { return nil }
        switch failure {
        case .stopped, .timeout, .blocked: return nil
        default: return failure.next(for: .ci)
        }
    }

    private static func question(_ failure: RoundFailure, _ next: String) -> String {
        switch failure {
        case .stopped: "You stopped the agent, so nothing was pushed." + next
        case .timeout:
            "The agent spent over 30 minutes on the failed checks, so Bifrost stopped it before "
                + "anything was pushed." + next
        case .noResult:
            "The agent finished without a result, so nothing was pushed. Its session may say "
                + "why." + next
        case .sessionNeedsYou:
            "The session needs something from you, such as a sign-in, so nothing was pushed. Open "
                + "it to see what." + next
        case .sessionFailed:
            "The session ran into an error, so nothing was pushed. Open it to see what happened."
                + next
        case .badResult(let refusal):
            "The agent wrote a result Bifrost couldn't use (\(refusal.message)), so nothing was "
                + "pushed." + next
        case .blocked:
            "The agent stopped to ask for approval, for example to change a settings, git or tool "
                + "file, so Bifrost stopped it before anything was pushed." + next
        case .sessionBusy:
            "A session is still working in Bifrost's copy of this pull request, so Bifrost didn't "
                + "start on the failed checks." + next
        case .readFailed(let error):
            "Bifrost couldn't read the failed checks from GitHub (\(Self.clause(error.message)))."
                + next
        case .sessionEnded:
            "The session ended partway through, so Bifrost didn't push anything." + next
        case .homeStaysOpen: failure.message
        // The round ended before its session, and no answer changes that.
        case .commitRefused(.repositoryWithSubmodule):
            "Bifrost can't fix these checks, because it never commits in a repository that has a "
                + "submodule. You'll need to fix them yourself."
        case .prepareFailed(let why), .inputFailed(let why), .startFailed(let why):
            "Bifrost couldn't get the agent started on the failed checks."
                + RoundFailure.said(why) + next
        default: "Bifrost couldn't get the agent started on the failed checks." + next
        }
    }

    private static func question(_ refusal: PushRefusal, _ next: String) -> String {
        let unsigned = ", so turn off Sign commits through GitHub or make the change yourself."
        if case .git(let line) = refusal, let why = StepReason.words(line) {
            return "Bifrost couldn't push the agent's fix. \(why)" + next
        }
        return switch refusal {
        case .moved, .rewritten: ""
        case .refused:
            "GitHub didn't accept the agent's fix, so the branch may be protected - the Event log "
                + "has GitHub's reason." + next
        case .workflowScope:
            "GitHub refused the agent's fix because it changes a workflow file and your GitHub "
                + "login can't push workflow changes, so run \(PushRefusal.refreshCommand) in a "
                + "terminal."
                + next
        case .git, .conflict:
            "Bifrost couldn't push the agent's fix, the Event log has the details." + next
        case .unknown:
            "Bifrost can't tell whether the agent's fix reached GitHub, so check the pull request "
                + "there." + next
        case .target, .fork: "Bifrost won't push to this branch." + next
        case .deleted: "This branch has been deleted from GitHub." + next
        case .tooLarge:
            "The agent's fix is over 4 MB, which is too large for a commit that GitHub signs"
                + unsigned
        case .fileMode:
            "The agent's fix changes a link or an executable file, which a commit that GitHub "
                + "signs can't keep" + unsigned
        }
    }

    // The line of GitHub as a sentence that ends in a full stop, with a general text for an empty
    // line.
    private static func sentence(_ line: String) -> String {
        let text = line.trimmed()
        if text.isEmpty { return "GitHub gave no reason." }
        return text.hasSuffix(".") ? text : text + "."
    }

    // The text with no full stop at its end, for a text in parentheses in a sentence.
    private static func clause(_ text: String) -> String {
        text.hasSuffix(".") ? String(text.dropLast()) : text
    }
}
