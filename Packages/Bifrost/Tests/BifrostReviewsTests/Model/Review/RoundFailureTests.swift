// The texts of a failed review round or request round (docs/behaviour/reviews.md, "Review
// rounds" and "Request rounds").
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("the texts of a failed round", .testTimeLimit)
struct RoundFailureTests {
    // A round that an older Bifrost left posting may have a draft on GitHub, so it never asks for
    // Try again and never says that nothing was posted.
    @Test func aRoundThatMayHavePostedSendsTheUserToGitHub() {
        let text = RoundFailure.closedWhilePosting.message
        #expect(!text.contains("Try again") && !text.contains("Nothing was posted"))
        #expect(text.contains("GitHub"))
        #expect(RoundFailure.badResult(ResultRefusal("the why field is empty")).message.contains(
            "(the why field is empty)"))
    }

    // Trying again can't help while the path stays as it is, so each kind of round says why.
    @Test func aHomeThatStaysOpenSaysWhy() {
        let text = RoundFailure.homeStaysOpen.message
        #expect(text.contains("home folder") && !text.contains("Try again"))
        expectEqual(RoundFailure.homeStaysOpen.message(for: .request), text)
        expectEqual(ConflictFailure.session(.homeStaysOpen).message, text)
    }

    // A request round has its own texts for the failures that both kinds share: each one says
    // that Bifrost posted nothing, and names Claude rather than a review. The texts of a review
    // round stay.
    @Test func aRequestRoundHasItsOwnTexts() {
        let shared: [RoundFailure] = [
            .stopped, .sessionEnded, .timeout, .noResult,
            .badResult(ResultRefusal("a missing item")), .blocked,
            .prepareFailed(.unknown), .inputFailed(.unknown), .startFailed(.unknown),
        ]
        for failure in shared {
            let text = failure.message(for: .request)
            #expect(text != failure.message, "\(failure)")
            #expect(text.contains("posted nothing"), "\(failure)")
            #expect(!text.contains("review"), "\(failure)")
            expectEqual(failure.message(for: .review), failure.message)
        }
        expectEqual(
            RoundFailure.badResult(ResultRefusal("a missing item")).message(for: .request),
            "Huginn wrote a result Bifrost couldn't use (a missing item), so Bifrost "
                + "posted nothing. Choose Try again.")
        // A request session that asks for approval (a write to a settings, git or tool file
        // under --restricted) gets a reason that says so.
        #expect(RoundFailure.blocked.message(for: .request).contains("approval"))
        expectEqual(RoundFailure.fork.message, RowText.forkReason)
        // The session of the PR was busy for busyWait: the round did not start.
        expectEqual(
            RoundFailure.sessionBusy.message(for: .request),
            "A session is still working in Bifrost's copy of this pull request, so "
                + "Huginn didn't start. Choose Try again when it's finished.")
        #expect(!RoundFailure.endFailed.message(for: .request).contains("Nothing was posted"))
    }

    // The row says why when Bifrost has words for it, and the general sentence alone when it
    // hasn't: a line of git with a path never shows there. The Event log gets the line as its
    // detail, and what to do from the same rule as the row.
    @Test func aStepThatFailedSaysWhyWhenThereAreWordsForIt() throws {
        let pr = try ReviewData.pr()
        let line = "git fetch failed: fatal: unable to access 'https://github.com/': Could not "
            + "resolve host: github.com"
        let known = RoundFailure.prepareFailed(StepReason(line))
        expectEqual(
            known.message(for: .request),
            "Bifrost couldn't get this pull request ready for Huginn, so it posted "
                + "nothing. GitHub couldn't be reached. Choose Try again.")
        #expect(known.message.contains("ready for a review. GitHub couldn't be reached. Nothing"))
        // A download that stalled, which the next try can get through.
        let stalled = StepReason("error: RPC failed; curl 28 Operation too slow.")
        #expect(stalled.words == "GitHub couldn't be reached." && stalled.passes)
        for line in [RepoGit.noIdentity, RepoGit.tooOld + "."] {
            let toSet = RoundFailure.prepareFailed(StepReason(RepoError.prepareFailed + line))
            #expect(toSet.message(for: .request).contains(line))
        }
        expectEqual(
            known.record(for: pr, kind: .request),
            LogRecord(
                .round(.request, pr), fault: .outside,
                "Huginn's work on the comments of \(pr.text) failed.",
                why: "GitHub couldn't be reached.", next: "Choose Try again.", detail: line))
        let odd = RoundFailure.prepareFailed(StepReason("fatal: bad object /Users/user-a/x"))
        expectEqual(odd.message, RoundFailure.prepareFailed(.unknown).message)
        let oddRecord = odd.record(for: pr, kind: .review)
        #expect(oddRecord?.why == nil && oddRecord?.detail == "fatal: bad object ~/x")
        // With nothing known, the record says neither why nor whose it was.
        let unknown = RoundFailure.startFailed(.unknown).record(for: pr, kind: .ci)
        expectEqual(unknown?.text, "Bifrost couldn't fix the failed checks of \(pr.text).")
        #expect(unknown?.fault == nil && unknown?.why == nil && unknown?.detail == nil)
        // What Claude Code wrote changes each time, so it's the detail and not the reason.
        let said = RoundFailure.startFailed(StepReason(.claudeReported("No such model.")))
        let saidRecord = said.record(for: pr, kind: .review)
        #expect(saidRecord?.why == nil && saidRecord?.detail?.contains("No such model.") == true)
        expectEqual(saidRecord?.keepsDetailInMemory, true)
        expectEqual(oddRecord?.keepsDetailInMemory, false)
    }

    // The writes that failed have a record already (WritesFailure), so an own request or an Apply
    // that ends on one doesn't get a second row. Any other end has one, in the words of its row.
    @Test func oneFailureOfTheWritesIsOneRow() throws {
        let pr = try ReviewData.pr()
        let written: [RoundFailure] = [
            .commitFailed, .writesStopped(done: 0, total: 2, .timedOut),
            .writesRefused(done: 0, total: 2, .refused("no")), .pushFailed(.git("fatal: x")),
            .pushFailed(.refused("protected")), .pushFailed(.unknown("timeout")),
        ]
        for failure in written {
            #expect(
                OwnRequestStop.wrote(failure).record(for: pr, fromRound: false) == nil,
                "\(failure)")
            #expect(failure.heldRecord(for: pr) == nil, "\(failure)")
        }
        let stops: [(OwnRequestStop, LogSeverity)] = [
            (.badFile(ResultRefusal("an unknown field")), .error), (.noWorktree, .error),
            (.notSaved, .error), (.conflictMerge, .warning), (.wrote(.fork), .error),
            (.wrote(.pushFailed(.conflict)), .error), (.wrote(.pushFailed(.unknown(""))), .error),
            (.wrote(.prClosed), .info), (.wrote(.ownWaits(.token)), .warning),
            (.wrote(.ownWaits(nil)), .warning),
        ]
        for (stop, severity) in stops {
            let record = try #require(stop.record(for: pr, fromRound: false), "\(stop)")
            #expect(record.why == stop.message && record.severity == severity, "\(stop)")
            expectEqual(record.text, "Bifrost didn't push the change you asked for on \(pr.text).")
            // The push that goes later ends the row.
            expectEqual(record.task, .writes(of: .ownRequest, pr))
        }
        expectEqual(
            OwnRequestStop.notSaved.record(for: pr, fromRound: true)?.text,
            "Bifrost didn't push a change that Huginn made while it worked on "
                + "\(pr.text).")
        let held = try #require(RoundFailure.pushFailed(.unknown("")).heldRecord(for: pr))
        #expect(held.why == ProposalTexts.notOnBranch && held.severity == .warning)
        expectEqual(held.text, "Bifrost didn't go on with what you applied on \(pr.text).")
        expectEqual(RoundFailure.alreadyResolved.heldRecord(for: pr)?.severity, .info)
    }

    // The card of an Apply that sent nothing. It quotes the first line of a comment that says
    // something.
    @Test func aClickThatSentNothingSaysWhatHappened() throws {
        let comment = try Rows.comment(
            "PRRC_Q", by: Rows.person("user-b"),
            body: "\nWhat about the old rows?\nThey matter.")
        let texts: [(RoundFailure, String)] = [
            (.alreadyResolved, "This conversation is already resolved, so nothing was sent."),
            (.commentGone, "This comment isn't on GitHub any more, so nothing was sent."),
            (
                .newComment(comment, isYours: false, isEdit: false),
                "user-b has commented here since this was written: “What about the old rows?” "
                    + "Check it still fits, then try again."
            ),
            (
                .newComment(comment, isYours: false, isEdit: true),
                "user-b has changed their comment here since this was written: “What about the "
                    + "old rows?” Check it still fits, then try again."
            ),
        ]
        for (failure, text) in texts { expectEqual(failure.message(for: .request), text) }
    }

    // A change that isn't on the branch says so before the agent's own line, and only once.
    @Test func aChangeThatIsntOnTheBranchKeepsItsLine() {
        let text =
            "This isn't on the branch now, and Bifrost can't tell whether it was removed or never "
            + "got there. It's accurate."
        expectEqual(ProposalTexts.notOnBranch("It's accurate."), text)
        expectEqual(ProposalTexts.notOnBranch(text), text)
    }

    // The card can quote a comment, GitHub, git or Claude Code. A record's reason stays on disk, so
    // it never does: a line of GitHub or git is the detail, and what Claude Code said isn't saved.
    @Test func noReasonOfARecordQuotesAnybody() throws {
        let (pr, words) = (try ReviewData.pr(), "the old rows")
        let author = Author(login: "user-b", isBot: false, association: .member)
        let comment = try Rows.comment("PRRC_Q", by: author, body: "Keep \(words).")
        let reasons = [
            (false, "Somebody has written in the conversation since."),
            (true, "Somebody has changed their comment in the conversation since."),
        ]
        for (isEdit, reason) in reasons {
            let failure = RoundFailure.newComment(comment, isYours: false, isEdit: isEdit)
            #expect(failure.message(for: .request).contains(words))
            let record = try #require(failure.heldRecord(for: pr))
            expectEqual(record.why, reason)
            #expect(record.detail == nil && record.severity == .info)
        }
        let quoting: [RoundFailure] = [
            .readFailed(.refused(words)), .prepareFailed(StepReason(words)),
            .inputFailed(StepReason(words)), .startFailed(StepReason(.claudeReported(words))),
        ]
        for failure in quoting {
            let records = [
                failure.heldRecord(for: pr),
                OwnRequestStop.wrote(failure).record(for: pr, fromRound: false),
            ]
            for record in records {
                let record = try #require(record, "\(failure)")
                #expect(record.why?.contains(words) != true, "\(failure)")
                expectEqual(record.detail?.contains(words), true, "\(failure)")
                let isSaid = if case .startFailed = failure { true } else { false }
                expectEqual(record.keepsDetailInMemory, isSaid, "\(failure)")
            }
        }
    }

    @Test(arguments: [
        ("fatal: could not read Username for 'https://github.com'", "git couldn't sign in"),
        ("remote: Repository not found.", "GitHub says the repository isn't there"),
        ("fatal: couldn't find remote ref refs/heads/x", "GitHub doesn't have one of its"),
        ("error: write: No space left on device", "The disk is full."),
        ("git took too long.", "git took too long."),
    ])
    func theFailuresAPersonCanActOnHaveWords(line: String, start: String) throws {
        #expect(try #require(StepReason(line).words).hasPrefix(start))
    }

    // Each secret goes before the reason reaches the row or a log, and a long one is cut.
    @Test func aReasonIsOneLineWithNoSecret() {
        let token = "ghp_" + String(repeating: "A", count: 24)
        let reason = StepReason(.claudeReported("No such model.\n  key \(token)"))
        expectEqual(reason.log, "Claude Code reported a problem: No such model. key ***")
        expectEqual(reason.words, reason.log + ".")
        #expect(StepReason(.claudeExited(code: 1)).words == nil)
        expectEqual(StepReason(String(repeating: "x", count: 900)).log.count, StepReason.max)
    }

    // What isn't a failure writes no line, and neither does what somebody wrote on the PR or a
    // step that wrote its own.
    @Test func aQuietEndHasNoLine() throws {
        let pr = try ReviewData.pr()
        let quiet: [RoundFailure] = [
            .stopped, .stoppedAfterEarlierWrites, .prClosed, .ciFailing, .alreadyResolved,
            .changesNotOnGitHub, .pushFailed(.git("fatal: x")), .fixHadEdits,
            .writesStopped(done: 1, total: 2, .timedOut),
        ]
        for failure in quiet {
            #expect(failure.record(for: pr, kind: .request) == nil, "\(failure)")
        }
    }

    // The row and the Event log never say two different things to do.
    @Test func theRecordSaysWhatTheRowSaysToDo() throws {
        let pr = try ReviewData.pr()
        let failures: [RoundFailure] = [
            .timeout, .noResult, .sessionEnded, .sessionNeedsYou, .sessionFailed, .notSaved,
            .badResult(ResultRefusal("the version field is not 1")), .prChanged,
            .readFailed(.notLoggedIn), .readFailed(.timedOut), .readFailed(.refused("rate limit")),
            .prepareFailed(StepReason("error: write: No space left on device")),
            .startFailed(.unknown), .ownPending, .replyPending,
        ]
        for failure in failures {
            let next = try #require(failure.record(for: pr, kind: .request)?.next, "\(failure)")
            let row = failure.message(for: .request)
            let step = try #require(
                failure.next(for: .request).sentence(for: .request), "\(failure)")
            // The row can say why it's worth trying, as in "Choose Try again to start over."
            let same = String((next.hasSuffix(step) ? step : next).dropLast())
            #expect(row.contains(same), "\(failure)")
        }
        expectEqual(
            RoundFailure.readFailed(.notLoggedIn).record(for: pr, kind: .review)?.next,
            "Run gh auth login -s workflow in a terminal. Choose Review once that's sorted.")
        #expect(RoundFailure.homeStaysOpen.record(for: pr, kind: .request)?.next == nil)
    }

    // What stops the writes says what the row or the card offers for it: Try again while they wait,
    // Apply for a fix on its card, and the agent's session for a change of your own.
    @Test func whatStopsTheWritesSaysWhatToDo() throws {
        let pr = try ReviewData.pr()
        func next(_ failure: WritesFailure, _ owner: WritesOwner) -> String? {
            failure.record(of: owner, pr).next
        }
        let ask = "Ask Huginn in its session to try again"
        let scope = "Run \(PushRefusal.refreshCommand) in a terminal."
        let noScope = WritesFailure.push(.workflowScope("no workflow scope"))
        expectEqual(next(noScope, .round), scope + " Choose Apply once that's sorted.")
        expectEqual(next(noScope, .apply), next(noScope, .round))
        expectEqual(next(noScope, .ownRequest), scope + " \(ask) once that's sorted.")
        let full = WritesFailure.push(.git("error: No space left on device"))
        let unsure = PushRefusal.unknown("timeout")
        for owner in [WritesOwner.round, .apply, .ownRequest] {
            expectEqual(next(full, owner), "Choose Try again once that's sorted.")
            let advice = try #require(next(.push(unsure), owner))
            #expect(RoundFailure.pushFailed(unsure).message(for: .request).hasSuffix(advice))
            expectEqual(next(.read(.timedOut), owner), "Choose Try again.")
            expectEqual(next(.write(.refused("rate limit")), owner), "Choose Try again in a while.")
        }
        let refused = WritesFailure.write(.refused("Not Found"))
        expectEqual(next(refused, .round), "Choose Address comments once that's sorted.")
        expectEqual(next(refused, .apply), "Choose Apply once that's sorted.")
        expectEqual(next(.read(.refused("Not Found")), .ownRequest), ask + " once that's sorted.")
        expectEqual(next(.commit("fatal: x"), .ownRequest), ask + ".")
        // The row says the same after a file of the fix changed.
        let edited = WritesFailure.edited(["src/a.swift"])
        let advice = try #require(next(edited, .round))
        #expect(RoundFailure.fixHadEdits.message(for: .request).hasSuffix(advice))
        // Your own change goes again by itself, so nobody has to do anything.
        expectEqual(edited.record(of: .ownRequest, pr).severity, .warning)
    }

    // Try again only shows where the same again can work, and the text names what the row offers.
    @Test(arguments: [
        (RoundFailure.sessionEnded, NextStep.again), (.noResult, .again), (.timeout, .again),
        (.sessionFailed, .again), (.sessionNeedsYou, .afterChange),
        (.sessionBusy, .later), (.readFailed(.refused("API rate limit exceeded")), .later),
        (.readFailed(.refused("Not Found")), .afterChange),
        (.readFailed(.notLoggedIn), .afterChange),
        (.prepareFailed(StepReason("write: No space left on device")), .afterChange),
        (.startFailed(StepReason(.claudeNotFound)), .afterChange),
        (.prepareFailed(StepReason("fatal: couldn't find remote ref x")), .onGitHub),
        (.tooLarge, .onGitHub), (.homeStaysOpen, .byHand), (.blocked, .byHand),
    ])
    func eachFailureHasOneNextStep(failure: RoundFailure, step: NextStep) {
        expectEqual(failure.next(for: .request), step)
        let text = failure.message(for: .request)
        expectEqual(text.contains("Try again"), step.offersTryAgain, "\(text)")
        #expect(!step.offersTryAgain || !text.contains("Address comments"))
    }

    // A review names its own button.
    @Test func aReviewNamesReviewOnceTheReasonIsGone() {
        let text = RoundFailure.readFailed(.notLoggedIn).message
        #expect(text.hasSuffix(" Choose Review once that's sorted."))
        expectEqual(RoundFailure.blocked.next(for: .review), .again)
    }

    // A session that went has a text of its own, not the stop text.
    @Test func aSessionThatEndedIsNotAStop() {
        expectEqual(
            RoundFailure.sessionEnded.message(for: .request),
            "Huginn's session ended before it finished, so Bifrost posted nothing. "
                + "Choose Try again to start over.")
        #expect(!RoundFailure.sessionEnded.message.contains("You stopped"))
        #expect(RoundFailure.sessionEnded.message != RoundFailure.stopped.message)
    }

    // A conflict round keeps its failures in its mark (ConflictFailure). Only the safety net gives
    // it a reason of the row, which sends the user to Resolve conflicts, not to Address comments.
    @Test func aConflictRoundHasTheTextOfTheSafetyNet() {
        expectEqual(
            RoundFailure.changesNotOnGitHub.message(for: .conflict),
            "Bifrost's copy of this pull request has changes that aren't on GitHub yet, so "
                + "Bifrost didn't push a merge of the base branch. Ask Huginn in its session to "
                + "commit or undo them, then choose Resolve conflicts.")
        expectEqual(RoundFailure.stopped.message(for: .conflict), RoundFailure.stopped.message)
    }

    // A CI round keeps its failures in its CI question (CIStop). Only the safety net gives it a
    // reason of the row, which names the failed checks.
    @Test func aCIRoundHasTheTextOfTheSafetyNet() {
        expectEqual(
            RoundFailure.changesNotOnGitHub.message(for: .ci),
            "Bifrost's copy of this pull request has changes that aren't on GitHub yet, so "
                + "Huginn didn't start on the failed checks. Ask Huginn in its session to "
                + "commit or undo them.")
        expectEqual(RoundFailure.stopped.message(for: .ci), RoundFailure.stopped.message)
    }

    // The writes of a request round: a refusal before any write says that nothing was posted,
    // writes that stopped give the count and send the user to Try again, and a push that may
    // have landed never says that nothing was posted.
    @Test func theWritesOfARequestRoundSayWhatWent() {
        expectEqual(
            RoundFailure.commitRefused(.workflow).message(for: .request),
            "Bifrost didn't commit Huginn's fix. Bifrost won't commit a GitHub workflow "
                + "or action. Nothing was posted.")
        expectEqual(
            RoundFailure.writesStopped(done: 2, total: 5, .timedOut).message(for: .request),
            "GitHub stopped after 2 of 5 updates. GitHub didn't answer in time. Choose Try "
                + "again to send the rest.")
        // A limit of GitHub needs some time, and a sign-in comes before the rest.
        #expect(
            RoundFailure.writesStopped(done: 2, total: 5, .refused("API rate limit exceeded"))
                .message(for: .request).hasSuffix("Choose Try again in a while to send the rest."))
        #expect(
            RoundFailure.writesStopped(done: 2, total: 5, .notLoggedIn).message(for: .request)
                .hasSuffix("Then choose Try again to send the rest."))
        // A refusal that comes again in each run drops the rest, so the next round starts over.
        expectEqual(
            RoundFailure.writesRefused(done: 1, total: 3, .refused("Not allowed"))
                .message(for: .request),
            "GitHub stopped after 1 of 3 updates. GitHub refused the request: Not allowed. "
                + "Bifrost dropped the rest. Once that's sorted, choose Address comments to start "
                + "over.")
        #expect(PushRefusal.refused("").message.contains("protected"))
        // A stop of the user after the earlier writes says that they went.
        let stopped = RoundFailure.stoppedAfterEarlierWrites.message(for: .request)
        #expect(stopped.contains("sent the rest of the earlier updates"))
        #expect(!stopped.contains("posted nothing") && !stopped.contains("Nothing was posted"))
        for refusal in [PushRefusal.target, .fork, .tooLarge, .fileMode, .refused(""), .git("")] {
            #expect(RoundFailure.pushFailed(refusal).message.lowercased().contains("nothing"))
        }
        // A fix with no commit stays in the copy, and the row says why and what to do.
        let stayed = RoundFailure.fixNotCommitted(.link)
        #expect(stayed.waitsForYou && RoundFailure.fixNotCommitted(nil).waitsForYou)
        expectEqual(
            stayed.message(for: .request),
            "Bifrost couldn't commit Huginn's fix, but its files are still in Bifrost's "
                + "copy. Bifrost won't commit a link or anything that isn't a plain file. Replies "
                + "that need no fix went. Ask Huginn in its session to finish it, or discard "
                + "the changes.")
        #expect(
            RoundFailure.fixNotCommitted(nil).message.contains(ProposalTexts.eventLogDetails))
        for refusal in [PushRefusal.conflict, .rewritten, .moved] {
            #expect(refusal.message.contains("posted the other replies"), "\(refusal)")
        }
        #expect(!PushRefusal.unknown("").message.lowercased().contains("nothing"))
        #expect(PushRefusal.unknown("line").detail == "line" && PushRefusal.target.detail == nil)
    }
}
