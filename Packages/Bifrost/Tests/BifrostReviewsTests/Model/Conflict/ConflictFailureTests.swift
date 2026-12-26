// The texts of a conflict round that put no merge on GitHub (docs/behaviour/reviews.md, "Merging
// the base branch"). The details of git and of the push go only to the Event log.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let again = " Choose Resolve conflicts to try again."

@Suite("the texts of a conflict failure", .testTimeLimit)
struct ConflictFailureTests {
    @Test func eachFailureHasItsText() {
        let texts: [(ConflictFailure, String)] = [
            (
                .noConflict,
                "Bifrost merged the base branch without any conflicts, so GitHub may not have "
                    + "caught up yet. Click Refresh, or choose Resolve conflicts to try again."
            ),
            (
                .tooMany,
                "This merge has conflicts in more than \(ConflictMerge.maxFiles) files, which is "
                    + "too many for Huginn. Resolve them yourself."
            ),
            (
                .notText,
                "Some of these conflicts aren't plain text changes (a file was deleted, renamed or "
                    + "is binary), so Huginn didn't try. Resolve them yourself."
            ),
            (
                .forbidden(.workflow),
                "A conflict is in a file Bifrost won't change. Bifrost won't commit a GitHub "
                    + "workflow or action. Resolve it yourself."
            ),
            (
                .forbidden(.repositoryWithSubmodule),
                "This repository has a submodule, and Bifrost won't commit in a repository with "
                    + "one, so Huginn didn't try. Resolve the conflicts yourself."
            ),
            (
                .claude("The two changes mean different things"),
                "Huginn couldn't resolve these conflicts: The two changes mean different "
                    + "things. Resolve them yourself, or choose Resolve conflicts to try again."
            ),
            (
                .claude("  Which name is right?\n"),
                "Huginn couldn't resolve these conflicts: Which name is right? Resolve them "
                    + "yourself, or choose Resolve conflicts to try again."
            ),
            (
                .claude(" "),
                "Huginn couldn't resolve these conflicts: Huginn gave no reason. Resolve "
                    + "them yourself, or choose Resolve conflicts to try again."
            ),
            (
                .markersLeft,
                "Huginn left conflict markers in a file, so Bifrost didn't push the "
                    + "merge." + again
            ),
            (
                .otherFiles,
                "Huginn changed files that weren't in conflict, so Bifrost didn't push the "
                    + "merge."
                    + again
            ),
            (
                .commitRefused(.tooLarge),
                "Bifrost didn't commit Huginn's merge. Bifrost won't commit a file over 1 MB. "
                    + "Resolve it yourself."
            ),
            (
                .git("fatal: bad object"),
                "Bifrost couldn't make the merge. The Event log has the details." + again
            ),
            (
                .notWorkedOut,
                "GitHub hasn't worked out yet whether this pull request still has conflicts. "
                    + "Choose Resolve conflicts to try again in a moment."
            ),
            (
                .mayHold(.token, path: "src/app.ts"),
                "Nothing was pushed, as the merge may contain a token in src/app.ts. Resolve it "
                    + "yourself, or choose Resolve conflicts to try again."
            ),
            // Bifrost couldn't read the lines of the merge, so there's no file to name.
            (
                .mayHold(.unread, path: ""),
                "Nothing was pushed, as the merge may contain something Bifrost couldn't check. "
                    + "Resolve it yourself, or choose Resolve conflicts to try again."
            ),
            (
                .notOnBranch,
                "This merge isn't on the branch now, and Bifrost can't tell whether it was "
                    + "removed or never got there. Choose Push merge to push it."
            ),
            (
                .maybePushed,
                "Bifrost couldn't tell whether this merge reached GitHub. Choose Push merge to "
                    + "check again, and push it if it isn't there."
            ),
        ]
        for (failure, text) in texts {
            expectEqual(failure.message, text, "\(failure)")
        }
    }

    // While the merge is still there, the next click is Push merge.
    @Test func aKeptMergeNamesItsOwnClick() {
        let push = ConflictFailure.push(.git("fatal: x"))
        #expect(push.message(kept: true).hasSuffix("Choose Push merge to try again."))
        #expect(push.message(kept: false) == push.message && push.message.hasSuffix(again))
        let scope = ConflictFailure.push(.workflowScope("x")).message(kept: true)
        #expect(scope.hasSuffix("in a terminal and then click Push merge."))
    }

    // What the same again can't get past says what comes first, or leaves it to the user.
    @Test func eachFailureHasItsNextStep() {
        expectEqual(ConflictFailure.markersLeft.next, .again)
        expectEqual(ConflictFailure.notWorkedOut.next, .later)
        expectEqual(ConflictFailure.tooMany.next, .byHand)
        expectEqual(ConflictFailure.push(.unknown("")).next, .onGitHub)
        let full = ConflictFailure.git("error: No space left on device")
        expectEqual(full.next, .afterChange)
        #expect(
            full.message.hasSuffix(
                "The disk is full. Choose Resolve conflicts once that's sorted."))
        #expect(full.message(kept: true).hasSuffix(" Choose Push merge once that's sorted."))
    }

    // The reason of Claude goes in the tip of the row as one line of at most 300 UTF-16 units.
    @Test func aLongOrMultiLineReasonIsOneShortLine() {
        let start = "Huginn couldn't resolve these conflicts: "
        let end = " Resolve them yourself, or choose Resolve conflicts to try again."
        let lines = ConflictFailure.claude("The names differ.\nOne side renamed it.\r\n\n  The end")
        expectEqual(lines.message, start + "The names differ. One side renamed it. The end." + end)
        let long = ConflictFailure.claude(String(repeating: "word ", count: 100)).message
        #expect(long.hasPrefix(start) && long.hasSuffix(end))
        let reason = String(long.dropFirst(start.count).dropLast(end.count))
        #expect(reason.utf16.count <= ConflictFailure.maxReason && reason.hasSuffix("d\u{2026}"))
        // One that just fits keeps its end.
        let fits = String(repeating: "w", count: ConflictFailure.maxReason - 1) + "."
        expectEqual(ConflictFailure.claude(fits).message, start + fits + end)
    }

    @Test func eachSessionFailureHasItsText() {
        let texts: [(RoundFailure, String)] = [
            (.stopped, "You stopped Huginn, so Bifrost pushed nothing." + again),
            (
                .sessionEnded,
                "Huginn's session ended before it finished, so Bifrost pushed nothing."
                    + again
            ),
            (
                .timeout,
                "Huginn took more than 30 minutes, so Bifrost stopped it and pushed nothing."
                    + again
            ),
            (.noResult, "Huginn finished without a result, so Bifrost pushed nothing." + again),
            (
                .badResult(ResultRefusal("files")),
                "Huginn wrote a result Bifrost couldn't use (files), so Bifrost pushed nothing."
                    + again
            ),
            (
                .blocked,
                "Huginn stopped to ask for approval, for example to change a settings, git or "
                    + "tool file, which it can't do here. Bifrost stopped it and pushed nothing."
            ),
            (
                .sessionBusy,
                "A session is still working in Bifrost's copy of this pull request, so Bifrost "
                    + "didn't start. Choose Resolve conflicts when it's finished."
            ),
            (
                .readFailed(.timedOut),
                "Bifrost couldn't load this pull request from GitHub. GitHub didn't answer in "
                    + "time." + again
            ),
            (
                .startFailed(.unknown),
                "Bifrost couldn't get Huginn started on these conflicts." + again
            ),
            (
                .prepareFailed(.unknown),
                "Bifrost couldn't get Huginn started on these conflicts." + again
            ),
        ]
        for (failure, text) in texts {
            expectEqual(ConflictFailure.session(failure).message, text, "\(failure)")
        }
    }

    // The Event log says why in each case but a quiet end, and never what the session wrote.
    @Test func theRecordsSayWhy() throws {
        let pr = try ReviewData.pr()
        expectEqual(
            ConflictFailure.session(.timeout).record(for: pr),
            LogRecord(
                .round(.conflict, pr), fault: .agent,
                "Bifrost couldn't resolve the conflicts of \(pr.text).",
                why: "The session took more than 30 minutes.",
                next: "Choose Resolve conflicts to try again."))
        let gaveUp = try #require(ConflictFailure.claude("Only you can pick.").record(for: pr))
        expectEqual(gaveUp.why, "The session said that it can't resolve them.")
        #expect(gaveUp.detail == nil && gaveUp.next?.hasPrefix("Resolve them yourself") == true)
        let odd = "fatal: bad object"
        expectEqual(ConflictFailure.git(odd).record(for: pr)?.detail, odd)
        // A merge that's kept goes on with Push merge, and one that may be there says so.
        let kept = ConflictFailure.push(.git("")).record(for: pr, kept: true)
        expectEqual(kept?.next, "Choose Push merge to try again.")
        let unsure = ConflictFailure.push(.unknown("")).record(for: pr, kept: true)
        expectEqual(unsure?.text.hasPrefix("Bifrost can't tell whether"), true)
        expectEqual(unsure?.next, "Look at the pull request on GitHub.")
        for quiet in [ConflictFailure.session(.stopped), .noConflict, .push(.moved)] {
            #expect(quiet.record(for: pr) == nil, "\(quiet)")
        }
        // A click that no row can answer leaves a trace, and nothing is broken.
        expectEqual(ConflictFailure.notWorkedOut.record(for: pr, shown: false)?.severity, .info)
        let offline = ConflictFailure.git("fatal: Could not resolve host: github.com")
        #expect(offline.message.hasPrefix("Bifrost couldn't make the merge. GitHub couldn't be"))
    }

    // A push that found new commits or a rewritten branch ends with no text: the new head makes
    // a new pair. The line of git or of GitHub goes only to the Event log.
    @Test func eachPushFailureHasItsText() throws {
        let texts: [(PushRefusal, String)] = [
            (.target, "Bifrost won't push to this branch, so it didn't push the merge."),
            (
                .refused("[remote rejected] protected"),
                "GitHub didn't accept the merge, so the branch may be protected. The Event log "
                    + "has GitHub's reason."
            ),
            (
                .workflowScope("[remote rejected] (workflow scope)"),
                "GitHub refused the merge because it changes a workflow file and your GitHub login "
                    + "can't push workflow changes, so run gh auth refresh -h github.com -s "
                    + "workflow in a terminal and then click Resolve conflicts."
            ),
            (
                .git("fatal: unable to access"),
                "Bifrost couldn't push the merge. The Event log has the details." + again
            ),
            (
                .unknown("timeout"),
                "Bifrost can't tell if the merge reached GitHub. Check the pull request on GitHub."
            ),
            (
                .deleted(madeAgain: false),
                "The branch is gone from GitHub, so Bifrost didn't push the merge."
            ),
            (.moved, ""), (.rewritten, ""),
        ]
        for (refusal, text) in texts {
            expectEqual(ConflictFailure.push(refusal).message, text, "\(refusal)")
        }
        let pr = try ReviewData.pr()
        let details: [(ConflictFailure, String?)] = [
            (.git("fatal: bad object"), "fatal: bad object"), (.push(.git("fatal: x")), "fatal: x"),
            (.git(""), nil), (.markersLeft, nil),
        ]
        for (failure, detail) in details {
            let record = try #require(failure.record(for: pr))
            expectEqual(record.detail, detail, "\(failure)")
        }
        let line = "fatal: secret/path"
        for failure in [ConflictFailure.git(line), .push(.git(line)), .push(.refused(line))] {
            #expect(!failure.message.contains("secret"))
        }
    }
}
