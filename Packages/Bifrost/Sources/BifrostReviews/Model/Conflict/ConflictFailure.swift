// Why a conflict round put no merge on GitHub (docs/behaviour/reviews.md, "Merging the base
// branch"). The row shows the message. A message holds no text of git, and a path only for
// mayHold, since the user has to know where to look: the Event log has the line of git or of the
// push (record). The end of a message goes by next.
import BifrostFoundation

package enum ConflictFailure: Error, Sendable, Equatable {
    // git merged the base branch with no conflict: GitHub may not have the new state yet.
    case noConflict
    // GitHub hadn't worked out whether the PR still has conflicts when the user chose Resolve
    // conflicts.
    case notWorkedOut
    // The merge has conflicts in more than MergeStart.maxFiles (50) files.
    case tooMany
    // A conflict is not a change of plain text: a file was deleted or renamed, or it is binary,
    // a link, a submodule or over 1 MiB, or it has no conflict markers.
    case notText
    // A file that has a conflict is a file that Bifrost does not commit (CommitFileRule, or
    // CommitFileCheck before the session: a filter attribute or a submodule in the repository).
    case forbidden(CommitFileRefusal)
    // Claude could not resolve the conflicts. The text is the reason of Claude.
    case claude(String)
    // A file of the merge still holds conflict markers.
    case markersLeft
    // The worktree or the merge changes a file that has no conflict.
    case otherFiles
    // A file of the merge breaks a rule of a commit.
    case commitRefused(CommitFileRefusal)
    // The outgoing check found something in a line of the merge that neither side had.
    case mayHold(OutgoingCheck.Hit, path: String)
    // A git command failed. The text is the line of git, for the Event log.
    case git(String)
    // The session of the round failed.
    case session(RoundFailure)
    // The merge did not go to GitHub, or Bifrost can't tell.
    case push(PushRefusal)
    // A quit cut off the push of the merge, which is kept for Push merge (ConflictMark.kept). It
    // isn't on the branch, so it never got there or somebody took it off again.
    case notOnBranch
    // The same, while Bifrost can't look on the branch, so the merge may be there.
    case maybePushed

    // What a person can do about it. The same two commits give the same conflicts, so what Bifrost
    // can't merge stays that way until a branch moves.
    package var next: NextStep {
        switch self {
        case .noConflict, .notWorkedOut: .later
        case .tooMany, .notText, .forbidden, .commitRefused: .byHand
        case .claude, .markersLeft, .otherFiles, .mayHold, .notOnBranch, .maybePushed: .again
        case .git(let line): StepReason(line).next
        case .session(let failure): failure.next(for: .conflict)
        case .push(let refusal): refusal.next
        }
    }

    // The text of the row. A push that found new commits on the branch, or a rewritten branch,
    // has no text: the round ends with no text, because the new head makes a new pair of the head
    // and the base.
    package var message: String { message(kept: false) }

    // True when the merge can be on the branch, or was there. After a clear refusal it never was.
    package var mayHaveLanded: Bool {
        switch self {
        case .notOnBranch, .maybePushed, .push(.unknown), .push(.deleted(madeAgain: true)): true
        default: false
        }
    }

    // kept: the merge is still there, so the next click pushes that one and resolves nothing.
    package func message(kept: Bool) -> String {
        let again = next.ending(for: .conflict, action: kept ? "Push merge" : nil)
        switch self {
        case .noConflict:
            return "Bifrost merged the base branch without any conflicts, so GitHub may not have "
                + "caught up yet. Click Refresh, or choose Resolve conflicts to try again."
        case .notWorkedOut:
            return "GitHub hasn't worked out yet whether this pull request still has conflicts. "
                + "Choose Resolve conflicts to try again in a moment."
        case .tooMany:
            return "This merge has conflicts in more than 50 files, which is too many for "
                + "Huginn. Resolve them yourself."
        case .notText:
            return "Some of these conflicts aren't plain text changes (a file was deleted, "
                + "renamed or is binary), so Huginn didn't try. Resolve them yourself."
        // A submodule refuses each commit in the repository, not a commit of one file.
        case .forbidden(.repositoryWithSubmodule):
            return "This repository has a submodule, and Bifrost won't commit in a repository "
                + "with one, so Huginn didn't try. Resolve the conflicts yourself."
        case .forbidden(let refusal):
            return "A conflict is in a file Bifrost won't change. \(refusal.message) Resolve it "
                + "yourself."
        case .claude(let reason):
            return "Huginn couldn't resolve these conflicts: \(Self.sentence(reason)) Resolve "
                + "them yourself, or choose Resolve conflicts to try again."
        case .markersLeft:
            return "Huginn left conflict markers in a file, so Bifrost didn't push the merge."
                + again
        case .otherFiles:
            return "Huginn changed files that weren't in conflict, so Bifrost didn't push the "
                + "merge." + again
        case .commitRefused(let refusal):
            return "Bifrost didn't commit Huginn's merge. \(refusal.message) Resolve it "
                + "yourself."
        case .mayHold(let hit, let path):
            let place = path.isEmpty ? "" : " in \(ProposalTexts.ciPath(path))"
            return "Nothing was pushed, as the merge may contain \(hit.words)\(place). Resolve it "
                + "yourself, or choose Resolve conflicts to try again."
        case .git(let line):
            let why = StepReason.words(line) ?? "The Event log has the details."
            return "Bifrost couldn't make the merge. \(why)" + again
        case .session(let failure): return Self.message(failure, again)
        case .push(let refusal): return Self.message(refusal, kept: kept, again)
        case .notOnBranch:
            return "This merge isn't on the branch now, and Bifrost can't tell whether it was "
                + "removed or never got there. Choose Push merge to push it."
        case .maybePushed:
            return "Bifrost couldn't tell whether this merge reached GitHub. Choose Push merge to "
                + "check again, and push it if it isn't there."
        }
    }

    private static func message(_ failure: RoundFailure, _ again: String) -> String {
        switch failure {
        case .stopped: "You stopped Huginn, so Bifrost pushed nothing." + again
        case .sessionEnded:
            "Huginn's session ended before it finished, so Bifrost pushed nothing." + again
        case .timeout:
            "Huginn took more than 30 minutes, so Bifrost stopped it and pushed nothing." + again
        case .noResult: "Huginn finished without a result, so Bifrost pushed nothing." + again
        case .sessionNeedsYou:
            "The session needs something from you, such as a sign-in, so nothing was pushed. Open "
                + "it to see what." + again
        case .sessionFailed:
            "The session ran into an error, so nothing was pushed. Open it to see what happened."
                + again
        case .badResult(let refusal):
            "Huginn wrote a result Bifrost couldn't use (\(refusal.message)), so Bifrost pushed "
                + "nothing." + again
        case .blocked:
            "Huginn stopped to ask for approval, for example to change a settings, git or tool "
                + "file, which it can't do here. Bifrost stopped it and pushed nothing."
        case .sessionBusy:
            "A session is still working in Bifrost's copy of this pull request, so Bifrost didn't "
                + "start. Choose Resolve conflicts when it's finished."
        case .readFailed(let error):
            "Bifrost couldn't load this pull request from GitHub. \(error.message)" + again
        case .homeStaysOpen: failure.message
        case .prepareFailed(let why), .inputFailed(let why), .startFailed(let why):
            "Bifrost couldn't get Huginn started on these conflicts." + RoundFailure.said(why)
                + again
        default: "Bifrost couldn't get Huginn started on these conflicts." + again
        }
    }

    // A fork, a conflict and the refusals of a signed commit never come from the push of a
    // merge, so they get the text of the nearest case.
    private static func message(_ refusal: PushRefusal, kept: Bool, _ again: String) -> String {
        switch refusal {
        case .moved, .rewritten: ""
        case .target, .fork: "Bifrost won't push to this branch, so it didn't push the merge."
        case .refused:
            "GitHub didn't accept the merge, so the branch may be protected. The Event log has "
                + "GitHub's reason."
        case .workflowScope:
            "GitHub refused the merge because it changes a workflow file and your GitHub login "
                + "can't push workflow changes, so run \(PushRefusal.refreshCommand) in a "
                + "terminal and then click \(kept ? "Push merge" : "Resolve conflicts")."
        case .git(let line):
            "Bifrost couldn't push the merge. "
                + (StepReason.words(line) ?? "The Event log has the details.") + again
        case .conflict, .tooLarge, .fileMode:
            "Bifrost couldn't push the merge. The Event log has the details." + again
        case .unknown:
            "Bifrost can't tell if the merge reached GitHub. Check the pull request on GitHub."
        case .deleted: "The branch is gone from GitHub, so Bifrost didn't push the merge."
        }
    }

    // The reason of Claude as one line of at most maxReason UTF-16 units: each line break becomes
    // a space, and a longer reason is cut at a whole character with an ellipsis at its end. Then
    // it ends in a full stop, an exclamation mark, a question mark or the ellipsis. An empty
    // reason gets a general text.
    private static func sentence(_ reason: String) -> String {
        let text = reason.split(whereSeparator: \.isNewline).map { $0.trimmed() }
            .filter { !$0.isEmpty }.joined(separator: " ")
        if text.isEmpty { return "Huginn gave no reason." }
        if text.utf16.count > maxReason {
            return text.cut(utf16: maxReason - 1).trimmed() + "\u{2026}"
        }
        return [".", "!", "?"].contains { text.hasSuffix($0) } ? text : text + "."
    }

    // The most UTF-16 units of the reason of Claude in a message.
    package static let maxReason = 300
}
