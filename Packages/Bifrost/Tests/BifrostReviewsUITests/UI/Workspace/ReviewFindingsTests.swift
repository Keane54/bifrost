import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The agent's findings in the review window (docs/behaviour/review-window.md, "The agent's
// findings").
@Suite("findings in a review", .testTimeLimit)
@MainActor
struct ReviewFindingsTests {
    private struct Broken: Error {}

    private let workspace: Workspace
    private var findings: ReviewFindings { workspace.page.findings }
    private var writing: ReviewWriting { workspace.page.writing }
    private var files: FilesPage { workspace.page.files }
    private let path = "Sources/File0.swift"

    init() throws { workspace = try Workspace() }

    private func commit(_ letter: String) throws -> CommitID {
        try #require(CommitID(String(repeating: letter, count: 40)))
    }

    private func finding(
        _ line: Int?, _ body: String, _ kind: FindingKind = .bug, onDiff: Bool = true
    ) -> Finding {
        Finding(
            kind: kind, place: line.map { FindingPlace(path: path, line: $0, side: .right) },
            body: body, onDiff: onDiff)
    }

    // A review by the agent of the commit, whose lines read as those of the fixture.
    private func reviewed(
        _ letter: String, _ all: [Finding], id: String = "run", note: String = "",
        summary: String = ""
    ) throws {
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "it loses a row", note: note,
                summary: summary, findings: all),
            id: id, commit: try commit(letter), at: Workspace.now, diff: "",
            base: ReviewedBase(branch: "main", mergeBases: [try commit("b")]))
        run.findings = all.enumerated().map { at, one in
            SavedFinding(
                id: "\(id)-\(at)", one,
                lines: one.onDiff ? one.place.map { "let line\($0.line) = \($0.line)" } : nil)
        }
        workspace.review.keep(run)
        workspace.source.agent = AgentFacts()
    }

    private func load() async throws {
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await files.loading?.value
        files.heard(.needs(path: path))
        await files.diffs[path]?.value
        expectEqual(files.changes, .shown)
    }

    private func card(_ id: String) -> CardPlace? {
        findings.cards.first { $0.id == WritingCardID.finding(id).text }
    }

    private func state(_ at: Int) -> SavedFinding.State? {
        workspace.review.runs.first?.findings[at].state
    }

    // MARK: - What it says

    // One without a title is called by its place, so that has to say something for each.
    @Test func itSaysWhereAFindingIs() {
        let one = finding(3, "Off by one.").place
        expectEqual(AgentReviewText.place(one), one.map(WritingText.place))
        expectEqual(AgentReviewText.place(nil), AgentReviewText.isAboutAll)
    }

    @Test func withoutAnAgentNoneOfItIsThere() async throws {
        try reviewed("a", [finding(3, "Off by one.")])
        workspace.source.agent = nil
        try await load()
        #expect(findings.run == nil && findings.open.isEmpty && findings.says == nil)
        #expect(findings.cards.isEmpty)
        // Writing is as good as ever.
        writing.comment(on: FindingPlace(path: path, line: 3, side: .right))
        expectEqual(workspace.review.draft.comments.count, 1)
    }

    @Test func aReviewSaysWhatItIsAbout() async throws {
        workspace.source.agent = AgentFacts()
        try await load()
        #expect(findings.says == nil)
        try reviewed("a", [])
        expectEqual(findings.says, "No findings.")
        try reviewed("c", [])
        expectEqual(findings.says, "No findings in ccccccc, an older commit.")
        try reviewed("c", [finding(3, "Off by one.")])
        expectEqual(findings.says, "Huginn reviewed ccccccc, an older commit.")
        expectEqual(findings.run.flatMap(AgentReviewText.reason), "It loses a row.")
    }

    // MARK: - Where they stand

    @Test func aFindingStandsUnderItsLine() async throws {
        try reviewed("a", [finding(3, "Off by one."), finding(nil, "No tests.")])
        try await load()
        await waitUntil { !findings.cards.isEmpty }
        #expect(card("run-0")?.under?.line == 3 && findings.cards.count == 1)
        expectEqual(findings.lines.map(\.line), [3])
        // The one about everything is in Overview.
        expectEqual(findings.open.map(\.id), ["run-0", "run-1"])
        expectEqual(findings.spot(findings.open[1]), .whole)
    }

    // The same rule as for your comments: only lines that read the same take it along.
    @Test func afterAPushItFollowsItsLinesOrSaysSo() async throws {
        try reviewed("c", [finding(3, "Moved."), finding(5, "Gone.")])
        workspace.links.move = { _, all, now in
            all.map {
                guard $0.place.line == 3 else { return nil }
                var anchor = $0
                anchor.commit = now.bases.head
                anchor.place.line = 8
                return anchor
            }
        }
        try await load()
        await waitUntil { findings.cards.count == 2 }
        expectEqual(card("run-0")?.under?.line, 8)
        let gone = try #require(findings.finding("run-1"))
        #expect(card("run-1") != nil && card("run-1")?.under == nil)
        expectEqual(findings.spot(gone), .changed)
        // It still becomes a comment, which waits for you to say where it goes.
        findings.addToReview("run-1")
        expectEqual(writing.unplaced.map(\.text), ["Gone."])
        findings.addToReview("run-0")
        let note = try #require(writing.draft.comments.last)
        #expect(note.anchor.place.line == 8 && writing.isPlaced(note))
    }

    @Test func linesThatCannotBeReadAreNotCalledChanged() async throws {
        try reviewed("c", [finding(3, "Off by one.")])
        workspace.links.move = { _, _, _ in throw Broken() }
        try await load()
        await waitUntil { !findings.cards.isEmpty }
        #expect(findings.spot(findings.open[0]) == .lost && card("run-0")?.under == nil)
    }

    // One file that can't be read leaves the ones in the others under their lines, and it's read
    // again after the next look at GitHub.
    @Test func aFileThatCannotBeReadIsReadAgain() async throws {
        var other = finding(4, "Name it.")
        other.place?.path = "Sources/File1.swift"
        try reviewed("c", [finding(3, "Off by one."), other])
        func move(_ all: [Anchor], _ now: Comparison) -> [Anchor?] {
            all.map {
                var anchor = $0
                anchor.commit = now.bases.head
                return anchor
            }
        }
        workspace.links.move = { [path] _, all, now in
            if all.contains(where: { $0.place.path == path }) { throw Broken() }
            return move(all, now)
        }
        try await load()
        await waitUntil { card("run-0") != nil && card("run-1")?.under?.line == 4 }
        #expect(card("run-0")?.under == nil)
        workspace.links.move = { move($1, $2) }
        await workspace.poll()
        await waitUntil { card("run-0")?.under?.line == 3 }
    }

    // MARK: - What you do with it

    @Test func dismissCanBeTakenBack() async throws {
        try reviewed("a", [finding(3, "Off by one."), finding(4, "Name it.", .nit)])
        try await load()
        await waitUntil { findings.cards.count == 2 }
        findings.dismiss("run-0")
        #expect(state(0) == .dismissed && card("run-0") == nil)
        #expect(findings.dismissed.map(\.id) == ["run-0"] && findings.open.count == 1)
        files.undo.undo()
        // The Review panel still has it ticked, as before.
        #expect(state(0) == .included && card("run-0")?.under?.line == 3)
        findings.dismiss("run-0")
        findings.bringBack("run-0")
        #expect(state(0) == .open && findings.dismissed.isEmpty)
        // It has gone to GitHub since, so there's nothing to take back any more.
        files.undo.removeAllActions()
        findings.dismiss("run-0")
        workspace.review.change(run: "run") { $0.submitted(["run-0"]) }
        files.undo.undo()
        expectEqual(state(0), .submitted)
    }

    // Each click is an event of its own in the app, and a test is only one.
    private func click(_ act: () -> Void) {
        files.undo.groupsByEvent = false
        files.undo.beginUndoGrouping()
        act()
        files.undo.endUndoGrouping()
    }

    @Test func addToReviewMakesACommentOfYours() async throws {
        try reviewed("a", [finding(3, "Off by one.")])
        try await load()
        await waitUntil { !findings.cards.isEmpty }
        click { findings.addToReview("run-0") }
        let note = try #require(workspace.review.draft.comments.first)
        #expect(note.text == "Off by one." && note.finished && note.finding == "run-0")
        #expect(note.anchor.place.line == 3 && note.anchor.text == "let line3 = 3")
        expectEqual(findings.author(note), .agent)
        // It's one thing and not two, and the Review panel can't send it as well.
        #expect(findings.cards.isEmpty && findings.open.isEmpty && state(0) == .drafted)
        #expect(findings.lines.isEmpty)
        expectEqual(workspace.review.runs.first?.included.isEmpty, true)
        expectEqual(SavedFinding.State(SavedFinding.State.drafted.name), .drafted)
        findings.addToReview("run-0")
        expectEqual(workspace.review.draft.comments.count, 1)
        // The finding itself stays as the agent wrote it.
        writing.edit(note.id)
        writing.type(note.id, "It's off by one.")
        expectEqual(findings.author(try #require(writing.note(note.id))), .edited)
        expectEqual(workspace.page.draftLines.map(\.author), [.edited])
        expectEqual(findings.finding("run-0")?.current.body, "Off by one.")
        // Without the comment it's a finding again.
        click { writing.delete(note.id) }
        #expect(state(0) == .open && findings.open.count == 1)
        files.undo.undo()
        #expect(state(0) == .drafted && writing.note(note.id) != nil)
        // The click that added it can be taken back as well.
        files.undo.undo()
        #expect(state(0) == .open && writing.note(note.id) == nil)
        files.undo.redo()
        #expect(state(0) == .drafted && writing.note(note.id) != nil)
        // Sent, the comment leaves the draft and the finding doesn't come back. Nor does Cmd+Z
        // bring back the comment you had of it before.
        click { writing.delete(note.id) }
        click { findings.addToReview("run-0") }
        workspace.review.draft.comments = []
        #expect(findings.open.isEmpty)
        files.undo.undo()
        files.undo.undo()
        #expect(findings.open.isEmpty && workspace.review.draft.comments.isEmpty)
    }

    // Your words come first and the draft after.
    @Test func aFindingIsEditedBeforeItIsAdded() async throws {
        try reviewed("a", [finding(3, "Off by one."), finding(nil, "No tests.")])
        try await load()
        await waitUntil { !findings.cards.isEmpty }
        findings.edit("run-0")
        #expect(findings.box("run-0") != nil && writing.focus == findings.box("run-0"))
        findings.type("run-0", "One too many.")
        // It's saved, and still only yours.
        expectEqual(findings.finding("run-0")?.edited, "One too many.")
        #expect(workspace.review.draft == ReviewDraft() && findings.open.count == 2)
        findings.cancel("run-0")
        #expect(findings.text("run-0") == "Off by one." && findings.box("run-0") == nil)
        #expect(findings.finding("run-0")?.edited == nil && writing.focus == nil)
        files.undo.undo()
        expectEqual(findings.text("run-0"), "One too many.")
        findings.edit("run-0")
        // An empty box adds nothing, and leaves nothing empty behind.
        findings.type("run-0", " ")
        findings.add("run-0")
        expectEqual(workspace.review.draft, ReviewDraft())
        #expect(findings.finding("run-0")?.edited == nil && findings.text("run-0") == " ")
        findings.type("run-0", "One too many here.")
        findings.add("run-0")
        let note = try #require(workspace.review.draft.comments.first)
        #expect(note.text == "One too many here." && note.finished && state(0) == .drafted)
        #expect(findings.author(note) == .edited && findings.box("run-0") == nil)
        // The other kind takes the same steps.
        findings.edit("run-1")
        findings.type("run-1", "Add a test.")
        findings.add("run-1")
        #expect(summary == "Add a test." && state(1) == .drafted && findings.open.isEmpty)
        expectEqual(findings.summaryAuthor, .edited)
    }

    // A newer review came while you were changing what the one before said. Your words stay with
    // that one, and aren't taken for a change of the new ones.
    @Test func aBoxStaysWithItsOwnReview() async throws {
        try reviewed("a", [], summary: "One row is lost.")
        try await load()
        findings.edit(nil)
        findings.type(nil, "Two rows are lost.")
        try reviewed("a", [], id: "later", summary: "Nothing is lost.")
        #expect(findings.box(nil) == nil && findings.text(nil) == "Nothing is lost.")
        findings.type(nil, "Three rows are lost.")
        let saved = workspace.review.runs
        expectEqual(saved.first { $0.id == "run" }?.editedSummary, "Two rows are lost.")
        expectEqual(saved.first { $0.id == "later" }.map(\.editedSummary), .some(nil))
        findings.edit(nil)
        expectEqual(findings.text(nil), "Nothing is lost.")
    }

    // A newer review doesn't make the words of an older one yours.
    @Test func theAgentsWordsStayItsOwnAfterItsNextReview() async throws {
        try reviewed("a", [finding(3, "Off by one.")])
        try await load()
        await waitUntil { !findings.cards.isEmpty }
        findings.addToReview("run-0")
        try reviewed("a", [], id: "later")
        expectEqual(findings.run?.id, "later")
        let note = try #require(writing.draft.comments.first)
        #expect(findings.isAgentsWords(note))
        // The sheet counts them the same way.
        expectEqual(findings.agentsWords, 1)
        expectEqual(AgentReviewText.agentsWords(1), "1 unedited comment from Huginn")
        writing.edit(note.id)
        writing.type(note.id, "It's off by one.")
        writing.finish(note.id)
        #expect(findings.agentsWords == 0 && AgentReviewText.agentsWords(0) == nil)
    }

    // MARK: - The summary

    private var summary: String { workspace.review.draft.summary }

    @Test func theVerdictIsOnlySomethingToRead() async throws {
        try reviewed("a", [], note: " Check the import. ", summary: "One row is lost.")
        try await load()
        let run = try #require(findings.run)
        expectEqual(
            AgentReviewText.verdict(run), "Huginn suggests: Request changes - it loses a row.")
        #expect(findings.note == "Check the import." && findings.summary == "One row is lost.")
        // Reading it puts nothing in your draft.
        expectEqual(workspace.review.draft, ReviewDraft())
        try reviewed("a", [])
        #expect(findings.note == nil && findings.summary == nil && !findings.isInSummary)
    }

    @Test func theSummaryGoesAfterYoursAndComesOutAgain() async throws {
        try reviewed("a", [], summary: "One row is lost.")
        try await load()
        workspace.review.draft.summary = "Thanks for this."
        findings.addToSummary()
        #expect(summary == "Thanks for this.\n\nOne row is lost." && findings.isInSummary)
        // Once is enough.
        findings.addToSummary()
        expectEqual(summary, "Thanks for this.\n\nOne row is lost.")
        // What you typed since stays.
        workspace.review.draft.summary += "\n\nSee line 3."
        files.undo.undo()
        #expect(summary == "Thanks for this.\n\nSee line 3." && !findings.isInSummary)
        files.undo.redo()
        expectEqual(summary, "Thanks for this.\n\nSee line 3.\n\nOne row is lost.")
        // Once you've changed the text it's yours, and Cmd+Z leaves it alone.
        workspace.review.draft.summary = "Thanks for this. Two rows are lost."
        files.undo.undo()
        expectEqual(summary, "Thanks for this. Two rows are lost.")
    }

    @Test func aFindingAboutAllOfItGoesIntoTheSummary() async throws {
        try reviewed("a", [finding(nil, "No tests."), finding(3, "Off by one.")])
        try await load()
        #expect(findings.whyNot(findings.open[0]) == nil)
        // Only this kind does.
        findings.addToSummary("run-1")
        findings.addToReview("run-0")
        #expect(summary.isEmpty && workspace.review.draft.comments.isEmpty)
        findings.addToSummary("run-0")
        #expect(summary == "No tests." && state(0) == .drafted)
        expectEqual(findings.open.map(\.id), ["run-1"])
        workspace.review.draft.summary += "\n\nThanks."
        files.undo.undo()
        #expect(summary == "Thanks." && state(0) == .included && findings.open.count == 2)
        // Deleting the draft gives it back as well.
        findings.addToSummary("run-0")
        workspace.review.changeDraft { $0.delete() }
        #expect(summary.isEmpty && state(0) == .open)
    }

    // A result from before Bifrost took AI credit out can still have it. None of it goes into your
    // draft (docs/behaviour/reviews.md, "AI credit").
    @Test func aResultGoesInWithoutAICredit() async throws {
        let credit = "\n\nGenerated with Claude Code"
        try reviewed(
            "a", [finding(3, "Off by one." + credit), finding(nil, "No tests." + credit)],
            summary: "One row is lost." + credit)
        try await load()
        findings.addToReview("run-0")
        expectEqual(workspace.review.draft.comments.map(\.text), ["Off by one."])
        findings.addToSummary("run-1")
        findings.addToSummary()
        expectEqual(summary, "No tests.\n\nOne row is lost.")
    }

    // What's about the whole pull request is one comment in your draft, with what a comment has.
    @Test func theDraftHasItAsAComment() async throws {
        try reviewed("a", [finding(nil, "No tests.")], summary: "One row is lost.")
        try await load()
        let id = ReviewWriting.summary
        findings.add("run-0")
        findings.edit(nil)
        findings.type(nil, "Two rows are lost.")
        findings.cancel(nil)
        findings.add(nil)
        expectEqual(summary, "No tests.\n\nOne row is lost.")
        #expect(findings.inSummary.map(\.id) == ["run-0"] && findings.hasAgentsSummary)
        #expect(findings.isSummaryAgentsWords && findings.isInSummary)
        expectEqual(workspace.page.draftLines.map(\.goal), [.draft(id)])
        // Changing the agent's words doesn't bring them back beside yours.
        writing.edit(id)
        writing.type(id, "No tests for lost rows.")
        #expect(findings.open.isEmpty && findings.isInSummary && !findings.isSummaryAgentsWords)
        // Something else over all of them does, until Cancel.
        writing.type(id, "Tests, please.")
        #expect(findings.open.map(\.id) == ["run-0"] && !findings.isInSummary)
        writing.cancel(id)
        #expect(summary == "No tests.\n\nOne row is lost." && !writing.isOpen(id))
        #expect(findings.open.isEmpty && findings.isInSummary)
        writing.edit(id)
        writing.type(id, "No tests for lost rows.")
        writing.finish(id)
        // Deleting it does, and Cmd+Z takes it back.
        writing.delete(id)
        #expect(summary.isEmpty && state(0) == .open && !findings.isInSummary)
        files.undo.undo()
        expectEqual(summary, "No tests for lost rows.")
    }

    @Test func undoingADeleteTakesTheFindingsAlong() async throws {
        try reviewed("a", [finding(nil, "No tests.")], summary: "One row is lost.")
        try await load()
        click { findings.add("run-0") }
        click { findings.add(nil) }
        click { writing.delete(ReviewWriting.summary) }
        #expect(findings.open.count == 1 && !findings.hasAgentsSummary)
        files.undo.undo()
        expectEqual(summary, "No tests.\n\nOne row is lost.")
        #expect(findings.open.isEmpty && findings.hasAgentsSummary)
    }

    // It's drafted still, as its words are in there.
    @Test func aFindingYouWroteOnInTheSummaryStaysThere() async throws {
        try reviewed("a", [finding(nil, "Do not merge")])
        try await load()
        findings.addToSummary("run-0")
        workspace.review.draft.summary += " until the migration has completed."
        files.undo.undo()
        expectEqual(summary, "Do not merge until the migration has completed.")
        #expect(state(0) == .drafted && findings.open.isEmpty)
    }

    // What comes out is a paragraph that's still as it was put in, and the only one that reads
    // like that. Everything else stays, as half a sentence of yours is worse than one too many.
    @Test func onlyWhatIsStillAsItWasComesOut() {
        let text = "Do not merge"
        let cases: [(before: String, now: String, left: String?)] = [
            ("", "Do not merge", ""),
            ("", "Do not merge\n", ""),
            ("", "Do not merge\n\nThanks.", "Thanks."),
            ("Hi.", "Hi.\n\nDo not merge", "Hi."),
            ("Hi.", "Hi there.\n\nDo not merge\n\nThanks.", "Hi there.\n\nThanks."),
            ("Hi.\n", "Hi.\n\nDo not merge", "Hi.\n"),
            // You've written on in it, at either end or in the middle.
            ("", "Do not merge until the migration has completed.", nil),
            ("", "Do not merge\nuntil the migration has completed.", nil),
            ("", "Please: Do not merge", nil),
            ("Hi.", "Hi.\n\nDo not merge yet.", nil),
            ("Hi.", "Hi.\n\nDo not ever merge", nil),
            // The same words are there twice, and either could be the ones that were put in.
            ("Do not merge", "Do not merge\n\nDo not merge", nil),
            ("", "Do not merge\n\nAs I said: Do not merge", nil),
            ("I said Do not merge.", "I said Do not merge.\n\nDo not merge", nil),
            ("", "", nil),
        ]
        for (before, now, left) in cases {
            let added = AgentReviewText.adding(text, to: before).added
            expectEqual(AgentReviewText.taking(added, outOf: now), left, "\(now)")
        }
        // The two copies share a word.
        #expect(AgentReviewText.taking("a b a", outOf: "a b a b a") == nil)
    }

    @Test func theSummaryStaysWhileASubmissionIsOpen() async throws {
        try reviewed("a", [finding(nil, "No tests.")], summary: "One row is lost.")
        try await load()
        var draft = ReviewDraft()
        draft.summary = "Thanks."
        let base = try commit("b")
        let now = PRNow(
            key: try Workspace.key(1), head: try commit("a"), target: "main", tip: base)
        let list = try Submission.list(
            draft, .comment, on: now, mergeBases: [base], account: "viewer-a", isOwn: false,
            known: [], at: Workspace.now, shows: { _ in true }
        ).get()
        workspace.review.draft = draft
        let started = workspace.review.start(list)
        #expect(started && findings.whyNoSummary == AgentReviewText.isSubmitting)
        findings.addToSummary()
        findings.addToSummary("run-0")
        #expect(summary == "Thanks." && findings.open.count == 1)
    }

    // GitHub takes no comment on a line outside the diff, so it goes where the ones about the whole
    // pull request go and says itself which line it's about. After a push it's no different.
    @Test(arguments: ["a", "c"])
    func oneOutsideTheDiffGoesIntoTheSummary(_ commit: String) async throws {
        try reviewed(
            commit, [finding(110, "Off by one.", onDiff: false), finding(3, "Lost.")])
        try await load()
        await waitUntil { !findings.cards.isEmpty }
        #expect(findings.whyNot(findings.open[0]) == nil)
        // Never as a comment, as GitHub would refuse the whole review for it.
        findings.addToReview("run-0")
        #expect(workspace.review.draft.comments.isEmpty && state(0) == .included)
        findings.add("run-0")
        let text = "`\(path)` line 110: Off by one."
        #expect(summary == text && state(0) == .drafted && card("run-0") == nil)
        #expect(workspace.review.draft.comments.isEmpty && findings.isSummaryAgentsWords)
        // The sheet names it before it goes, like a comment that's still as the agent wrote it.
        expectEqual(findings.agentsWords, 1)
        expectEqual(findings.inSummary.map(\.id), ["run-0"])
        files.undo.undo()
        #expect(summary.isEmpty && state(0) == .included && findings.inSummary.isEmpty)
        // Your own words go in the same way, and clearing the summary gives it back.
        findings.edit("run-0")
        findings.type("run-0", "Off by two.")
        findings.add("run-0")
        expectEqual(summary, "`\(path)` line 110: Off by two.")
        #expect(!findings.isSummaryAgentsWords)
        writing.delete(ReviewWriting.summary)
        #expect(summary.isEmpty && state(0) == .open)
    }

    // The summary says nothing about a finding that became a comment, so what happens to the one
    // leaves the other alone, also after a restart.
    @Test func aCommentStaysOneWhenTheSummaryGoes() async throws {
        try reviewed("a", [finding(110, "Off by one.", onDiff: false), finding(3, "Lost.")])
        try await load()
        findings.add("run-0")
        findings.add("run-1")
        let saved = workspace.review
        let read = SavedReview.read(
            try JSONEncoder().encode(saved.json(try Workspace.key(1))))
        expectEqual(read, .review(saved))
        expectEqual(findings.inSummary.map(\.id), ["run-0"])
        writing.delete(ReviewWriting.summary)
        #expect(state(0) == .open && state(1) == .drafted)
    }

    // The lines moved out of the diff with a push, or the base did.
    @Test func oneThatWasInTheDiffCanGoInToo() async throws {
        try reviewed("a", [finding(110, "Off by one.")])
        try await load()
        await waitUntil { !findings.cards.isEmpty }
        findings.add("run-0")
        expectEqual(summary, "`\(path)` line 110: Off by one.")
    }
}
