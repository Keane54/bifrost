// The draft form of the Review panel and the Approve button of the Reviews panel
// (docs/behaviour/reviews.md, "Approve" and "The Review panel"): a pending review on GitHub shows
// as it is there and only goes on a confirmed click, and the progress of an approval and of a send
// shows on the row. The panels run on the real flows of DraftPanelFixture, so no test reaches
// GitHub.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostWindows

@MainActor
@Suite("the Review panel", .serialized, .testTimeLimit, .tags(.window))
struct ReviewDraftPanelTests {
    // Comment or Request changes on a row whose result an older Bifrost left on GitHub opens the
    // draft form, which reads the pending review: the suggestion, the private note, the summary and
    // the comments. Nothing in it can change, and nothing is written. A row that no longer offers
    // the draft locks it.
    @Test(arguments: [Recommendation.comment, .requestChanges, .approve])
    func theDraftFormShowsWhatIsOnGitHub(_ value: Recommendation) async throws {
        let f = try await DraftPanelFixture(value)
        await f.setMark(value, note: DraftPanelFixture.note)
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        switch value {
        case .approve: model.approve(f.pr, click: UserClick())
        case .comment: model.choose(.comment, for: f.pr)
        case .requestChanges: model.choose(.requestChanges, for: f.pr)
        }
        #expect(f.opened.values == [.reviewDraft] && f.draft.pr == f.pr)
        #expect(f.draft.body(for: .reviewDraft) != nil && f.draft.findings == nil)
        #expect(f.panels.titleSuffix(for: .reviewDraft) == "Owner-A/Repo-A #7")
        await f.draft.task?.value
        let shown = try #require(f.draft.flow?.shown)
        #expect(shown.recommendation == value && shown.note == DraftPanelFixture.note)
        #expect(shown.draft.body == "Summary." && shown.comments.map(\.yours) == [false, true])
        #expect(f.draft.canDelete && !f.draft.isLocked && model.approval == nil)
        #expect(
            ReviewDraftPanels.draftText
                == "This pending review is on GitHub. Bifrost doesn't change it: edit and submit "
                + "it there, or delete it.")
        #expect(
            String(SuggestionLine.text(.requestChanges, why: "Two small bugs.").characters)
                == "Claude suggests: Request changes - Two small bugs.")
        f.row.draft = nil
        f.row.approveCheck = nil
        #expect(f.draft.isLocked && !f.draft.canDelete)
        f.panels.releaseBody(for: .reviews)
        f.panels.releaseBody(for: .reviewDraft)
        #expect(f.draft.flow == nil && f.draft.pr == nil && f.written.isEmpty)
        await f.end()
    }

    // Delete draft always asks first, and Keep draft writes nothing. The second click deletes the
    // pending review, the one write of this form, and closes the panel.
    @Test func theDeleteAsksFirst() async throws {
        let f = try await DraftPanelFixture()
        let discard = GitHubWrite.discardDraft(review: f.review, click: UserClick())
        f.answer(discard)
        await f.open()
        f.draft.delete(click: UserClick())
        #expect(f.draft.confirmsDelete && f.written.isEmpty)
        #expect(
            f.draft.confirmText
                == "Delete this pending review and its 2 comments from GitHub? You can't undo "
                + "this.")
        f.draft.keepDraft()
        #expect(!f.draft.confirmsDelete)
        f.draft.delete(click: UserClick())
        f.draft.delete(click: UserClick())
        await f.draft.task?.value
        #expect(f.written == [discard] && f.closed.values == [.reviewDraft])
        #expect(f.store.state.prs[f.pr]?.recommendation == nil)
        await f.end()
    }

    // A draft that changed on GitHub since the open isn't deleted. The line says so with Load new
    // draft, and the delete then asks again.
    @Test func aChangedDraftIsNotDeleted() async throws {
        let f = try await DraftPanelFixture()
        await f.open()
        f.github.answers[DraftQueries.draftName] = .success(
            DraftAnswers.draft("PRR_claude", body: "New.", commit: f.head, comments: []))
        f.draft.delete(click: UserClick())
        f.draft.delete(click: UserClick())
        await f.draft.task?.value
        #expect(f.draft.error == DraftRefusal.edited.message && f.draft.errorReloads)
        #expect(!f.draft.confirmsDelete && f.written.isEmpty && f.closed.values.isEmpty)
        f.draft.startAgain()
        await f.draft.task?.value
        #expect(f.draft.flow?.shown?.draft.body == "New." && f.draft.error == nil)
        #expect(!f.draft.errorReloads && !f.draft.confirmsDelete)
        await f.end()
    }

    // An open that fails says why in place of the draft, until the user closes the line. The next
    // open reads the draft again.
    @Test func anOpenThatFailsShowsTheReason() async throws {
        let f = try await DraftPanelFixture()
        f.github.answers[DraftQueries.freshName] = .failure(.refused("Not Found"))
        await f.open()
        #expect(f.draft.flow?.shown == nil && !f.draft.canDelete)
        #expect(f.draft.error == DraftRefusal.readFailed(.refused("Not Found")).message)
        f.draft.closeError()
        #expect(f.draft.error == nil)
        f.answerFresh()
        await f.open()
        #expect(f.draft.flow?.shown != nil && f.draft.error == nil)
        await f.end()
    }

    // While the panel is open for the PR, a second open only brings it forward: the confirm stays
    // and nothing reads GitHub again. A newer mark makes the next open read again.
    @Test func aSecondOpenBringsTheDraftForward() async throws {
        let f = try await DraftPanelFixture()
        await f.open()
        let flow = try #require(f.draft.flow)
        let reads = f.github.calls.count
        f.draft.delete(click: UserClick())
        f.draft.open(f.pr)
        #expect(f.opened.values == [.reviewDraft, .reviewDraft])
        #expect(f.draft.flow === flow && f.github.calls.count == reads && f.draft.confirmsDelete)
        await f.setMark(.requestChanges)
        f.row.draft = .requestChanges
        await f.open()
        #expect(f.draft.flow !== flow && f.draft.flow?.isCurrent == true)
        #expect(!f.draft.confirmsDelete && f.github.calls.count > reads && f.written.isEmpty)
        await f.end()
    }

    // A second open while a delete runs keeps it, and its result shows in the error line.
    @Test func aSecondOpenDuringADeleteKeepsItsResult() async throws {
        let f = try await DraftPanelFixture()
        let discard = GitHubWrite.discardDraft(review: f.review, click: UserClick())
        f.github.answers[FakeGitHub.key(discard)] = .failure(.refused("Something went wrong"))
        await f.open()
        let flow = try #require(f.draft.flow)
        let (draft, pr) = (f.draft, f.pr)
        f.github.onWrite = { _ in
            #expect(flow.busy)
            draft.open(pr)
        }
        f.draft.delete(click: UserClick())
        f.draft.delete(click: UserClick())
        await f.draft.task?.value
        #expect(f.opened.values == [.reviewDraft, .reviewDraft])
        #expect(f.written == [discard] && f.draft.flow === flow)
        #expect(f.draft.error == DraftRefusal.discardFailed.message && f.closed.values.isEmpty)
        await f.end()
    }

    // The footer has room for its two buttons on one line at the width the panel opens with.
    @Test func theFooterFitsOnOneLineAtTheDefaultWidth() async throws {
        let f = try await DraftPanelFixture(.requestChanges)
        await f.open()
        let style = f.draft.style
        let host = NSHostingController(rootView: DraftFooter(panels: f.draft, style: style))
        func height(_ width: CGFloat) -> CGFloat {
            host.sizeThatFits(in: CGSize(width: width, height: 10_000)).height
        }
        // The body of a frame is the frame less its border on each side.
        let body = style.points(PanelKind.reviewDraft.defaultSize.w - 2 * FrameView.border)
        #expect(height(body) == height(5_000))
        await f.end()
    }

    // The row shows the progress of its approval in the place of its buttons. While the write
    // runs, the row shows Approving, the menu has no Approve, and a second click writes nothing.
    // GitHub's answer gives Approved until the end of the hold, also when a refresh changes the
    // rows or drops the row. After the hold, the row has its buttons again. A refusal ends the
    // progress at once, and the reason shows in the error line.
    @Test func theRowShowsTheProgressOfItsApproval() async throws {
        let f = try await DraftPanelFixture(.approve, draft: false)
        f.answerFresh(pending: false)
        let write = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: f.head, click: UserClick())
        f.answer(write, state: "APPROVED")
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        #expect(model.progress(f.pr) == nil && model.isEnabled(.approve, f.row))
        #expect(!f.row.status.text.isEmpty && model.shownStatus(f.row) == f.row.status)
        model.approve(f.pr, click: UserClick())
        let first = try #require(model.approval)
        #expect(await gate.waitUntilHolding(1))
        #expect(model.progress(f.pr) == .running(.approve))
        // The progress takes the place of the state text.
        #expect(model.shownStatus(f.row) == nil)
        #expect(!model.isEnabled(.approve, f.row))
        #expect(model.menuItems(f.pr) == [.openOnGitHub])
        model.approve(f.pr, click: UserClick())
        model.choose(.approve, for: f.pr)
        #expect(model.approval == first)
        // A refresh of the rows keeps the progress.
        f.row.title = "Add the cache, part 2"
        #expect(model.progress(f.pr) == .running(.approve))
        gate.open()
        await first.value
        #expect(f.written == [write] && model.error == nil)
        #expect(model.progress(f.pr) == .confirmed(.approve))
        #expect(model.shownStatus(f.row) == nil)
        #expect(model.menuItems(f.pr) == [.openOnGitHub])
        let row = f.row
        f.row.status = RowLabel(text: "You approved", tone: .green, tip: nil)
        f.row.approve = nil
        #expect(model.progress(f.pr) == .confirmed(.approve))
        f.row = row
        #expect(f.clock.sleeperCount == 1)
        await f.endHold()
        #expect(model.progress(f.pr) == nil)
        #expect(model.isEnabled(.approve, f.row))
        #expect(model.menuItems(f.pr) == [.openOnGitHub, .approve])
        // A refusal ends the progress and shows the reason: here a pending review of the user.
        f.answerFresh(pending: true)
        model.approve(f.pr, click: UserClick())
        #expect(model.progress(f.pr) == .running(.approve))
        await model.approval?.value
        #expect(model.progress(f.pr) == nil)
        #expect(model.shownStatus(f.row) == f.row.status)
        #expect(model.error == ApproveRefusal.pendingReview.message)
        #expect(f.written == [write])
        #expect(RowText.progress(.running(.approve)).text == "Approving\u{2026}")
        #expect(RowText.progress(.confirmed(.approve)).text == "Approved")
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // The place of the state text and the buttons of a row keeps one width while a review write
    // runs, so nothing to the left of it moves when the progress starts, when GitHub confirms the
    // write, or when the progress ends. The place is as wide as the wider of its idle content and
    // the widest progress ("Requesting changes…"), so a row with a short text keeps that width.
    @Test func theRowKeepsTheWidthOfItsActionsDuringAWrite() async throws {
        let f = try await DraftPanelFixture(.approve, draft: false)
        f.answerFresh(pending: false)
        let write = GitHubWrite.approveCommit(
            pr: try #require(NodeID("PR_node7")), commit: f.head, click: UserClick())
        f.answer(write, state: "APPROVED")
        let gate = TestGate()
        defer { gate.openAll() }
        f.github.onWrite = { _ in await gate.pass() }
        let model = try #require(f.panels.body(for: .reviews) as? ReviewsHost).rootView.model
        let style = model.style
        func width(_ row: ReviewRow) -> CGFloat {
            NSHostingView(rootView: ReviewRowActions(model: model, row: row, style: style))
                .fittingSize.width
        }
        let widest = NSHostingView(
            rootView: WriteProgressLabel(progress: .running(.requestChanges), style: style)
        ).fittingSize.width
        var narrow = f.row
        narrow.approve = nil
        narrow.status = RowLabel(text: "Queued", tone: .plain, tip: nil)
        let idle = width(f.row)
        #expect(idle >= widest && width(narrow) == widest)
        model.approve(f.pr, click: UserClick())
        #expect(await gate.waitUntilHolding(1))
        #expect(model.progress(f.pr) == .running(.approve))
        #expect(width(f.row) == idle && width(narrow) == widest)
        gate.open()
        await model.approval?.value
        #expect(model.progress(f.pr) == .confirmed(.approve))
        #expect(width(f.row) == idle && width(narrow) == widest)
        await f.endHold()
        #expect(model.progress(f.pr) == nil)
        #expect(width(f.row) == idle && width(narrow) == widest)
        #expect(f.written == [write])
        f.panels.releaseBody(for: .reviews)
        await f.end()
    }

    // A stop of Reviews (Watch GitHub off) closes the Review panel and the Proposals panel. A
    // second stop closes nothing.
    @Test func aStopOfReviewsClosesTheReviewAndProposalsPanels() async throws {
        let f = try await DraftPanelFixture()
        let store = f.store
        f.links.makeProposalsFlow = { pr in ProposalsFlow(pr: pr, store: store, links: .idle) }
        await f.open()
        #expect(f.draft.body(for: .reviewDraft) != nil)
        f.panels.proposals.open(f.pr)
        #expect(
            f.panels.proposals.body(for: .answer) != nil && f.panels.proposals.flow != nil)
        f.panels.reviewsStopped()
        #expect(f.closed.values == [.reviewDraft, .answer])
        #expect(f.draft.flow == nil && f.draft.pr == nil && f.draft.error == nil)
        #expect(f.panels.proposals.flow == nil && f.panels.proposals.pr == nil)
        f.panels.reviewsStopped()
        #expect(f.closed.values.count == 2 && f.written.isEmpty)
        await f.end()
    }
}
