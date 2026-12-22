// The findings form of the Review panel (docs/behaviour/reviews.md, "The Review panel"): the open
// from the row, the ticks, the edits and the Nits row, the hint, the one GitHub write of each
// button with a click, the private note that never goes, why nothing can go, and the progress of a
// write in the panel and on the row. The panels run on the real flows of DraftPanelFixture, so no
// test reaches GitHub.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostWindows

@MainActor
@Suite("the findings form of the Review panel", .serialized, .testTimeLimit, .tags(.window))
struct ReviewFindingsPanelTests {
    // The findings of the fixture by index: 0 a minor finding off the diff, 1 a bug on the diff,
    // 2 a nit on the diff, 3 a minor finding with no place, 4 a nit with no place.

    // The line comment of the bug, and the review text of the two minor findings, which have no
    // line comment: what the ticks of the open post.
    private static let bugComment = DraftComment(
        path: "src/a.swift", line: 12, side: .right, startLine: 10,
        body: "This loop never ends when the list is empty.")
    private static let minorText =
        "`src/b.swift` line 40: This log line names the wrong file.\n\nNo test covers the retry."
    // The approved text of the wait for a poll.
    private static let waitText =
        "Bifrost can't tell whether GitHub saved your review, so click Refresh to check."

    // A fixture whose row offers Approve on Claude's findings: Claude's Approve mark with no
    // draft, the note and the findings, and a fresh read of the PR with no pending review.
    private func fixture() async throws -> DraftPanelFixture {
        let f = try await DraftPanelFixture(.approve, draft: false)
        await f.setFindingsMark()
        f.answerFresh(pending: false)
        f.row.approveCheck = .findings
        f.row.findingsPanel = true
        return f
    }

    // The fixture with the findings form open on its PR.
    private func opened() async throws -> DraftPanelFixture {
        let f = try await fixture()
        f.draft.openFindings(f.pr)
        return f
    }

    // The one review write of the PR with the event, the review text and the line comments.
    private func review(
        _ f: DraftPanelFixture, _ event: ReviewEvent, body: String, threads: [DraftComment]
    ) throws -> GitHubWrite {
        .reviewCommit(
            pr: try #require(NodeID("PR_node7")), commit: f.head, event: event, body: body,
            threads: threads, click: UserClick())
    }

    // Approve on a row where Claude found something above a nit opens the Review panel on the
    // findings form of the PR, with Claude's suggestion, the note and each finding from the
    // mark. Nothing goes to GitHub, and the open reads nothing.
    @Test func approveOnAFindingsRowOpensThePanel() async throws {
        let f = try await fixture()
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.approve(f.pr, click: UserClick())
        #expect(f.opened.values == [.reviewDraft] && f.draft.pr == f.pr)
        #expect(f.panels.titleSuffix(for: .reviewDraft) == "Owner-A/Repo-A #7")
        #expect(f.draft.body(for: .reviewDraft) != nil)
        let findings = try #require(f.draft.findings)
        #expect(f.draft.flow == nil && f.draft.error == nil && findings.isCurrent)
        let shown = try #require(findings.shown)
        #expect(shown.why == "the retry change is correct" && shown.note == DraftPanelFixture.note)
        #expect(shown.findings == DraftPanelFixture.findings)
        #expect(f.draft.canPost && !f.draft.findingsLocked && f.draft.posting == nil)
        #expect(
            String(SuggestionLine.text(.approve, why: "the retry change is correct").characters)
                == "Claude suggests: Approve - the retry change is correct.")
        #expect(FindingsText.noteLabel == "Claude's note")
        #expect(FindingsText.noteHint == "Claude's notes are not posted to GitHub.")
        #expect(
            FindingsText.findingsHint
                == "Only the findings you tick go into your review. The rest stay private.")
        #expect(FindingsText.findings(3) == "Findings (3)" && FindingsText.nits(2) == "Nits (2)")
        #expect(FindingsText.nothingFound(nits: false) == "Claude found nothing to change.")
        #expect(
            FindingsText.nothingFound(nits: true)
                == "Claude found nothing to change, only the nits below.")
        #expect(
            DraftPanelFixture.findings.map(FindingsText.tag)
                == ["Minor", "Bug", "Nit", "Minor", "Nit"])
        #expect(
            DraftPanelFixture.findings.map(FindingsText.offDiff)
                == [
                    "This line isn't in the diff, so it'll go in the main review comment instead.",
                    nil, nil, nil, nil,
                ])
        #expect(
            FindingsText.summaryPlaceholder
                == "Add a summary if you want, you'll need one if requesting changes.")
        #expect(model.approval == nil && f.github.calls.isEmpty)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // The bug and the minor findings start ticked, the nits start unticked under the closed Nits
    // row. The findings show bugs first, then minor findings, each in the order of the result. A
    // new open (another PR, or the same PR after a close) closes the Nits row again.
    @Test func bugsAndMinorStartTickedAndTheNitsStartClosedAndUnticked() async throws {
        let f = try await opened()
        let findings = try #require(f.draft.findings)
        #expect(findings.ticked == [0, 1, 3])
        #expect(f.draft.findingRows == [1, 0, 3] && f.draft.nitRows == [2, 4])
        #expect(f.draft.ticked(1).wrappedValue && !f.draft.ticked(2).wrappedValue)
        #expect(!f.draft.nitsOpen)
        f.draft.toggleNits()
        #expect(f.draft.nitsOpen)
        f.draft.ticked(2).wrappedValue = true
        f.draft.ticked(0).wrappedValue = false
        #expect(findings.ticked == [1, 2, 3])
        let other = try #require(PRKey(text: "Owner-A/Repo-A#8"))
        await f.setFindingsMark(on: other)
        f.draft.openFindings(other)
        #expect(f.draft.pr == other && !f.draft.nitsOpen)
        #expect(f.draft.findings !== findings && f.draft.findings?.ticked == [0, 1, 3])
        f.draft.toggleNits()
        f.links.closePanel(.reviewDraft)
        f.draft.openFindings(other)
        #expect(!f.draft.nitsOpen && f.draft.findings?.ticked == [0, 1, 3])
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // Comment and Request changes on a row whose result is on this Mac open the same form, with
    // its suggestion. It reads nothing from GitHub, and it isn't the draft form.
    @Test(arguments: [Recommendation.comment, .requestChanges])
    func aLocalResultOpensTheFindingsForm(_ value: Recommendation) async throws {
        let f = try await fixture()
        await f.setFindingsMark(value)
        let event: DraftEvent = value == .comment ? .comment : .requestChanges
        (f.row.approve, f.row.approveCheck, f.row.draft) = (nil, nil, event)
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.choose(value == .comment ? .comment : .requestChanges, for: f.pr)
        #expect(f.opened.values == [.reviewDraft] && f.draft.flow == nil)
        #expect(f.draft.findings?.shown?.verdict == value && f.draft.canPost)
        #expect(f.draft.stopText == nil && f.github.calls.isEmpty)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // Each finding says where it is: private, in your review, dismissed or submitted, and whether
    // you edited it. Edit changes the text that goes, Use original brings the first one back, and
    // Dismiss takes the finding out until Undo. A new open has the edits, and no open text box.
    @Test func aFindingCanBeEditedAndDismissed() async throws {
        let f = try await opened()
        func state(_ index: Int) -> String? { f.draft.saved(index).map(FindingsText.state) }
        #expect(state(1) == "In your review" && state(2) == "Private")
        f.draft.toggleEdit(1)
        let id = try #require(f.draft.saved(1)?.id)
        #expect(f.draft.editing == [id])
        f.draft.findingText(1).wrappedValue = "Guard the empty list."
        #expect(state(1) == "In your review, edited")
        f.draft.dismiss(2, true)
        f.draft.dismiss(0, true)
        #expect(state(0) == "Dismissed" && state(2) == "Dismissed")
        #expect(f.draft.findings?.ticked == [1, 3])
        #expect(
            f.draft.findings?.review(.comment)?.comments.map(\.body) == ["Guard the empty list."])
        f.draft.dismiss(0, false)
        #expect(state(0) == "Private" && f.draft.findings?.ticked == [1, 3])
        f.links.closePanel(.reviewDraft)
        f.draft.openFindings(f.pr)
        #expect(f.draft.editing.isEmpty && state(1) == "In your review, edited")
        #expect(f.draft.findingText(1).wrappedValue == "Guard the empty list.")
        f.draft.findingText(1).wrappedValue = DraftPanelFixture.findings[1].body
        #expect(state(1) == "In your review" && state(2) == "Dismissed")
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // The author pushed, or the user has a pending review on GitHub: the findings still show and
    // can change, but no button acts, and the strip says why. For a pending review it links to it.
    @Test func theStripSaysWhyNothingCanGo() async throws {
        let f = try await opened()
        #expect(f.draft.stopText == nil)
        f.row.pendingOnGitHub = true
        var stop = try #require(f.draft.stopText)
        #expect(stop.linksToGitHub && !f.draft.canPost && !f.draft.findingsLocked)
        #expect(
            stop.text
                == "Pending review on GitHub. Submit or delete it before submitting this one.")
        f.row.pendingOnGitHub = false
        f.row.state = .toReview(.newCommits)
        stop = try #require(f.draft.stopText)
        #expect(stop.text == FindingsRefusal.headMoved.message && !stop.linksToGitHub)
        #expect(!f.draft.canPost && f.draft.findings?.canEdit == true)
        f.draft.sendFindings(.comment, click: UserClick())
        f.draft.approveFindings(click: UserClick())
        #expect(f.draft.task == nil && f.github.calls.isEmpty)
        await f.end()
    }

    // A pending review that came after the last poll stops the send too. The reason links to it.
    @Test func aPendingReviewStopsTheSend() async throws {
        let f = try await opened()
        f.answerFresh(pending: true)
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        #expect(f.draft.error == FindingsRefusal.pendingReview.message && f.draft.errorLinks)
        #expect(f.written.isEmpty && f.draft.findings?.ticked == [0, 1, 3])
        await f.end()
    }

    // What you typed on an earlier round shows above the form, and Delete earlier text ends it.
    @Test func earlierTextShowsAboveTheNewResult() async throws {
        let f = try await opened()
        f.draft.findingSummary.wrappedValue = "My summary."
        await f.setFindingsMark(at: Date(timeIntervalSince1970: 1_794_315_600))
        f.draft.openFindings(f.pr)
        #expect(f.draft.earlier == ["My summary."] && f.draft.findingSummary.wrappedValue == "")
        #expect(f.draft.unreadableText == nil)
        f.draft.deleteEarlier()
        #expect(f.draft.earlier.isEmpty && f.draft.findings?.ticked == [0, 1, 3])
        await f.end()
    }

    // With nothing ticked and no summary, Approve approves the reviewed commit with no text, and
    // the panel closes. The progress takes the place of the buttons from the click on.
    @Test func approveWithNothingTickedApprovesWithNoText() async throws {
        let f = try await opened()
        let approve = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: f.head, click: UserClick())
        try f.answerReview(approve)
        for index in DraftPanelFixture.findings.indices {
            f.draft.ticked(index).wrappedValue = false
        }
        f.draft.findingSummary.wrappedValue = " \n"
        f.draft.approveFindings(click: UserClick())
        #expect(f.draft.posting == .approve && !f.draft.canPost)
        await f.draft.task?.value
        #expect(f.written == [approve] && f.closed.values == [.reviewDraft])
        #expect(f.draft.findings == nil && f.draft.error == nil)
        #expect(f.writes.progress(f.pr) == .confirmed(.approve))
        await f.endHold()
        await f.end()
    }

    // Approve with the ticks of the open sends one review write with the event Approve: the bug
    // as a line comment, and the minor findings off the diff and with no place in the review
    // text. The panel closes.
    @Test func approvePostsTheTickedFindings() async throws {
        let f = try await opened()
        let write = try review(f, .approve, body: Self.minorText, threads: [Self.bugComment])
        try f.answerReview(write)
        f.draft.approveFindings(click: UserClick())
        await f.draft.task?.value
        #expect(f.written == [write] && f.closed.values == [.reviewDraft])
        #expect(f.draft.error == nil)
        await f.end()
    }

    // Comment and Request changes send one review write of the ticked findings with the event, and
    // close the panel. Request changes with no summary says why and sends nothing.
    @Test(arguments: [DraftEvent.comment, .requestChanges])
    func commentAndRequestChangesPostTheTickedFindings(_ event: DraftEvent) async throws {
        let f = try await opened()
        var body = Self.minorText
        if event == .requestChanges {
            f.draft.sendFindings(event, click: UserClick())
            await f.draft.task?.value
            #expect(f.draft.error == "Add a summary to request changes.")
            #expect(f.written.isEmpty && f.closed.values.isEmpty)
            #expect(f.draft.findings?.ticked == [0, 1, 3])
            f.draft.findingSummary.wrappedValue = "Please fix the loop first."
            body = "Please fix the loop first.\n\n" + body
        }
        let write = try review(
            f, event == .comment ? .comment : .requestChanges, body: body,
            threads: [Self.bugComment])
        try f.answerReview(write)
        f.draft.sendFindings(event, click: UserClick())
        await f.draft.task?.value
        #expect(f.written == [write] && f.closed.values == [.reviewDraft])
        #expect(f.draft.error == nil && f.store.files[f.pr].submission == nil)
        await f.end()
    }

    // With every finding ticked and a summary, no write of Approve, Comment or Request changes
    // holds Claude's private note: each holds only the summary and the findings.
    @Test(arguments: [ReviewEvent.approve, .comment, .requestChanges])
    func thePanelNeverPostsTheNote(_ event: ReviewEvent) async throws {
        let f = try await opened()
        let all = Set(DraftPanelFixture.findings.indices)
        let post = FindingsPlan.post(DraftPanelFixture.findings, ticked: all, summary: "Summary.")
        for index in all { f.draft.ticked(index).wrappedValue = true }
        f.draft.findingSummary.wrappedValue = "Summary."
        try f.answerReview(try review(f, event, body: post.body, threads: post.threads))
        switch event {
        case .approve: f.draft.approveFindings(click: UserClick())
        case .comment: f.draft.sendFindings(.comment, click: UserClick())
        case .requestChanges: f.draft.sendFindings(.requestChanges, click: UserClick())
        }
        await f.draft.task?.value
        #expect(f.draft.error == nil && f.closed.values.count == 1)
        let write = try #require(f.written.first)
        #expect(f.written.count == 1)
        let sent = String(decoding: write.input, as: UTF8.self)
        #expect(!sent.contains("PRIVATE-NOTE") && !sent.contains("Line two of the note."))
        if case .reviewCommit(_, _, _, let body, let threads, _) = write {
            #expect(body.hasPrefix("Summary.") && threads.count == 2)
        } else {
            Issue.record("A write that is not a review: \(write)")
        }
        await f.end()
    }

    // The line above the buttons says what a button posts, and it follows each tick and each
    // edit of the summary. A blank summary counts as no summary.
    @Test func theHintSaysWhatBifrostPosts() async throws {
        let f = try await opened()
        #expect(f.draft.postHint == "Your review will include the 3 findings you ticked.")
        for index in [0, 3] { f.draft.ticked(index).wrappedValue = false }
        #expect(f.draft.postHint == "Your review will include the finding you ticked.")
        f.draft.findingSummary.wrappedValue = "Looks good."
        #expect(
            f.draft.postHint
                == "Your review will include the summary and the finding you ticked.")
        f.draft.ticked(2).wrappedValue = true
        #expect(
            f.draft.postHint
                == "Your review will include the summary and the 2 findings you ticked.")
        for index in [1, 2] { f.draft.ticked(index).wrappedValue = false }
        #expect(f.draft.postHint == "Your review will include the summary.")
        f.draft.findingSummary.wrappedValue = " \n\t"
        #expect(f.draft.postHint == "Approve will post just your approval, with no comment.")
        f.row.checksNote = "1 of 2 checks."
        #expect(
            f.draft.postHint
                == "Approve will post just your approval, with no comment. 1 of 2 checks.")
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // While the panel shows the findings of the PR, a second open (Approve on the row, See
    // Claude's review) only brings it forward: the ticks, the summary and the Nits row stay.
    // After a refusal the ticks and the summary stay, and a second open keeps them and the
    // reason. A close keeps them too, and only closes the Nits row.
    @Test func aSecondOpenBringsThePanelForwardAndKeepsTheTicks() async throws {
        let f = try await opened()
        let findings = try #require(f.draft.findings)
        f.draft.ticked(0).wrappedValue = false
        f.draft.ticked(2).wrappedValue = true
        f.draft.findingSummary.wrappedValue = "My own summary."
        f.draft.toggleNits()
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.approve(f.pr, click: UserClick())
        model.choose(.seeReview, for: f.pr)
        #expect(f.opened.values == [.reviewDraft, .reviewDraft, .reviewDraft])
        #expect(f.draft.findings === findings && findings.ticked == [1, 2, 3])
        #expect(findings.summary == "My own summary." && f.draft.nitsOpen)
        f.github.answers[DraftQueries.freshName] = .failure(.refused("Not Found"))
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        let reason = FindingsRefusal.readFailed(.refused("Not Found")).message
        #expect(f.draft.error == reason && f.closed.values.isEmpty)
        #expect(findings.ticked == [1, 2, 3] && findings.summary == "My own summary.")
        f.draft.openFindings(f.pr)
        #expect(f.draft.findings === findings && f.draft.error == reason)
        #expect(findings.ticked == [1, 2, 3] && findings.summary == "My own summary.")
        #expect(f.written.isEmpty)
        f.links.closePanel(.reviewDraft)
        f.draft.openFindings(f.pr)
        #expect(f.draft.findings !== findings && f.draft.findings?.ticked == [1, 2, 3])
        #expect(f.draft.findings?.summary == "My own summary.")
        #expect(!f.draft.nitsOpen && f.draft.error == nil)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // A new mark of Claude after the open (a new round) locks the panel: it shows the old
    // findings, and no button acts. A new open shows the new mark. A row that no longer offers
    // the findings locks the panel too.
    @Test func aNewMarkLocksThePanel() async throws {
        let f = try await opened()
        #expect(!f.draft.findingsLocked && f.draft.canPost)
        await f.setFindingsMark(at: Date(timeIntervalSince1970: 1_794_315_600))
        #expect(f.draft.findingsLocked && !f.draft.canPost)
        #expect(f.draft.stopText?.text == ReviewDraftPanels.lockedFindingsText)
        #expect(
            ReviewDraftPanels.lockedFindingsText
                == "You can't send this review right now, its row in the Reviews panel shows why.")
        f.draft.approveFindings(click: UserClick())
        f.draft.sendFindings(.comment, click: UserClick())
        #expect(f.draft.task == nil && f.github.calls.isEmpty)
        f.draft.openFindings(f.pr)
        #expect(!f.draft.findingsLocked && f.draft.canPost)
        f.row.findingsPanel = false
        #expect(f.draft.findingsLocked && !f.draft.canPost)
        await f.end()
    }

    // A stop of Reviews (Watch GitHub off) closes the panel, and the findings, the ticks and the
    // Nits row go. A second stop closes nothing.
    @Test func aStopOfReviewsClosesTheFindings() async throws {
        let f = try await opened()
        let closed = f.closed
        f.links.closePanel = { closed.record($0) }
        f.draft.toggleNits()
        #expect(f.draft.body(for: .reviewDraft) != nil)
        f.panels.reviewsStopped()
        #expect(f.closed.values == [.reviewDraft])
        #expect(f.draft.findings == nil && !f.draft.nitsOpen && f.draft.pr == nil)
        f.panels.releaseBody(for: .reviewDraft)
        f.panels.reviewsStopped()
        #expect(f.closed.values.count == 1 && f.github.calls.isEmpty)
        await f.end()
    }

    // When a review of the PR may have gone while the panel is open, the three buttons go off, the
    // form can't change, and the panel says why. Two reads that don't find it end the wait.
    @Test func theButtonsWaitForThePollOfAnUnsureReview() async throws {
        let f = try await opened()
        try await f.unsureReview()
        #expect(f.draft.findings?.waitsForPoll == true && f.draft.findings?.canEdit == false)
        #expect(!f.draft.canPost && !f.draft.findingsLocked)
        #expect(f.draft.stopText?.text == Self.waitText)
        f.draft.approveFindings(click: UserClick())
        f.draft.sendFindings(.comment, click: UserClick())
        #expect(f.draft.task == nil && f.github.calls.isEmpty)
        await f.notFound()
        #expect(f.draft.canPost && f.draft.stopText == nil)
        await f.end()
    }

    // After an unsure Comment the error line already gives the reason, so the strip stays quiet.
    // Once the panel is closed and opened again during the wait, the strip says it instead, and the
    // buttons stay off until two checks of your own reviews, half a minute apart, didn't find it.
    @Test func aNewOpenDuringTheWaitSaysWhy() async throws {
        let f = try await opened()
        let comment = try review(f, .comment, body: Self.minorText, threads: [Self.bugComment])
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        #expect(f.draft.error == Self.waitText && f.draft.stopText == nil)
        #expect(!f.draft.canPost && f.written == [comment])
        f.links.closePanel(.reviewDraft)
        f.draft.openFindings(f.pr)
        #expect(f.draft.error == nil && f.draft.stopText?.text == Self.waitText)
        #expect(!f.draft.canPost && !f.draft.findingsLocked)
        await f.pollAnswered(after: ReviewWrites.settleTime)
        #expect(!f.draft.canPost && f.draft.stopText?.text == Self.waitText)
        await f.pollAnswered(after: ReviewWrites.settleTime)
        #expect(f.draft.canPost && f.draft.stopText == nil)
        #expect(f.written == [comment])
        await f.end()
    }

    // When the check after an unsure Comment finds it on GitHub, the wait ends with its findings
    // submitted, and they can't go again: the form then only offers what's left.
    @Test func aCommentThatTheCheckFindsIsSubmitted() async throws {
        let f = try await opened()
        let comment = try review(f, .comment, body: Self.minorText, threads: [Self.bugComment])
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        let saved = try #require(DraftAnswers.saved(comment, at: DraftPanelFixture.wall))
        f.github.answers[DraftQueries.ownReviewsName] = .success(DraftAnswers.ownReviews([saved]))
        await f.pollAnswered()
        #expect(f.draft.stopText == nil && f.draft.findings?.waitsForPoll == false)
        #expect(f.draft.findings?.ticked.isEmpty == true)
        #expect(f.draft.saved(1).map(FindingsText.state) == "Submitted")
        #expect(f.draft.saved(2).map(FindingsText.state) == "Private")
        #expect(f.written == [comment])
        await f.end()
    }

    // A review that GitHub took but that isn't as it was sent keeps the panel open and says so,
    // with a link. Nothing goes again for that head, also after a new open.
    @Test func aReviewThatDiffersStaysOpenAndSaysSo() async throws {
        let f = try await opened()
        let comment = try review(f, .comment, body: Self.minorText, threads: [Self.bugComment])
        try f.answerReview(comment) { $0.comments = [] }
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        #expect(f.draft.error == FindingsRefusal.differs.message && f.draft.errorLinks)
        #expect(f.closed.values.isEmpty && f.draft.stopText == nil && !f.draft.canPost)
        f.links.closePanel(.reviewDraft)
        f.draft.openFindings(f.pr)
        let stop = try #require(f.draft.stopText)
        #expect(stop.text == ReviewDraftPanels.differsText && stop.linksToGitHub)
        #expect(f.draft.findings?.ticked == [0, 1, 3] && f.draft.findings?.canEdit == false)
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        #expect(f.written == [comment])
        await f.end()
    }

    // No answer came for a Comment, and GitHub has a new review of the user's that isn't the same.
    // The strip says so, also while the error line of the click still shows, and only its two
    // buttons end the wait: one closes the panel on a review that went, the other opens the form
    // again. Neither sends anything.
    @Test(arguments: [false, true])
    func aReviewThatMayHaveChangedAsksTheUserToCheck(_ isThere: Bool) async throws {
        let f = try await opened()
        let comment = try review(f, .comment, body: Self.minorText, threads: [Self.bugComment])
        f.github.answers[FakeGitHub.key(comment)] = .failure(.unknownOutcome("HTTP 502"))
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        #expect(!f.draft.isUnclear)
        var changed = try #require(DraftAnswers.saved(comment))
        changed.body = "Another text."
        f.github.answers[DraftQueries.ownReviewsName] = .success(DraftAnswers.ownReviews([changed]))
        await f.pollAnswered()
        await f.notFound()
        let stop = try #require(f.draft.stopText)
        #expect(stop.text == FindingsRefusal.unclear.message && stop.linksToGitHub)
        #expect(f.draft.isUnclear && !f.draft.canPost)
        f.draft.checkedOnGitHub(isThere: isThere, click: UserClick())
        #expect(f.closed.values == (isThere ? [.reviewDraft] : []) && f.written == [comment])
        if isThere { f.draft.openFindings(f.pr) }
        #expect(!f.draft.isUnclear && f.draft.stopText == nil && f.draft.error == nil)
        #expect(
            f.draft.saved(1).map(FindingsText.state) == (isThere ? "Submitted" : "In your review"))
        #expect(f.draft.findings?.ticked == (isThere ? [] : [0, 1, 3]))
        await f.end()
    }

    // A saved review that Bifrost can't read doesn't open as if nothing had been done to it. The
    // error line says so, with the way to GitHub.
    @Test func aReviewBifrostCannotReadDoesNotOpen() async throws {
        let saved = #"{"version": 1, "runs": [{"id": "round-1", "verdict": "praise"}]}"#
        let f = try await DraftPanelFixture(.approve, draft: false, saved: saved)
        await f.setFindingsMark()
        f.draft.openFindings(f.pr)
        #expect(f.draft.findings?.shown == nil && !f.draft.canPost)
        #expect(f.draft.error == FindingsRefusal.resultUnread.message && f.draft.errorLinks)
        #expect(f.github.calls.isEmpty)
        await f.end()
    }

    // A review that GitHub took but that couldn't be read back closes the panel, as the click did
    // its work. A new open says that the check is still to come.
    @Test func aReviewThatWasNotReadBackSaysSo() async throws {
        let f = try await opened()
        let comment = try review(f, .comment, body: Self.minorText, threads: [Self.bugComment])
        f.answer(comment, state: "COMMENTED")
        f.github.answers[DraftQueries.ownReviewsName] = .failure(.timedOut)
        f.draft.sendFindings(.comment, click: UserClick())
        await f.draft.task?.value
        #expect(f.draft.error == nil && f.closed.values == [.reviewDraft])
        f.draft.openFindings(f.pr)
        #expect(f.draft.stopText?.text == ReviewDraftPanels.uncheckedText && !f.draft.canPost)
        #expect(f.draft.stopText?.linksToGitHub == false)
        await f.end()
    }

    // The strip stays quiet while the error line is about a write that GitHub may have acted on, as
    // that line already explains the wait in its own words: here an unsure Approve.
    @Test func theStripStaysQuietWhileTheErrorLineExplains() async throws {
        let f = try await opened()
        let approval = try review(f, .approve, body: Self.minorText, threads: [Self.bugComment])
        f.github.answers[FakeGitHub.key(approval)] = .failure(.unknownOutcome("HTTP 502"))
        f.draft.approveFindings(click: UserClick())
        await f.draft.task?.value
        #expect(f.draft.error == ApproveRefusal.unknown.message)
        #expect(!f.draft.canPost && f.draft.stopText == nil)
        f.draft.closeError()
        #expect(f.draft.stopText?.text == Self.waitText)
        await f.notFound()
        #expect(f.draft.canPost && f.draft.stopText == nil)
        await f.end()
    }

    // A send shows its progress from the click: the three buttons give way to "Requesting
    // changes…", the row shows the same in the place of its state text and its buttons, its menu
    // has no Request changes, and a second click sends nothing. GitHub's answer closes the panel,
    // and the row shows Changes requested until the end of the hold. A refusal ends the progress at
    // once, and the reason shows in the error line.
    @Test func aSendShowsItsProgressInThePanelAndOnTheRow() async throws {
        let f = try await fixture()
        await f.setFindingsMark(.requestChanges)
        (f.row.approve, f.row.approveCheck, f.row.draft) = (nil, nil, .requestChanges)
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        model.choose(.requestChanges, for: f.pr)
        f.draft.findingSummary.wrappedValue = "Please fix."
        let write = try review(
            f, .requestChanges, body: "Please fix.\n\n" + Self.minorText,
            threads: [Self.bugComment])
        // A refusal of GitHub ends the progress at once, and the edits stay.
        f.github.answers[FakeGitHub.key(write)] = .failure(.refused("Something went wrong"))
        f.draft.sendFindings(.requestChanges, click: UserClick())
        await f.draft.task?.value
        #expect(f.draft.error == FindingsRefusal.refusedByGitHub.message && f.draft.canPost)
        #expect(model.progress(f.pr) == nil && f.draft.findings?.summary == "Please fix.")
        try f.answerReview(write)
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        #expect(model.menuItems(f.pr) == [.openOnGitHub, .requestChanges])
        f.draft.sendFindings(.requestChanges, click: UserClick())
        let first = try #require(f.draft.task)
        // The send starts in the click.
        #expect(f.draft.posting == .requestChanges && !f.draft.canPost)
        #expect(model.progress(f.pr) == .running(.requestChanges))
        #expect(model.shownStatus(f.row) == nil && !model.isEnabled(.requestChanges, f.row))
        #expect(model.menuItems(f.pr) == [.openOnGitHub])
        f.draft.sendFindings(.requestChanges, click: UserClick())
        model.choose(.requestChanges, for: f.pr)
        #expect(f.draft.task == first && f.opened.values == [.reviewDraft])
        #expect(await gate.waitUntilHolding(1))
        gate.open()
        await first.value
        #expect(f.written == [write, write] && f.closed.values == [.reviewDraft])
        #expect(f.draft.error == nil && f.draft.posting == nil)
        #expect(model.progress(f.pr) == .confirmed(.requestChanges))
        #expect(model.shownStatus(f.row) == nil && model.menuItems(f.pr) == [.openOnGitHub])
        #expect(RowText.progress(.running(.requestChanges)).text == "Requesting changes\u{2026}")
        #expect(RowText.progress(.confirmed(.requestChanges)).text == "Changes requested")
        await f.endHold()
        #expect(model.progress(f.pr) == nil && model.shownStatus(f.row) == f.row.status)
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // The place of the three buttons keeps its width while a review write runs, so the hint
    // above them and the panel around them do not move: the progress ("Requesting changes…")
    // takes the place of the buttons from the click on, and a hidden copy of the buttons holds
    // the width. A second open during the write brings the panel forward and keeps the write.
    @Test func theButtonsKeepTheirPlaceDuringAWrite() async throws {
        let f = try await opened()
        f.draft.findingSummary.wrappedValue = "Please fix the loop first."
        let write = try review(
            f, .requestChanges, body: "Please fix the loop first.\n\n" + Self.minorText,
            threads: [Self.bugComment])
        try f.answerReview(write)
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        let (draft, style) = (f.draft, f.draft.style)
        func width() -> CGFloat {
            NSHostingView(rootView: FindingsButtons(panels: draft, style: style)).fittingSize.width
        }
        let progress = NSHostingView(
            rootView: WriteProgressLabel(progress: .running(.requestChanges), style: style)
        ).fittingSize.width
        let idle = width()
        #expect(idle > progress)
        f.draft.sendFindings(.requestChanges, click: UserClick())
        #expect(f.draft.posting == .requestChanges && !f.draft.canPost)
        #expect(width() == idle)
        #expect(await gate.waitUntilHolding(1))
        #expect(width() == idle)
        let findings = f.draft.findings
        f.draft.openFindings(f.pr)
        #expect(f.draft.findings === findings && f.draft.posting == .requestChanges)
        gate.open()
        await f.draft.task?.value
        #expect(f.written == [write] && f.closed.values == [.reviewDraft])
        #expect(width() == idle)
        await f.endHold()
        await f.end()
    }
}
