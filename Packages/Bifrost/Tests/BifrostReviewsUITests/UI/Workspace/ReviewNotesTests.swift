import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Your private notes in the review window (docs/behaviour/review-window.md, "Notes").
@Suite("private notes in a review", .testTimeLimit)
@MainActor
struct ReviewNotesTests {
    private struct Broken: Error {}

    private let workspace: Workspace
    private var notes: ReviewNotes { workspace.page.notes }
    private var writing: ReviewWriting { workspace.page.writing }
    private var files: FilesPage { workspace.page.files }
    private var review: SavedReview { workspace.review }
    private let path = "Sources/File0.swift"

    init() throws { workspace = try Workspace() }

    private func place(_ line: Int, _ side: DiffSide = .right, from: Int? = nil) -> FindingPlace {
        FindingPlace(path: path, line: line, side: side, startLine: from)
    }

    private func load() async throws {
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await files.loading?.value
        files.heard(.needs(path: path))
        await files.diffs[path]?.value
        #expect(files.changes == .shown && files.file(path)?.diff != nil)
    }

    private func write(_ text: String, on place: FindingPlace) throws -> UUID {
        notes.write(on: place)
        let id = try #require(notes.all.last?.id)
        #expect(notes.isOpen(id, in: .code) && writing.focus == id)
        notes.type(id, text)
        return id
    }

    private func card(_ id: UUID) -> CardPlace? {
        notes.cards.first { $0.id == WritingCardID.privateNote(id).text }
    }

    // MARK: - Writing

    @Test func aNoteIsSavedAsYouWriteIt() async throws {
        try await load()
        let id = try write("Ask about", on: place(5, from: 3))
        #expect(review.notes.map(\.text) == ["Ask about"] && review.draft == ReviewDraft())
        expectEqual(card(id)?.under?.line, 5)
        expectEqual(review.notes.first?.anchor?.text, "let line3 = 3\nlet line4 = 4\nlet line5 = 5")
        notes.write(on: place(8))
        expectEqual(notes.all.count, 2)
        // Another pull request and back. Only the empty one is gone.
        workspace.page.open(try Workspace.key(2))
        #expect(notes.all.isEmpty && notes.cards.isEmpty && writing.focus == nil)
        try await load()
        #expect(notes.all.map(\.id) == [id] && !notes.isOpen(id, in: .code))
        // N on those lines goes on with it, and what's in the box when the window closes stays.
        notes.write(on: place(5, from: 3))
        #expect(notes.all.count == 1 && notes.isOpen(id, in: .code))
        notes.type(id, "Ask about this")
        workspace.page.stop()
        expectEqual(review.notes.map(\.text), ["Ask about this"])
    }

    // The code and the panel show the same note beside each other.
    @Test func oneNoteHasOneBox() async throws {
        try await load()
        let id = try write("Here", on: place(3))
        notes.edit(id, in: .panel)
        #expect(notes.isOpen(id, in: .panel) && !notes.isOpen(id, in: .code))
        notes.close(id)
        #expect(!notes.isOpen(id, in: .panel) && notes.note(id)?.text == "Here")
        notes.writeOnAll()
        let whole = try #require(notes.all.last)
        #expect(whole.anchor == nil && notes.spot(whole) == .whole && card(whole.id) == nil)
        notes.writeOnAll()
        expectEqual(notes.all.count, 2)
    }

    @Test func thePanelLeadsToTheLines() async throws {
        try await load()
        _ = try write("Here", on: place(3))
        workspace.page.section = .overview
        let window = hosted(NotesView(page: workspace.page), NSSize(width: 320, height: 400))
        defer { window.close() }
        let host = try #require(window.contentView)
        await waitUntil { host.element("Open file") != nil }
        _ = host.element("Open file")?.accessibilityPerformPress?()
        expectEqual(workspace.page.section, .files)
    }

    @Test func aDeletedOrClearedNoteComesBack() async throws {
        try await load()
        let id = try write("Here", on: place(3))
        notes.delete(id)
        #expect(review.notes.isEmpty && card(id) == nil)
        files.undo.undo()
        #expect(notes.note(id)?.text == "Here" && card(id)?.under?.line == 3)
        notes.edit(id, in: .code)
        notes.type(id, "")
        notes.close(id)
        #expect(review.notes.isEmpty)
        files.undo.undo()
        expectEqual(notes.note(id)?.text, "Here")
        // Cmd+Z doesn't go along to another pull request, so there it's put back.
        notes.edit(id, in: .code)
        notes.type(id, "")
        workspace.page.open(try Workspace.key(2))
        expectEqual(review.notes.map(\.text), ["Here"])
    }

    // Also where GitHub takes no comment, and once it's merged.
    @Test func aNoteCanGoOnAnyLineOfThePullRequest() async throws {
        workspace.head.read.state = .merged
        try await load()
        await workspace.poll()
        #expect(writing.refusal(place(3)) != nil)
        let id = try write("For next time", on: place(3))
        #expect(writing.refused == nil)
        expectEqual(notes.whyNot(try #require(notes.note(id))), "This pull request is merged.")
        notes.addToReview(id)
        #expect(review.draft.comments.isEmpty && review.notes.count == 1)
        workspace.source.trouble = .shut(.later)
        notes.write(on: place(4))
        #expect(writing.refused?.why == .draft(.shut(.later)) && notes.all.count == 1)
        notes.writeOnAll()
        expectEqual(notes.all.count, 1)
    }

    @Test func anOldLineOfAnotherComparisonTakesNone() async throws {
        workspace.reviewed = [try Workspace.key(1)]
        try await load()
        #expect(files.isSince)
        notes.write(on: place(3, .left))
        #expect(writing.refused?.why == .allChanges && notes.all.isEmpty)
    }

    // MARK: - After a push

    @Test func afterAPushItFollowsItsLinesOrSaysSo() async throws {
        try await load()
        let moved = try write("Moved", on: place(3))
        let gone = try write("Gone", on: place(5))
        workspace.links.move = { _, all, now in
            all.map {
                guard $0.place.line == 3 else { return nil }
                var anchor = $0
                anchor.commit = now.bases.head
                anchor.place.line = 8
                return anchor
            }
        }
        let before = review.notes
        let old = try Workspace.facts(try Workspace.key(1))
        let head = try #require(CommitID(String(repeating: "c", count: 40)))
        files.show(
            Workspace.comparison(
                PRNow(key: old.key, head: head, target: old.target, tip: old.tip), files: 3))
        await waitUntil { card(moved)?.under?.line == 8 && card(gone) != nil }
        #expect(card(gone)?.under == nil)
        expectEqual(notes.spot(try #require(notes.note(gone))), .changed)
        // The file still says where you wrote them.
        expectEqual(review.notes, before)
        // As comments, one is on its new line and the other waits for you to place it.
        notes.addToReview(moved)
        notes.addToReview(gone)
        expectEqual(writing.note(moved)?.anchor.place.line, 8)
        expectEqual(writing.note(moved).map(writing.isPlaced), true)
        expectEqual(writing.unplaced.map(\.id), [gone])
    }

    @Test func linesThatCannotBeReadAreNotCalledChanged() async throws {
        let commit = try #require(CommitID(String(repeating: "c", count: 40)))
        let base = try #require(CommitID(String(repeating: "b", count: 40)))
        let note = PrivateNote(
            anchor: Anchor(commit: commit, base: base, place: place(3), text: "let line3 = 3"),
            text: "Here")
        workspace.review.notes = [note]
        workspace.links.move = { _, _, _ in throw Broken() }
        try await load()
        await waitUntil { card(note.id) != nil }
        #expect(notes.spot(note) == .lost && card(note.id)?.under == nil)
    }

    // MARK: - Into your draft

    @Test func aNoteBecomesACommentAndComesBack() async throws {
        try await load()
        let id = try write("Use a set.", on: place(3))
        notes.addToReview(id)
        let comment = try #require(writing.note(id))
        #expect(comment.finished && comment.text == "Use a set." && comment.finding == nil)
        #expect(comment.anchor.place == place(3) && review.notes.isEmpty && card(id) == nil)
        #expect(!writing.isOpen(id) && review.draft.comments.count == 1)
        // It's edited like any other, and comes back with what it says by then.
        writing.edit(id)
        writing.type(id, "Use a set here.")
        writing.finish(id)
        files.undo.undo()
        #expect(review.draft.comments.isEmpty)
        #expect(notes.note(id)?.text == "Use a set here." && card(id)?.under?.line == 3)
        files.undo.redo()
        #expect(review.notes.isEmpty && writing.note(id)?.text == "Use a set here.")
        // Once it's sent there's nothing to bring back.
        workspace.review.draft.comments = []
        files.undo.undo()
        #expect(review.notes.isEmpty)
    }

    @Test func aNoteAboutAllOfItGoesIntoTheSummary() async throws {
        try await load()
        workspace.review.draft.summary = "Two points."
        notes.writeOnAll()
        let id = try #require(notes.all.first?.id)
        notes.type(id, "No tests.")
        notes.addToReview(id)
        #expect(review.notes.count == 1 && review.draft.comments.isEmpty)
        notes.addToSummary(id)
        #expect(review.draft.summary == "Two points.\n\nNo tests." && review.notes.isEmpty)
        files.undo.undo()
        #expect(review.draft.summary == "Two points." && review.notes.map(\.text) == ["No tests."])
    }

    // Written on in the summary it's your own sentence, and half of it is worse than all of it.
    @Test func aNoteYouWroteOnInTheSummaryStaysThere() async throws {
        try await load()
        notes.writeOnAll()
        let id = try #require(notes.all.first?.id)
        notes.type(id, "Do not merge")
        notes.addToSummary(id)
        workspace.review.draft.summary += " until the migration has completed."
        files.undo.undo()
        expectEqual(review.draft.summary, "Do not merge until the migration has completed.")
        #expect(review.notes.isEmpty)
    }

    // The sheet lists the one you're still writing too.
    @Test func theSheetSaysWhatStays() async throws {
        func stays() -> [String] {
            SheetText.staying(review.draft, notes: notes.all, findings: []) { _ in nil }
                .map { "\($0.kind.rawValue) \($0.text)" }
        }
        try await load()
        #expect(stays().isEmpty)
        _ = try write("Here", on: place(3))
        expectEqual(stays(), ["Note Here"])
        notes.close(try write("There", on: place(4)))
        notes.write(on: place(6))
        expectEqual(stays(), ["Note Here", "Note There"])
        // They're no reason for the button to say that something isn't sent.
        expectEqual(writing.submitTitle, "Submit review")
    }

    @Test func yourOwnPullRequestHasThemToo() async throws {
        workspace.source.list.account = "user-a"
        try await load()
        #expect(writing.submitTitle.hasPrefix("Submit comments"))
        let id = try write("Check this again", on: place(3))
        expectEqual(review.notes.map(\.id), [id])
    }
}
