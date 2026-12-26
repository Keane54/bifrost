// The CI question of each way that a CI round stops (docs/behaviour/reviews.md, "My PRs"): the
// text of the card and the line for the Event log.
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("the CI question of a stop", .testTimeLimit)
struct CIStopTests {
    private static let next = " Tell Huginn what to try next, or fix it yourself."

    // The card asks for an instruction only where one can help. Elsewhere it has Try again, or
    // nothing where the same again fails each time.
    @Test func onlyAStopThatAHintCanChangeAsksForOne() {
        let asks: [CIStop] = [
            .limits, .session(.stopped), .session(.timeout), .session(.blocked),
            .commit(.refused(.workflow)), .push(.conflict), .rerun(.timedOut), .unread("x"),
        ]
        #expect(asks.allSatisfy { $0.step == nil })
        expectEqual(CIStop.session(.sessionEnded).step, .again)
        expectEqual(CIStop.session(.sessionBusy).step, .later)
        expectEqual(CIStop.session(.readFailed(.notLoggedIn)).step, .afterChange)
        expectEqual(CIStop.session(.homeStaysOpen).step, .byHand)
        let signIn = CIStop.session(.readFailed(.notLoggedIn)).question
        #expect(signIn.hasSuffix(" Choose Try again once that's sorted."))
    }

    // Each case of the stop has the text that the user chose (2026-11-25), exactly.
    @Test func eachCaseHasItsText() {
        let s = Self.next
        // Where it was Bifrost that couldn't, no hint for Claude helps, so the text asks for none.
        let again = " Choose Try again."
        let refusal = ResultRefusal("the reason field is empty")
        let pushed = ", so nothing was pushed." + s
        let unsigned = ", so turn off Sign commits through GitHub or make the change yourself."
        let unknownRerun =
            "Bifrost can't tell whether GitHub re-ran the failed jobs, so check the pull request "
            + "there."
        let expected: [(CIStop, String)] = [
            (
                .limits,
                "Huginn has already made two fixes and Bifrost has re-run the failed jobs once "
                    + "for this commit, but the checks still fail." + s
            ),
            (.session(.stopped), "You stopped Huginn" + pushed),
            (
                .session(.timeout),
                "Huginn spent over 30 minutes on the failed checks, so Bifrost stopped it "
                    + "before anything was pushed." + s
            ),
            (
                .session(.noResult),
                "Huginn finished without a result, so nothing was pushed. Its session may say "
                    + "why." + again
            ),
            (
                .session(.badResult(refusal)),
                "Huginn wrote a result Bifrost couldn't use (the reason field is empty), so "
                    + "nothing was pushed." + again
            ),
            (
                .session(.blocked),
                "Huginn stopped to ask for approval, for example to change a settings, git or "
                    + "tool file, so Bifrost stopped it before anything was pushed." + s
            ),
            (
                .session(.commitRefused(.repositoryWithSubmodule)),
                "Bifrost can't fix these checks, because it never commits in a repository that has "
                    + "a submodule. You'll need to fix them yourself."
            ),
            (
                .session(.sessionBusy),
                "A session is still working in Bifrost's copy of this pull request, so Bifrost "
                    + "didn't start on the failed checks. Choose Try again in a while."
            ),
            (
                .session(.readFailed(.timedOut)),
                "Bifrost couldn't read the failed checks from GitHub (GitHub didn't answer in "
                    + "time)." + again
            ),
            (
                .session(.readFailed(.unknownOutcome("connection reset"))),
                "Bifrost couldn't read the failed checks from GitHub (GitHub CLI (gh): connection "
                    + "reset)." + again
            ),
            (
                .session(.sessionEnded),
                "The session ended partway through, so Bifrost didn't push anything."
                    + again
            ),
            (
                .session(.prepareFailed(.unknown)),
                "Bifrost couldn't get Huginn started on the failed checks." + again
            ),
            (
                .session(.startFailed(StepReason("x", words: "The disk is full."))),
                "Bifrost couldn't get Huginn started on the failed checks. The disk is full."
                    + again
            ),
            (
                .session(.notSaved),
                "Bifrost couldn't get Huginn started on the failed checks." + again
            ),
            (
                .commit(.refused(.workflow)),
                "Bifrost didn't commit Huginn's fix: Bifrost won't commit a GitHub workflow or "
                    + "action." + s
            ),
            (
                .commit(.git("fatal: no index")),
                "Bifrost couldn't commit Huginn's fix, the Event log has the details." + s
            ),
            (
                .commit(.uncommitFailed),
                "Bifrost couldn't commit Huginn's fix, the Event log has the details." + s
            ),
            (
                .push(.refused("hook declined")),
                "GitHub didn't accept Huginn's fix, so the branch may be protected - the Event "
                    + "log has GitHub's reason." + s
            ),
            (
                .push(.workflowScope("refusing to allow an OAuth App without `workflow` scope")),
                "GitHub refused Huginn's fix because it changes a workflow file and your GitHub "
                    + "login can't push workflow changes, so run gh auth refresh -h github.com -s "
                    + "workflow in a terminal." + s
            ),
            (
                .push(.git("fatal: unable to access")),
                "Bifrost couldn't push Huginn's fix, the Event log has the details." + s
            ),
            (
                .push(.conflict),
                "Bifrost couldn't push Huginn's fix, the Event log has the details." + s
            ),
            (
                .push(.unknown("")),
                "Bifrost can't tell whether Huginn's fix reached GitHub, so check the pull "
                    + "request there." + s
            ),
            (.push(.target), "Bifrost won't push to this branch." + s),
            (.push(.fork), "Bifrost won't push to this branch." + s),
            (.push(.deleted(madeAgain: true)), "This branch has been deleted from GitHub." + s),
            (.push(.deleted(madeAgain: false)), "This branch has been deleted from GitHub." + s),
            (
                .push(.tooLarge),
                "Huginn's fix is over 4 MB, which is too large for a commit that GitHub signs"
                    + unsigned
            ),
            (
                .push(.fileMode),
                "Huginn's fix changes a link or an executable file, which a commit that GitHub "
                    + "signs can't keep" + unsigned
            ),
            (.push(.moved), ""),
            (.push(.rewritten), ""),
            (.rerun(.timedOut), unknownRerun),
            (.rerun(.unknownOutcome("Bad gateway")), unknownRerun),
            (.rerun(.badAnswer), unknownRerun),
            (CIStop.unknownRerun, unknownRerun),
            (
                .rerun(.refused("This workflow run is not done")),
                "GitHub didn't re-run the failed jobs: This workflow run is not done." + s
            ),
            (
                .rerun(.refused("The run is too old.")),
                "GitHub didn't re-run the failed jobs: The run is too old." + s
            ),
            (
                .rerun(.refused("  ")),
                "GitHub didn't re-run the failed jobs: GitHub gave no reason." + s
            ),
            (
                .rerun(.notLoggedIn),
                "GitHub didn't re-run the failed jobs: GitHub CLI (gh) isn't logged in. Run gh "
                    + "auth login -s workflow in a terminal, then click Refresh." + s
            ),
            (
                .unread("fatal: bad object"),
                "There's a finished fix for this, but git couldn't read it just now. Bifrost will "
                    + "keep trying, or you can tell it what to try next."
            ),
        ]
        for (stop, text) in expected {
            expectEqual(stop.question, text, "\(stop)")
        }
    }

    // The three that no stop of a round gives: a fix that's gone or was taken off, and one that git
    // never managed to read. Each says that no other fix comes by itself, and what starts one.
    @Test func aFixThatIsntMadeAgainSaysWhatStartsAnother() {
        let onPurpose = "taken off on purpose, so Bifrost won't make another one by itself. "
        let next = "Say what to try next to start one, or fix it yourself."
        expectEqual(
            ProposalTexts.ciFixTakenOff,
            "Bifrost already made a commit to go on top of this one, but it isn't on the branch "
                + "now. It may have been " + onPurpose + next)
        expectEqual(
            ProposalTexts.ciFixMayHaveGone,
            "Bifrost made a fix for this, but it isn't in its copy of the repository any more. It "
                + "may have been taken off the branch on purpose, so Bifrost won't make another "
                + "one by itself. " + next)
        expectEqual(
            ProposalTexts.ciFixUnreadable,
            "There's a finished fix for this, but git can't read it, so Bifrost has stopped "
                + "trying. Say what to try next to start another one, or fix it yourself.")
    }

    // The line of git or of GitHub is the detail of the record, never a part of the question or of
    // the reason, and the record says what the question says to do.
    @Test func theRecordHasTheLineOfGitOrOfGitHub() throws {
        let pr = try #require(PRKey(text: "Owner-A/Repo-A#7"))
        let s = "Tell Huginn what to try next, or fix it yourself."
        expectEqual(
            CIStop.push(.refused("hook declined")).record(for: pr),
            LogRecord(
                .round(.ci, pr), fault: .outside,
                "Bifrost couldn't push the CI fix of Owner-A/Repo-A#7.",
                why: "GitHub didn't accept it.", next: s, detail: "hook declined"))
        let lines: [(CIStop, String?)] = [
            (.push(.git("fatal: unable to access")), "fatal: unable to access"),
            (.push(.workflowScope("no workflow scope")), "no workflow scope"),
            (.push(.unknown("")), nil), (.push(.deleted(madeAgain: false)), nil),
            (.commit(.git("fatal: no index")), "fatal: no index"), (.commit(.git("")), nil),
            (.commit(.refused(.workflow)), nil), (.session(.timeout), nil),
            (.rerun(.refused("The run is too old.")), "The run is too old."),
            (.rerun(.timedOut), nil), (.rerun(.unknownOutcome("Bad gateway")), "Bad gateway"),
            (.unread("fatal: bad object"), "fatal: bad object"),
        ]
        for (stop, line) in lines {
            let record = try #require(stop.record(for: pr), "\(stop)")
            expectEqual(record.detail, line, "\(stop)")
            expectEqual(record.task, .round(.ci, pr))
            if let line { #expect(record.why?.contains(line) != true, "\(stop)") }
        }
        for stop in [CIStop.push(.refused("hook declined")), .commit(.git("fatal: no index"))] {
            #expect(!stop.question.contains("hook") && !stop.question.contains("fatal"))
        }
        expectEqual(CIStop.session(.sessionEnded).record(for: pr)?.next, "Choose Try again.")
        // A re-run that GitHub may have made is never offered again.
        expectEqual(
            CIStop.rerun(.timedOut).record(for: pr)?.next, "Look at the pull request on GitHub.")
        expectEqual(CIStop.unread("").record(for: pr)?.severity, .warning)
        for quiet in [CIStop.limits, .push(.moved), .push(.rewritten), .session(.stopped)] {
            #expect(quiet.record(for: pr) == nil, "\(quiet)")
        }
    }
}
