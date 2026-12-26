// The Approve button (docs/behaviour/reviews.md, "Approve") on FakeGitHub: the fresh read before
// the write, the refusals, the one write of each kind of mark, and the progress of an approval on
// the manual clock. No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the Approve button", .testTimeLimit)
struct ApproveFlowTests {
    private func approve(_ f: FlowFixture) async -> ApproveRefusal? {
        do throws(ApproveRefusal) {
            try await f.approver.approve(f.pr, click: UserClick())
            return nil
        } catch {
            return error
        }
    }

    // The click reads the PR from GitHub first, and only then writes. A read that fails writes
    // nothing and says why; the Event log gets the line of GitHub.
    @Test func anApprovalReadsThePRAgainFirst() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.github.answers[DraftQueries.freshName] = .failure(.refused("Not Found"))
        await expectEqual(approve(f), .readFailed(.refused("Not Found")))
        #expect(f.reads == [DraftQueries.freshName] && f.written.isEmpty)
        expectEqual(f.lines.values.count, 1)
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        #expect(await approve(f) == nil)
        expectEqual(
            f.github.calls.suffix(2),
            [.read(DraftQueries.freshName), .write(write)])
        // The next poll shows the approval.
        expectEqual(f.polls.values.count, 1)
        #expect(f.writes.running.isEmpty)
        await f.end()
    }

    // A head that is not the reviewed commit refuses the approval and writes nothing.
    @Test func aMovedHeadRefusesTheApproval() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(head: try ReviewData.commit(ReviewData.oldHex), pending: .some(nil))
        await expectEqual(approve(f), .headMoved)
        #expect(f.written.isEmpty && f.polls.values.isEmpty)
        expectEqual(
            ApproveRefusal.headMoved.message,
            "This pull request changed after Huginn's review, so Bifrost didn't approve "
                + "it. It needs a new review.")
        await f.end()
    }

    // The user can't approve their own PR, or a closed one. Running or failing CI, an approval
    // of the head, and a pending review of the user each refuse too. None of them writes.
    @Test func anOwnPRIsRefused() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(author: FlowFixture.viewer.uppercased(), pending: .some(nil))
        await expectEqual(approve(f), .ownPR)
        f.answerFresh(state: "MERGED", pending: .some(nil))
        await expectEqual(approve(f), .closed)
        f.answerFresh(ci: "PENDING", pending: .some(nil))
        await expectEqual(approve(f), .ciRunning)
        f.answerFresh(ci: "FAILURE", pending: .some(nil))
        await expectEqual(approve(f), .ciFailing)
        f.answerFresh(
            pending: .some(nil),
            opinions: [.init(state: "APPROVED", commit: f.head, at: Rows.at(-5))])
        await expectEqual(approve(f), .alreadyApproved)
        f.answerFresh(pending: DraftAnswers.Pending(id: "PRR_mine", commit: f.head))
        await expectEqual(approve(f), .pendingReview)
        #expect(f.written.isEmpty)
        // Each one is in the Event log too, for when you've left the panel.
        expectEqual(f.lines.values.count, 6)
        expectEqual(ApproveRefusal.ownPR.message, "You can't approve your own pull request.")
        await f.end()
    }

    // Only a pass of the exact commit lets an approval go, whichever way it starts: Claude's
    // suggestion or a deleted draft.
    @Test(arguments: CIAnswer.allCases)
    func anApprovalNeedsAPassOfTheHead(_ ci: CIAnswer) async throws {
        let f = try await FlowFixture()
        let suggestion = f.findingsMark()
        let deleted = RecommendationMark(
            value: .comment, why: "", headSHA: f.head, reviewID: nil, at: Rows.at(-9),
            deleted: true, target: "main")
        f.github.answers[DraftQueries.freshName] = .success(try ci.fresh(f))
        for mark in [suggestion, deleted] {
            await f.setMark(mark)
            await expectEqual(approve(f), ci.refusal)
        }
        #expect(f.reads.count == 2 && f.written.isEmpty)
        await f.end()
    }

    // GitHub's pass only counts the checks that are there. A job that waits for another one shows
    // as a suite of GitHub Actions that isn't done, and a required check that nobody has reported
    // isn't in the list at all. Neither is a pass, and neither is an answer that can't tell.
    @Test(arguments: StillToCome.allCases)
    func aPassWithChecksStillToComeIsNotAPass(_ kind: StillToCome) async throws {
        let f = try await FlowFixture()
        f.github.answers[DraftQueries.freshName] = .success(kind.fresh(f))
        await f.setMark(f.findingsMark())
        await expectEqual(approve(f), kind.refusal)
        #expect(f.written.isEmpty)
        await f.end()
    }

    // Nothing about the test merge or a stack holds an approval back when it says nothing against
    // it: a pass, no checks there, no test merge once GitHub has settled it, or a stack for the
    // branch the PR is for.
    @Test(arguments: ["passed", "no checks", "none", "stack"])
    func aSettledTestMergeLetsAnApprovalGo(_ kind: String) async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        let fresh =
            switch kind {
            case "passed":
                DraftAnswers.fresh(
                    f.pr, head: f.head, testMerge: DraftAnswers.testMerge("SUCCESS"))
            case "none":
                DraftAnswers.fresh(
                    f.pr, head: f.head, mergeable: "CONFLICTING", testMerge: .null)
            case "stack":
                DraftAnswers.fresh(f.pr, head: f.head, stack: ["baseRefName": "main"])
            default: DraftAnswers.fresh(f.pr, head: f.head)
            }
        f.github.answers[DraftQueries.freshName] = .success(fresh)
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        #expect(await approve(f) == nil)
        expectEqual(f.written, [write])
        await f.end()
    }

    // A branch without rulesets can have null for its rules, and that holds nothing back. With an
    // error next to it, GitHub just didn't say.
    @Test(arguments: [false, true])
    func aBranchWithoutRulesetsCanBeApproved(_ failed: Bool) async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        var answer = try JSONDecoder().decode(
            [String: JSONValue].self,
            from: DraftAnswers.fresh(
                f.pr, head: f.head, required: ["refUpdateRule": .null, "rules": .null]))
        if failed {
            answer["errors"] = [
                [
                    "type": "FORBIDDEN", "message": "No access.",
                    "path": ["repository", "pullRequest", "baseRef", "rules"],
                ]
            ]
        }
        f.github.answers[DraftQueries.freshName] = .success(try JSONEncoder().encode(answer))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        let refusal = await approve(f)
        expectEqual(f.written, (failed ? [] : [write]))
        expectEqual(refusal, (failed ? .readFailed(.refused("No access.")) : nil))
        await f.end()
    }

    // A review of 1.7, which only had state.json, and one of the first build with a file per PR,
    // whose run had no base yet, still open with all that's in them. Nothing says what they were
    // compared with, so they don't approve.
    @Test(arguments: [false, true])
    func aReviewOfAnEarlierBuildStillOpens(_ hasFile: Bool) async throws {
        let folder = try TemporaryFolder()
        let layout = ReviewsLayout(
            folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory))
        let pr = try ReviewData.pr()
        let head = ReviewData.headHex
        func put(_ text: String, _ file: URL) throws {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try put(
            """
            {"version": 1, "autoFixConsent": false, "baseline": [], "ciConsent": null,
             "conflictConsent": null, "drafts": [], "fixFrom": 1794000000000, "hidden": {},
             "pauses": {}, "posted": [], "queue": [], "repos": {}, "requests": {},
             "setUpAt": null, "turnedOnAt": null, "voicePairs": [], "prs": {"\(pr.text)": {
              "actedAt": null, "checkedAt": null, "firstCopilotReview": null,
              "handleCopilot": false, "handleOlder": false, "handled": {}, "held": [],
              "lastError": null, "lastReviewedCommit": "\(head)", "outbox": null,
              "questions": {}, "request": null, "rerequested": {}, "review": null, "round": null,
              "recommendation": {
               "value": "approve", "why": "It works.", "headSha": "\(head)", "reviewId": null,
               "at": 1794310200000, "note": "The note.", "findings": [
                {"kind": "minor", "body": "A point.", "onDiff": false}]}}}}
            """, layout.stateFile)
        if hasFile {
            try put(
                """
                {"version": 1, "pr": "\(pr.text)", "runs": [{
                 "id": "r1", "commit": "\(head)", "at": 1794310200000, "verdict": "approve",
                 "reason": "It works.", "note": "The note.", "summary": "",
                 "editedSummary": "Mine.",
                 "findings": [{"id": "r1-0", "state": "included", "kind": "minor",
                  "body": "A point.", "onDiff": false, "edited": "My point."}]}]}
                """, layout.reviewFile(pr))
        }
        let f = try await FlowFixture(earlier: folder)
        f.answerFresh(pending: .some(nil))
        let mark = try #require(f.savedMark)
        let run = try #require(f.store.files[f.pr].run(of: mark))
        #expect(run.note == "The note." && run.currentSummary == (hasFile ? "Mine." : ""))
        expectEqual(run.findings.map(\.current.body), [hasFile ? "My point." : "A point."])
        await expectEqual(approve(f), .notWhole)
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // Other apps open a suite on each commit and may never report on it, so theirs says nothing.
    // A required check that has reported is in the list, by either name GitHub gives.
    @Test func aSuiteOfAnotherAppNeverHoldsAnApprovalBack() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        let status: JSONValue = [
            "__typename": "StatusContext", "context": "ci/build", "state": "SUCCESS",
            "targetUrl": .null,
        ]
        f.github.answers[DraftQueries.freshName] = .success(
            DraftAnswers.fresh(
                f.pr, head: f.head,
                checks: [DraftAnswers.job("lint", conclusion: "SUCCESS"), status],
                suites: DraftAnswers.suites([
                    DraftAnswers.suite("other-app", "QUEUED"),
                    DraftAnswers.suite("github-actions", "COMPLETED"),
                    DraftAnswers.suite(nil, "COMPLETED"),
                ]),
                required: DraftAnswers.required(protection: ["ci/build"], rulesets: ["lint"])))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        #expect(await approve(f) == nil)
        expectEqual(f.written, [write])
        await f.end()
    }

    // Each reason is short and says what to do, and links to GitHub, where there's more to see.
    @Test func eachReasonOfTheChecksSaysWhy() {
        expectEqual(
            ApproveRefusal.noChecks.message,
            "This commit has no check results, and Bifrost only approves when the checks "
                + "have passed. If the repository has no checks, approve on GitHub.")
        expectEqual(
            ApproveRefusal.checksBehind.message,
            "The checks haven't reported on the latest commit yet. Approve when they've "
                + "passed.")
        expectEqual(
            ApproveRefusal.checksUnread.message,
            "Bifrost can't read the checks of this commit, so it can't approve it. Try "
                + "again, or approve on GitHub.")
        expectEqual(
            ApproveRefusal.mergeUnsettled.message,
            "GitHub is still working out whether this pull request can be merged, and there "
                + "may be checks on the result. Try again in a moment.")
        expectEqual(
            ApproveRefusal.checksMissing(["deploy"]).message,
            "The checks have passed so far, but the required check deploy hasn't reported "
                + "yet. Approve when it has passed.")
        expectEqual(
            ApproveRefusal.checksMissing(["deploy", "lint"]).message,
            "The checks have passed so far, but 2 required checks haven't reported yet. "
                + "Approve when they have passed.")
        #expect(ApproveRefusal.checksMissing(["deploy"]).linksToGitHub)
        for ci in CIAnswer.allCases { #expect(ci.refusal.linksToGitHub) }
        #expect(ApproveRefusal.pendingReview.linksToGitHub)
        #expect(!ApproveRefusal.headMoved.linksToGitHub)
    }

    // With gh signed in to another account than the one of the last poll, the approval would go
    // out as somebody else, so nothing goes. GitHub ignores the case of a login.
    @Test func anotherAccountIsRefused() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(viewer: "user-b", pending: .some(nil))
        await expectEqual(approve(f), .otherAccount)
        #expect(f.written.isEmpty)
        f.answerFresh(
            viewer: FlowFixture.viewer.uppercased(), ci: "PENDING", pending: .some(nil))
        await expectEqual(approve(f), .ciRunning)
        expectEqual(
            ApproveRefusal.otherAccount.message,
            "The GitHub CLI is signed in to another account now, so Bifrost sent nothing. "
                + "Click Refresh, then try again.")
        await f.end()
    }

    // CI that starts again between two clicks stops the second one: nothing keeps an earlier pass,
    // and a refused approval isn't tried again when CI passes. It takes another click.
    @Test func anApprovalNeverGoesByItselfOnceCIPasses() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(ci: "PENDING", pending: .some(nil))
        await expectEqual(approve(f), .ciRunning)
        f.answerFresh(pending: .some(nil))
        #expect(f.written.isEmpty && f.writes.running.isEmpty)
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        #expect(await approve(f) == nil)
        expectEqual(f.written, [write])
        await f.end()
    }

    // GitHub can give an error next to a PR whose checks read as null. That isn't a commit with
    // no checks, and the approval stops at the error.
    @Test func anErrorNextToTheChecksStopsTheApproval() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        for ci in [nil, "SUCCESS"] {
            let data = DraftAnswers.fresh(f.pr, head: f.head, ci: ci)
            var answer = try #require(
                try JSONDecoder().decode(JSONValue.self, from: data).object)
            answer["errors"] = [["message": "Checks timed out."]]
            f.github.answers[DraftQueries.freshName] = .success(DraftAnswers.json(.object(answer)))
            await expectEqual(approve(f), .readFailed(.refused("Checks timed out.")))
        }
        #expect(f.written.isEmpty)
        await f.end()
    }

    // A review that GitHub saves in another state is not an approval, and the next poll shows
    // the truth.
    @Test func aReviewInAnotherStateIsNotAnApproval() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        #expect(await approve(f) == nil)
        expectEqual(f.written, [write])
        f.answerWrite(write, state: "COMMENTED")
        await expectEqual(approve(f), .notApproved)
        #expect(f.polls.values.count == 2 && f.written == [write, write])
        await f.end()
    }

    // Approve never submits a draft review: Claude's old Approve draft opens in the Review panel
    // (ReviewsPanelModel.approve). So a call for a mark with a draft reads nothing and writes
    // nothing, also when the draft is the pending review on the head, and so does a panel
    // approval of that mark.
    @Test func aMarkWithADraftIsNotApprovedByTheButton() async throws {
        let f = try await FlowFixture()
        let mark = try f.mark(.approve)
        await f.setMark(mark)
        f.answerFresh()
        await expectEqual(approve(f), .notSuggested)
        #expect(f.github.calls.isEmpty && f.polls.values.isEmpty)
        #expect(f.writes.progress(f.pr) == nil)
        await f.end()
    }

    // While a submission may have something on GitHub, Approve sends nothing until that's settled.
    // A click asks for a poll and says so. Then Approve works again.
    @Test func approveWaitsForThePollOfAnUnsureReview() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        let id = try #require(await f.leaveInDoubt().operations.first?.id)
        await expectEqual(approve(f), .waitsForPoll)
        #expect(f.github.calls.isEmpty && f.polls.values.count == 1)
        #expect(f.writes.progress(f.pr) == nil)
        expectEqual(
            ApproveRefusal.waitsForPoll.message,
            "Bifrost can't tell whether GitHub saved your review, so click Refresh to "
                + "check.")
        #expect(!ApproveRefusal.waitsForPoll.mayHaveApproved)
        // It isn't there, and you put it back into the draft.
        var done: [Bool] = []
        #expect(await f.store.files.save(f.pr) { done.append($0.settle(id, .missing)) })
        await expectEqual(approve(f), .waitsForPoll)
        #expect(await f.store.files.save(f.pr) { done.append($0.putBack()) })
        expectEqual(done, [true, true])
        #expect(await approve(f) == nil)
        expectEqual(f.written, [write])
        await f.end()
    }

    // A mark with no draft approves the reviewed commit with no text; a mark whose draft the user
    // deleted (in an older Bifrost) does the same. A mark that doesn't suggest Approve, or a round
    // that waits, reads nothing and writes nothing.
    @Test func withNoDraftTheReviewedCommitIsApproved() async throws {
        let f = try await FlowFixture()
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerFresh(pending: .some(nil))
        f.answerWrite(write, state: "APPROVED")
        await f.setMark(
            RecommendationMark(
                value: .comment, why: "", headSHA: f.head, reviewID: nil, at: Rows.at(-9),
                deleted: true, target: "main"))
        #expect(await approve(f) == nil)
        expectEqual(f.written, [write])
        await f.setMark(try f.mark(.comment))
        await expectEqual(approve(f), .notSuggested)
        await f.setMark(try f.mark(.approve, draft: false))
        let pr = f.pr
        await f.store.update {
            $0.queue.append(QueueEntry(pr: pr, kind: .review, at: Rows.at(-1)))
        }
        await expectEqual(approve(f), .notSuggested)
        #expect(f.reads.count == 1 && f.written == [write])
        await f.end()
    }

    // A write that GitHub can have made is never sent again by itself: the click says so, asks
    // for a poll and leaves the line of gh in the Event log. A refusal of GitHub says so too. A
    // plain approval does not make the PR wait for a poll: a second click reads the PR first.
    @Test func anUnknownResultIsNotSentAgain() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.github.answers[FakeGitHub.key(write)] = .failure(.unknownOutcome("HTTP 502"))
        await expectEqual(approve(f), .unknown)
        #expect(f.written == [write] && f.polls.values.count == 1)
        #expect(!f.writes.waitsForPoll(f.pr))
        f.github.answers[FakeGitHub.key(write)] = .failure(.refused("Can not approve"))
        await expectEqual(approve(f), .refusedByGitHub)
        #expect(f.written.count == 2 && f.polls.values.count == 1)
        expectEqual(f.lines.values.count, 2)
        expectEqual(
            ApproveRefusal.unknown.message,
            "Bifrost couldn't tell if GitHub saved your approval. Click Refresh to check.")
        // A closed store writes nothing.
        await ended(f.store.close())
        await expectEqual(approve(f), .notReady)
        expectEqual(f.written.count, 2)
        f.folder.remove()
    }

    // A call while an approval of the PR runs sends nothing: it waits for that approval and gives
    // its result, so Approve instead never reports an approval that didn't go.
    @Test func aSecondCallGivesTheResultOfTheRunningApproval() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.github.answers[FakeGitHub.key(write)] = .failure(.refused("Can not approve"))
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        let (approver, pr) = (f.approver, f.pr)
        let first = Task { () async -> ApproveRefusal? in
            do throws(ApproveRefusal) {
                try await approver.approve(pr, click: UserClick())
                return nil
            } catch {
                return error
            }
        }
        #expect(await gate.waitUntilHolding(1))
        expectEqual(f.writes.running, [f.pr])
        // The gate opens only once the second call waits.
        let opener = Task { gate.open() }
        await expectEqual(approve(f), .refusedByGitHub)
        await expectEqual(ended(first), .refusedByGitHub)
        await ended(opener)
        #expect(f.written == [write] && f.writes.running.isEmpty)
        await f.end()
    }

    // The progress of a click: approving while the write runs, then approved when GitHub
    // confirmed it, for the time of the hold and not less. At the end of the hold the progress
    // goes, and the rows build again one time.
    // After GitHub confirmed the approval, reviewedHere has the PR with its head until an answer
    // shows the approval. A PR with a new head and a PR that left the answer leave it too.
    @Test func aConfirmedApprovalStaysUntilAnAnswerShowsIt() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        var request = try Rows.pull(f.pr.text)
        request.headSHA = f.head.hex
        let behind = Rows.answer(toReview: [request])
        let approved = ConfirmedReview(.approve, head: f.head.hex)
        #expect(f.writes.reviewedHere(behind).isEmpty)
        try await f.approver.approve(f.pr, click: UserClick())
        expectEqual(f.writes.reviewedHere(behind), [f.pr: approved])
        expectEqual(f.writes.reviewedHere(behind), [f.pr: approved])
        // An answer that shows the approval: the polls decide from then on.
        var shown = request
        shown.viewerReviews = [
            ViewerOpinion(state: .approved, commit: f.head.hex, submittedAt: Rows.now)
        ]
        #expect(f.writes.reviewedHere(Rows.answer(toReview: [shown])).isEmpty)
        #expect(f.writes.reviewedHere(behind).isEmpty)
        // A new head.
        try await f.approver.approve(f.pr, click: UserClick())
        var moved = request
        moved.headSHA = ReviewData.oldHex
        #expect(f.writes.reviewedHere(Rows.answer(toReview: [moved])).isEmpty)
        // A PR that left the answer.
        try await f.approver.approve(f.pr, click: UserClick())
        #expect(f.writes.reviewedHere(Rows.answer()).isEmpty)
        await f.end()
    }

    // An older build could leave the review of one run without an answer. Nothing settles it any
    // more, so Approve keeps sending nothing, also after a restart. When GitHub had another review
    // of yours by then, it says to look there.
    @Test(arguments: [
        (.sent, .waitsForPoll), (.unsure, .waitsForPoll), (.differs, .unclear),
    ] as [(Submission.Operation.State, ApproveRefusal)])
    func aReviewAnOlderBuildLeftHoldsApprove(
        _ state: Submission.Operation.State, _ refusal: ApproveRefusal
    ) async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let left = await f.leaveInDoubt(run: "r1", state: state)
        let next = try await f.restart()
        expectEqual(await approve(next), refusal)
        #expect(next.github.calls.isEmpty)
        expectEqual(next.store.files[next.pr].submission, left)
        await next.end()
    }

    // A confirmed review goes to confirmedReview with GitHub's time for it and the For review PR
    // from the start of its write, even when a poll drops the request while the write runs. A
    // write of a PR that the last answer didn't list makes no mark.
    @Test func aConfirmedReviewGoesOutWithThePRFromTheStartOfItsWrite() async throws {
        let f = try await FlowFixture()
        let writes = f.writes
        let request = try Rows.pull("owner-a/repo-a#7")
        var listed: PullRequest? = request
        writes.requested = { pr in listed?.key == pr ? listed : nil }
        var sent: [PullRequest] = []
        var reviews: [ConfirmedReview] = []
        writes.confirmedReview = {
            sent.append($0)
            reviews.append($1)
        }
        let at = Date(timeIntervalSince1970: 1_797_242_405)
        func approve(_ review: SubmittedReview) async throws {
            let approval = writes.approve(request.key) {
                () async throws(ApproveRefusal) -> SubmittedReview in
                // A poll answers while the write runs and has dropped the request.
                listed = nil
                return review
            }
            try await #require(approval).value.get()
        }
        try await approve(SubmittedReview(head: "aaaa", at: at))
        expectEqual(sent, [request])
        expectEqual(reviews, [ConfirmedReview(.approve, head: "aaaa", at: at)])
        try await approve(SubmittedReview(head: "aaaa"))
        #expect(sent == [request] && reviews.count == 1)
        // A review of a submission keeps the PR from before it went too.
        listed = request
        writes.mayBeReviewed(request.key)
        listed = nil
        let comment = ConfirmedReview(.comment, head: f.head.hex, at: at)
        writes.reviewedFromDraft(request.key, comment, on: f.head)
        #expect(sent == [request, request] && reviews.last == comment)
        await f.end()
    }

    @Test func theProgressGoesFromApprovingToApprovedAndEndsAfterTheHold() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        #expect(f.writes.progress(f.pr) == nil && f.writes.held.isEmpty)
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        let (approver, pr) = (f.approver, f.pr)
        let click = Task { () async -> ApproveRefusal? in
            do throws(ApproveRefusal) {
                try await approver.approve(pr, click: UserClick())
                return nil
            } catch {
                return error
            }
        }
        #expect(await gate.waitUntilHolding(1))
        expectEqual(f.writes.progress(f.pr), .running(.approve))
        #expect(f.writes.running == [f.pr] && f.writes.held == [f.pr])
        gate.open()
        #expect(await ended(click) == nil)
        expectEqual(f.writes.progress(f.pr), .confirmed(.approve))
        #expect(f.writes.running.isEmpty && f.writes.held == [f.pr])
        #expect(f.progressEnds.values.isEmpty)
        let hold = try #require(f.writes.holdTask(f.pr))
        #expect(await f.clock.waitForSleepers(1))
        f.clock.advance(by: ReviewWrites.hold - .milliseconds(1))
        #expect(f.clock.sleeperCount == 1 && f.writes.progress(f.pr) == .confirmed(.approve))
        f.clock.advance(by: .milliseconds(1))
        await ended(hold)
        #expect(f.writes.progress(f.pr) == nil && f.writes.held.isEmpty)
        expectEqual(f.progressEnds.values.count, 1)
        #expect(f.written == [write] && ReviewWrites.hold == .seconds(3))
        await f.end()
    }

    // A refusal ends the progress at once, with no hold: a refusal of GitHub, a result that
    // GitHub can have saved, and a refusal before the write. Each end builds the rows again.
    @Test func aRefusalEndsTheProgressAtOnce() async throws {
        let f = try await FlowFixture()
        await f.setMark(try f.mark(.approve, draft: false))
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.github.answers[FakeGitHub.key(write)] = .failure(.refused("Can not approve"))
        await expectEqual(approve(f), .refusedByGitHub)
        #expect(f.writes.progress(f.pr) == nil && f.writes.held.isEmpty)
        f.github.answers[FakeGitHub.key(write)] = .failure(.unknownOutcome("HTTP 502"))
        await expectEqual(approve(f), .unknown)
        #expect(f.writes.progress(f.pr) == nil)
        f.answerFresh(head: try ReviewData.commit(ReviewData.oldHex), pending: .some(nil))
        await expectEqual(approve(f), .headMoved)
        #expect(f.writes.progress(f.pr) == nil)
        #expect(f.progressEnds.values.count == 3 && f.clock.sleeperCount == 0)
        await f.end()
    }

    // What the saved result of the row can say about the comparison it came from.
    enum Compared: CaseIterable {
        case noResult, noBase, unreadBase, noMergeBase, twoMergeBases, anotherTarget, whole
    }

    // An approval needs the whole comparison: exactly one merge base, for the branch the PR is for
    // now. With anything else nothing approves.
    @Test(arguments: Compared.allCases)
    func anApprovalNeedsTheWholeComparison(_ compared: Compared) async throws {
        let f = try await FlowFixture()
        let mark = f.findingsMark()
        let bases = [f.head, try ReviewData.commit(ReviewData.oldHex)]
        func run(_ branch: String, _ count: Int) -> ReviewRun {
            .of(mark, base: ReviewedBase(branch: branch, mergeBases: Array(bases.prefix(count))))
        }
        let saved: ReviewRun? =
            switch compared {
            case .noResult: nil
            case .noBase: .of(mark, base: nil)
            case .unreadBase:
                try {
                    var fields = try #require(run("main", 1).json.object)
                    fields["base"] = ["branch": "main", "mergeBases": ["x"]]
                    return ReviewRun(.object(fields))
                }()
            case .noMergeBase: run("main", 0)
            case .twoMergeBases: run("main", 2)
            case .anotherTarget: run("basket-v2", 1)
            case .whole: run("main", 1)
            }
        expectEqual((saved == nil), (compared == .noResult))
        if let saved { #expect(await f.store.files.save(f.pr) { $0.add(saved) }) }
        await f.setMark(mark, run: false)
        f.answerFresh(pending: .some(nil))
        let plain = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(plain, state: "APPROVED")
        let row = await approve(f)
        if compared == .whole {
            #expect(row == nil && f.written == [plain])
        } else {
            let text =
                "This review may not cover every change for the pull request's current target "
                + "branch, so Bifrost can't approve it. Start a new review, or approve on GitHub."
            #expect(row?.message == text && row?.linksToGitHub == true)
            #expect(f.written.isEmpty && f.store.files[f.pr].submission == nil)
        }
        await f.end()
    }

    // A nit and a summary that already went leave nothing more to send, so the row approves, also
    // while GitHub's copy differs. What went stays shut.
    @Test func whatAlreadyWentDoesNotStopTheRow() async throws {
        let f = try await FlowFixture()
        var mark = f.findingsMark()
        mark.findings = [FlowFixture.findings[3]]
        await f.setMark(mark)
        let run = FlowFixture.run(mark, ticked: [0], summary: "Mine.")
        #expect(await f.store.files.save(f.pr) { $0.keep(run) })
        await expectEqual(approve(f), .hasMoreToSend)
        // GitHub has it with other words, as an older build left it.
        var sent = Submission(
            SentReview(.comment, run: run.id, findings: [], body: "Mine.", comments: []),
            account: FlowFixture.viewer, commit: f.head, before: [], at: Rows.now)
        sent.operations[0].state = .differs
        sent.operations[0].githubID = "PRR_1"
        let differs = sent
        f.store.files.type(f.pr) { $0.submission = differs }
        f.answerFresh(pending: .some(nil))
        let plain = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(plain, state: "APPROVED")
        #expect(await approve(f) == nil)
        #expect(f.written == [plain] && f.writes.submitted(f.pr, of: run)?.differs == true)
        await f.end()
    }

    // An approval from the row has no text, so it never leaves out what you did in the panel: a
    // ticked nit, a summary or a changed text sends nothing. Anything else you did leaves nothing
    // out.
    @Test func anApprovalFromTheRowLeavesNothingOut() async throws {
        let f = try await FlowFixture()
        var mark = f.findingsMark()
        mark.findings = [FlowFixture.findings[3]]
        await f.setMark(mark)
        f.answerFresh(ci: "FAILURE", pending: .some(nil))
        let changes: [(Bool, (inout ReviewRun) -> Void)] = [
            (true, { $0.findings[0].state = .included }), (true, { $0.editedSummary = "Mine." }),
            (true, { $0.findings[0].edited = "Mine." }), (false, { $0.editedSummary = " " }),
            (false, { $0.findings[0].state = .dismissed }), (false, { _ in }),
        ]
        for (stops, change) in changes {
            var run = ReviewRun.of(mark)
            change(&run)
            f.store.files.type(f.pr) { $0.keep(run) }
            await expectEqual(approve(f), (stops ? .hasMoreToSend : .ciFailing))
        }
        // Nor does it leave out what's in your draft in the review window.
        f.store.files.type(f.pr) { $0.draft.summary = "Mine." }
        #expect(await approve(f) == .draftWaits && f.written.isEmpty)
        f.store.files.type(f.pr) { $0.draft.summary = "" }
        await expectEqual(approve(f), .ciFailing)
        await f.end()
    }

    // The read before the write can take seconds, so what you do meanwhile holds the approval too.
    @Test func whatYouTypeDuringTheReadHoldsTheApproval() async throws {
        let f = try await FlowFixture()
        var mark = f.findingsMark()
        mark.findings = [FlowFixture.findings[3]]
        await f.setMark(mark)
        f.answerFresh(pending: .some(nil))
        let write = GitHubWrite.approveCommit(
            pr: try ReviewData.node("PR_node7"), commit: f.head, click: UserClick())
        f.answerWrite(write, state: "APPROVED")
        f.github.onRead = { [unowned f] _ in
            f.store.files.type(f.pr) { $0.draft.summary = "Mine." }
        }
        await expectEqual(approve(f), .draftWaits)
        f.store.files.type(f.pr) { $0.draft.summary = "" }
        f.github.onRead = { [unowned f] _ in
            var run = ReviewRun.of(mark)
            run.findings[0].state = .included
            f.store.files.type(f.pr) { [run] in $0.keep(run) }
        }
        #expect(await approve(f) == .hasMoreToSend && f.written.isEmpty)
        await f.end()
    }
}
