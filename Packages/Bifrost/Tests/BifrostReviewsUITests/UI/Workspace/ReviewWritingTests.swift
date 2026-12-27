import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// What you write in the review window, without a window (docs/behaviour/review-window.md,
// "Writing").
@Suite("writing in a review", .testTimeLimit)
@MainActor
struct ReviewWritingTests {
    private struct Broken: Error {}

    private let workspace: Workspace
    private var writing: ReviewWriting { workspace.page.writing }
    private var files: FilesPage { workspace.page.files }
    private let path = "Sources/File0.swift"

    init() throws { workspace = try Workspace() }

    private func place(_ line: Int, _ side: DiffSide = .right, from: Int? = nil) -> FindingPlace {
        FindingPlace(path: path, line: line, side: side, startLine: from)
    }

    private func comment(_ id: String, at seconds: Double) throws -> PRComment {
        PRComment(
            id: try #require(NodeID(id)), databaseID: 1,
            author: Author(login: "user-b", isBot: false, association: .member), body: "Why?",
            createdAt: Workspace.now.addingTimeInterval(seconds))
    }

    private func thread(
        _ id: String, line: Int?, side: DiffSide? = .right, isResolved: Bool = false,
        isOutdated: Bool = false, comments: [PRComment]
    ) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: isResolved, path: path, line: line,
                comments: comments),
            isOutdated: isOutdated, diffHunk: "", viewerCanReply: true, side: side,
            viewerCanResolve: true)
    }

    // The first pull request on its files, with the lines of the first of them.
    private func load() async throws {
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await files.loading?.value
        files.heard(.needs(path: path))
        await files.diffs[path]?.value
        await workspace.page.facts.talkRead?.value
        #expect(files.changes == .shown && files.file(path)?.diff != nil)
    }

    private func pushed() throws -> Comparison {
        let old = try Workspace.facts(try Workspace.key(1))
        let head = try #require(CommitID(String(repeating: "c", count: 40)))
        return Workspace.comparison(
            PRNow(key: old.key, head: head, target: old.target, tip: old.tip), files: 3)
    }

    private func begin(_ line: Int, _ text: String) throws -> UUID {
        writing.comment(on: place(line))
        let id = try #require(workspace.review.draft.comments.last?.id)
        #expect(writing.isOpen(id) && writing.focus == id)
        writing.type(id, text)
        return id
    }

    private func card(_ id: WritingCardID) -> CardPlace? {
        writing.cards.first { $0.id == id.text }
    }

    // MARK: - Nothing typed is gone

    @Test func whatIsTypedStaysWhateverClosesTheBox() async throws {
        try await load()
        let id = try begin(3, "Half a tho")
        expectEqual(workspace.review.draft.comments.first?.text, "Half a tho")
        let empty = try #require(
            {
                writing.comment(on: place(5))
                return workspace.review.draft.comments.last?.id
            }())
        // Another pull request and back. Only the empty one is gone.
        workspace.page.open(try Workspace.key(2))
        #expect(writing.draft == ReviewDraft() && writing.cards.isEmpty)
        try await load()
        #expect(writing.note(id)?.text == "Half a tho" && writing.note(empty) == nil)
        #expect(writing.isOpen(id) && writing.focus == nil)
        writing.type(id, "Half a thought")
        // Another view and Esc.
        workspace.page.section = .overview
        writing.close(id)
        #expect(!writing.isOpen(id) && writing.note(id)?.text == "Half a thought")
        expectEqual(writing.note(id)?.finished, false)
        // The window.
        writing.edit(id)
        workspace.page.stop()
        expectEqual(workspace.review.draft.comments.map(\.text), ["Half a thought"])
    }

    @Test func aPushLeavesTheTextWhereItCanBeSeen() async throws {
        try await load()
        let id = try begin(3, "Here")
        writing.finish(id)
        files.show(try pushed())
        writing.type(id, "Here too")
        #expect(writing.unplaced.map(\.id) == [id] && !writing.hasMoved)
        let shown = try #require(card(.note(id)))
        #expect(shown.path == path && shown.under == nil)
        // It can't be moved, as that failed, and then because the line reads otherwise.
        workspace.links.move = { _, _, _ in throw Broken() }
        writing.moveDraft()
        await writing.moving?.value
        #expect(writing.moveProblem != nil && writing.unplaced.count == 1 && !writing.isMoving)
        workspace.links.move = { _, all, _ in all.map { _ in nil } }
        writing.moveDraft()
        await writing.moving?.value
        #expect(writing.moveProblem == nil && writing.hasMoved && writing.unplaced.count == 1)
        // By hand it goes to the line you're on.
        files.heard(.needs(path: path))
        await files.diffs[path]?.value
        #expect(!writing.canMoveHere)
        let line = LinePlace(path: path, side: .right, line: 9)
        files.heard(.moved(caret: line, selection: [place(9)]))
        #expect(writing.canMoveHere)
        writing.moveHere(id)
        #expect(writing.unplaced.isEmpty && card(.note(id))?.under == line)
        expectEqual(writing.note(id)?.text, "Here too")
    }

    @Test func movingTheDraftTakesTheLinesAlong() async throws {
        try await load()
        let id = try begin(3, "Here")
        let next = try pushed()
        let head = next.bases.head
        files.show(next)
        workspace.links.move = { _, all, _ in
            all.map {
                var anchor = $0
                anchor.commit = head
                anchor.place.line += 4
                return anchor
            }
        }
        writing.moveDraft()
        await writing.moving?.value
        #expect(writing.unplaced.isEmpty && writing.note(id)?.anchor.place.line == 7)
        expectEqual(card(.note(id))?.under?.line, 7)
    }

    // MARK: - A box

    @Test func aFinishedTextIsUnfinishedOnlyWhileItDiffers() async throws {
        try await load()
        let id = try begin(3, "Use a set.")
        expectEqual(writing.note(id)?.finished, false)
        writing.finish(id)
        #expect(writing.note(id)?.finished == true && !writing.isOpen(id))
        writing.edit(id)
        expectEqual(writing.note(id)?.finished, true)
        writing.type(id, "Use a set")
        expectEqual(writing.note(id)?.finished, false)
        writing.type(id, "Use a set.")
        expectEqual(writing.note(id)?.finished, true)
        writing.type(id, " ")
        writing.finish(id)
        #expect(writing.note(id) == nil && writing.cards.isEmpty)
    }

    @Test func anUnfinishedOneOpensAgainInsteadOfASecond() async throws {
        try await load()
        let id = try begin(3, "One")
        writing.close(id)
        writing.comment(on: place(3, from: 3))
        #expect(workspace.review.draft.comments.count == 1 && writing.isOpen(id))
        // A finished one is a comment of its own.
        writing.finish(id)
        writing.comment(on: place(3))
        expectEqual(workspace.review.draft.comments.count, 2)
    }

    @Test func aDeletedCommentComesBack() async throws {
        try await load()
        let id = try begin(3, "Use a set.")
        writing.finish(id)
        writing.delete(id)
        #expect(workspace.review.draft.comments.isEmpty)
        files.undo.undo()
        #expect(writing.note(id)?.text == "Use a set." && card(.note(id)) != nil)
        files.undo.redo()
        #expect(workspace.review.draft.comments.isEmpty)
    }

    // One that's in your draft is finished whatever you do in its box.
    @Test func cancelPutsTheOldWordsBack() async throws {
        try await load()
        writing.comment(on: FindingPlace(path: path, line: 3, side: .right))
        let id = try #require(writing.draft.comments.first?.id)
        writing.type(id, "Why?")
        // There's nothing to go back to yet.
        #expect(!writing.isChanging(id))
        writing.finish(id)
        writing.edit(id)
        writing.type(id, "Why not?")
        // Edit again, from the panel, doesn't make that the old one.
        writing.edit(id)
        #expect(writing.isChanging(id) && writing.note(id)?.finished == false)
        writing.cancel(id)
        #expect(writing.note(id)?.text == "Why?" && writing.note(id)?.finished == true)
        #expect(!writing.isOpen(id) && !writing.isChanging(id))
        files.undo.undo()
        #expect(writing.note(id)?.text == "Why not?" && writing.note(id)?.finished == true)
        files.undo.redo()
        expectEqual(writing.note(id)?.text, "Why?")
    }

    // The sheet has the summary from then on. What's been sent never comes back into the draft, and
    // what you wrote in the sheet stays.
    @Test(arguments: ["", "Rewritten in the sheet"])
    func cancelLeavesTheSummaryToTheSheet(_ now: String) async throws {
        workspace.review.draft.summary = "Looks good"
        try await load()
        writing.edit(ReviewWriting.summary)
        #expect(writing.isChanging(ReviewWriting.summary))
        writing.closeSummary()
        workspace.review.draft.summary = now
        writing.cancel(ReviewWriting.summary)
        expectEqual(workspace.review.draft.summary, now)
        #expect(!writing.isOpen(ReviewWriting.summary) && writing.focus == nil)
    }

    // Cmd+Z doesn't go along to another pull request, so an empty box there would be all that's
    // left of what you had in your draft.
    @Test func aClearedCommentIsThereAgainWhenYouLeave() async throws {
        let conversation = try #require(NodeID("T1"))
        workspace.talk.threads = [try thread("T1", line: 4, comments: [try comment("C1", at: 0)])]
        try await load()
        let (id, new) = (try begin(3, "Use a set."), try begin(5, "Half"))
        writing.reply(to: conversation)
        let reply = try #require(writing.reply(in: conversation)?.id)
        writing.type(reply, "Because.")
        for id in [id, reply] {
            writing.finish(id)
            writing.edit(id)
            writing.type(id, "")
        }
        // This one was never in it.
        writing.type(new, " ")
        workspace.page.open(try Workspace.key(2))
        let draft = workspace.review.draft
        #expect(draft.comments.map(\.text) == ["Use a set."] && draft.comments[0].finished)
        #expect(draft.replies.map(\.text) == ["Because."] && draft.replies[0].finished)
        #expect(!writing.isOpen(id) && !writing.isChanging(id) && !writing.isOpen(reply))
    }

    // What you'd type while it's on its way wouldn't be kept.
    @Test func whatIsBeingSentHasNoBox() async throws {
        workspace.source.list.account = "viewer-a"
        try await load()
        await workspace.page.facts.talkRead?.value
        let id = try begin(3, "Use a set.")
        writing.finish(id)
        writing.edit(id)
        #expect(writing.hasBox(id))
        let facts = try #require(writing.submitFacts)
        let list = try Submission.list(
            writing.draft, .comment, on: facts.now, mergeBases: facts.mergeBases,
            account: "viewer-a", isOwn: false, known: [], at: Workspace.now, shows: { _ in true }
        ).get()
        let started = workspace.review.start(list)
        #expect(started)
        #expect(writing.isOpen(id) && !writing.hasBox(id))
        workspace.review.submission = nil
        #expect(writing.hasBox(id))
    }

    @Test func aClearedCommentComesBackAsItWas() async throws {
        try await load()
        let id = try begin(3, "Use a set.")
        writing.finish(id)
        writing.edit(id)
        writing.type(id, "")
        writing.close(id)
        #expect(workspace.review.draft.comments.isEmpty)
        files.undo.undo()
        #expect(writing.note(id)?.text == "Use a set." && writing.note(id)?.finished == true)
    }

    @Test func aSuggestionStartsFromTheLines() async throws {
        try await load()
        writing.comment(on: place(4, from: 3))
        let id = try #require(workspace.review.draft.comments.first?.id)
        writing.suggest(id)
        expectEqual(
            writing.note(id)?.text,
            "```suggestion\nlet line3 = 3\nlet line4 = 4\n```")
        expectEqual(writing.note(id)?.anchor.text, "let line3 = 3\nlet line4 = 4")
    }

    // The caret waits at the header there, and a box nobody sees would hold back every key.
    @Test func aKeyInAFoldedFileOnlyOpensIt() async throws {
        try await load()
        files.toggleViewed(path)
        expectEqual(files.file(path)?.folded, true)
        files.heard(
            .moved(caret: LinePlace(path: path, side: .right, line: 1), selection: []))
        writing.comment()
        #expect(workspace.review.draft.comments.isEmpty && writing.focus == nil)
        expectEqual(files.file(path)?.folded, false)
    }

    // MARK: - Lines that take none

    @Test func aLineThatTakesNoneSaysWhy() async throws {
        try await load()
        writing.comment(on: place(110))
        #expect(writing.refused?.why == .outside && workspace.review.draft.comments.isEmpty)
        expectEqual(card(.refusal)?.under?.line, 110)
        // A line that does takes it away.
        _ = try begin(3, "Here")
        #expect(writing.refused == nil && card(.refusal) == nil)
        workspace.source.trouble = .shut(.later)
        expectEqual(writing.refusal(place(3)), .draft(.shut(.later)))
        // A save that fails is tried again, so you can go on.
        workspace.source.trouble = .unsaved
        #expect(writing.refusal(place(3)) == nil)
        workspace.head.read.state = .merged
        await workspace.poll()
        expectEqual(writing.refusal(place(3)), .notOpen(.merged))
    }

    @Test func anOldLineOfAnotherComparisonTakesNone() async throws {
        workspace.reviewed = [try Workspace.key(1)]
        try await load()
        #expect(files.isSince)
        expectEqual(writing.refusal(place(3, .left)), .allChanges)
        #expect(writing.refusal(place(3)) == nil)
    }

    // MARK: - Conversations

    // Nobody could untick it any more, and it would hold the whole submission.
    @Test func aTickGoesWithItsConversation() async throws {
        let (first, second) = (try #require(NodeID("T1")), try #require(NodeID("T2")))
        let stays = try thread("T2", line: 6, comments: [try comment("C2", at: 0)])
        workspace.talk.threads = [
            try thread("T1", line: 4, comments: [try comment("C1", at: 0)]), stays,
        ]
        try await load()
        writing.resolve(first, true)
        writing.resolve(second, true)
        // With only a part of them nobody can tell whether it's gone.
        workspace.talk.threads = [stays]
        workspace.talk.truncated = true
        await workspace.poll()
        await waitUntil { writing.thread(first) == nil }
        #expect(writing.isTicked(first))
        workspace.talk.truncated = false
        await workspace.poll()
        await waitUntil { !writing.isTicked(first) }
        #expect(writing.isTicked(second))
    }

    // Its page can still be there for a moment, and it never hears of what came since.
    @Test func aClosedWindowLeavesTheTicksOfTheNextOne() async throws {
        let (first, second) = (try #require(NodeID("T1")), try #require(NodeID("T2")))
        workspace.talk.threads = [try thread("T1", line: 4, comments: [try comment("C1", at: 0)])]
        try await load()
        writing.resolve(first, true)
        workspace.page.stop()
        workspace.talk.threads.append(
            try thread("T2", line: 6, comments: [try comment("C2", at: 0)]))
        // Another look at GitHub, or the next page would do with what the first one read.
        workspace.source.list.lastPoll = Workspace.now.addingTimeInterval(60)
        let next = ReviewPage(
            links: workspace.links, clock: workspace.clock, now: { Workspace.now }, zone: .gmt)
        defer { next.stop() }
        next.open(try Workspace.key(1))
        await next.facts.talkRead?.value
        next.writing.resolve(second, true)
        #expect(next.writing.isTicked(second))
        // The old page would do it in a turn of its own.
        for _ in 0..<50 { await Task.yield() }
        #expect(next.writing.isTicked(first) && next.writing.isTicked(second))
    }

    @Test func aConversationStandsUnderItsLine() async throws {
        workspace.talk.threads = [
            try thread("T1", line: 4, comments: [try comment("C1", at: 0)]),
            try thread("T2", line: nil, isOutdated: true, comments: [try comment("C2", at: 0)]),
            try thread("T3", line: nil, side: nil, comments: [try comment("C3", at: 0)]),
        ]
        try await load()
        let first = try #require(NodeID("T1"))
        await waitUntil { writing.cards.count == 2 }
        expectEqual(card(.conversation(first))?.under?.line, 4)
        #expect(card(.conversation(try #require(NodeID("T3"))))?.under == nil)
        // A push. What GitHub says now is about lines you don't see yet.
        workspace.talk.headSHA = try #require(CommitID(String(repeating: "c", count: 40)))
        workspace.talk.threads = [
            try thread("T1", line: 40, comments: [try comment("C1", at: 0)]),
            try thread("T4", line: 41, comments: [try comment("C4", at: 9)]),
        ]
        await workspace.poll()
        await waitUntil { card(.conversation(first)) != nil && writing.cards.count == 2 }
        expectEqual(card(.conversation(first))?.under?.line, 4)
        #expect(card(.conversation(try #require(NodeID("T4"))))?.under == nil)
    }

    // All the lines of one that's about several, and only for the ones that stand under them.
    @Test func theLinesOfACommentAreKnown() async throws {
        var long = try thread("T1", line: 6, comments: [try comment("C1", at: 0)])
        long.startLine = 4
        workspace.talk.threads = [
            long, try thread("T2", line: nil, side: nil, comments: [try comment("C2", at: 0)]),
        ]
        try await load()
        await waitUntil { writing.cards.count == 2 }
        expectEqual(writing.lines, [place(6, from: 4)])
        // After a push it's still about the lines you see.
        workspace.talk.headSHA = try #require(CommitID(String(repeating: "c", count: 40)))
        workspace.talk.threads[0].startLine = 40
        workspace.talk.threads[0].thread.line = 42
        await workspace.poll()
        await waitUntil { workspace.page.facts.talk?.value?.headSHA == workspace.talk.headSHA }
        writing.comment(on: place(8, from: 7))
        await waitUntil { writing.lines == [place(6, from: 4), place(8, from: 7)] }
    }

    @Test func aReplyKnowsWhatWasOnTheScreen() async throws {
        let id = try #require(NodeID("T1"))
        workspace.talk.threads = [try thread("T1", line: 4, comments: [try comment("C1", at: 0)])]
        try await load()
        writing.reply(to: id)
        let reply = try #require(writing.reply(in: id))
        #expect(reply.lastSeen == Workspace.now && writing.focus == reply.id)
        writing.type(reply.id, "Because")
        writing.resolve(id, true)
        // Another comment while you write. You've had it above the box when you finish.
        workspace.talk.threads = [
            try thread(
                "T1", line: 4, comments: [try comment("C1", at: 0), try comment("C2", at: 50)])
        ]
        await workspace.poll()
        expectEqual(writing.reply(in: id)?.lastSeen, Workspace.now)
        writing.finish(reply.id)
        let later = Workspace.now.addingTimeInterval(50)
        expectEqual(writing.reply(in: id)?.lastSeen, later)
        // The tick is from before it, and only a new one knows about it.
        expectEqual(workspace.review.draft.resolves.map(\.lastSeen), [Workspace.now])
        writing.resolve(id, false)
        #expect(workspace.review.draft.resolves.isEmpty && writing.reply(in: id) != nil)
        writing.resolve(id, true)
        expectEqual(workspace.review.draft.resolves.map(\.lastSeen), [later])
        // A second reply there is the first one.
        writing.reply(to: id)
        expectEqual(workspace.review.draft.replies.count, 1)
    }

    // What Bifrost takes as seen has to be on the screen, so one you've ticked or answered isn't
    // folded, wherever it is.
    @Test func whatYouAnswerIsShownWhole() async throws {
        let id = try #require(NodeID("T1"))
        func ask(_ ids: [String], isResolved: Bool = false) throws {
            let comments = try ids.enumerated().map { try comment($1, at: Double($0) * 50) }
            var full = try thread("T1", line: 4, isResolved: isResolved, comments: comments)
            full.thread.reviewID = NodeID("R1")
            workspace.talk.threads = [full]
        }
        workspace.talk.reviews = [
            PRReview(
                id: try #require(NodeID("R1")), databaseID: 1,
                author: Author(login: "user-b", isBot: false, association: .member),
                state: .approved, body: "", submittedAt: Workspace.now)
        ]
        try ask(["C1", "C2"])
        try await load()
        let page = workspace.page
        page.talkFolds.start(page.pr)
        page.talkFolds.fold(.talk(id), true)
        func isFolded() throws -> Bool {
            let talk = try #require(page.talkCards.first?.talks.first)
            return page.isFolded(TalkItem(talk), page.agentCards)
        }
        #expect(try isFolded() && page.talkOrder == [id])
        writing.resolve(id, true)
        let tick = try #require(workspace.review.draft.resolves.first)
        expectEqual(tick.lastSeen, Workspace.now.addingTimeInterval(50))
        #expect(try !isFolded() && page.talkOrder == [id])
        // A later question is there to read, and the tick doesn't claim that you had seen it. Nor
        // does it go away when somebody resolves it.
        try ask(["C1", "C2", "C3"], isResolved: true)
        await workspace.poll()
        #expect(try !isFolded() && page.talkOrder == [id])
        expectEqual(page.talkCards.first?.talks.first?.said.count, 3)
        expectEqual(workspace.review.draft.resolves.map(\.lastSeen), [tick.lastSeen])
        writing.resolve(id, false)
        #expect(try isFolded() && page.talkOrder.isEmpty)
        writing.reply(to: id)
        #expect(try !isFolded() && page.talkOrder == [id])
    }

    // You deleted one, and another is on its way there. The first can't go into that one, so Cmd+Z
    // has it for later.
    @Test func aDeletedReplyWaitsForTheOneThatIsSent() async throws {
        let conversation = try #require(NodeID("T1"))
        workspace.source.list.account = "viewer-a"
        workspace.talk.threads = [try thread("T1", line: 4, comments: [try comment("C1", at: 0)])]
        try await load()
        func reply(_ text: String) throws {
            writing.reply(to: conversation)
            let id = try #require(writing.reply(in: conversation)?.id)
            writing.type(id, text)
            writing.finish(id)
        }
        files.undo.groupsByEvent = false
        try reply("First.")
        files.undo.beginUndoGrouping()
        writing.delete(try #require(writing.reply(in: conversation)?.id))
        files.undo.endUndoGrouping()
        files.undo.groupsByEvent = true
        try reply("Second.")
        let facts = try #require(writing.submitFacts)
        let list = try Submission.list(
            writing.draft, .comment, on: facts.now, mergeBases: facts.mergeBases,
            account: "viewer-a", isOwn: false, known: [], at: Workspace.now, shows: { _ in true }
        ).get()
        let started = workspace.review.start(list)
        #expect(started)
        files.undo.undo()
        await waitUntil { files.undo.canUndo }
        #expect(!files.undo.canRedo)
        expectEqual(writing.draft.replies.map(\.text), ["Second."])
        workspace.review.submission = nil
        workspace.review.draft.replies = []
        files.undo.undo()
        expectEqual(writing.draft.replies.map(\.text), ["First."])
    }

    // It said why it didn't, and that's over once it does.
    @Test func aReasonGoesWhenItWorks() async throws {
        let id = try #require(NodeID("T1"))
        workspace.talk.threads = [try thread("T1", line: 4, comments: [try comment("C1", at: 0)])]
        try await load()
        for act in [{ writing.reply(to: id) }, { writing.resolve(id, true) }] {
            workspace.source.trouble = .shut(.later)
            act()
            #expect(writing.says[id] != nil && writing.draft == ReviewDraft())
            workspace.source.trouble = nil
            act()
            #expect(writing.says[id] == nil && writing.draft != ReviewDraft())
            workspace.review.draft = ReviewDraft()
        }
    }

    // The conversations take longer than the list, which knows whose it is already.
    @Test func yoursIsYoursBeforeTheConversationsAreThere() async throws {
        workspace.source.list.account = "user-a"
        var row = try Workspace.row(1)
        row.isYours = true
        workspace.source.list.queue = PRQueue([row, try Workspace.row(2)])
        workspace.links.talk = { _ in throw Broken() }
        for (number, isOwn) in [(1, true), (2, false)] {
            workspace.page.open(try Workspace.key(number))
            await workspace.page.facts.talkRead?.value
            expectEqual(writing.isOwn, isOwn)
        }
    }

    @Test func aReplyOutlivesItsConversation() async throws {
        let id = try #require(NodeID("T1"))
        workspace.talk.threads = [try thread("T1", line: 4, comments: [try comment("C1", at: 0)])]
        try await load()
        writing.reply(to: id)
        let reply = try #require(writing.reply(in: id))
        writing.type(reply.id, "Because")
        #expect(writing.lostReplies.isEmpty)
        workspace.talk.threads = []
        workspace.talk.truncated = true
        await workspace.poll()
        #expect(writing.lostReplies.isEmpty)
        workspace.talk.truncated = false
        await workspace.poll()
        expectEqual(writing.lostReplies.map(\.text), ["Because"])
        writing.delete(reply.id)
        #expect(writing.lostReplies.isEmpty && workspace.review.draft.replies.isEmpty)
    }

    // MARK: - The sheet

    // Only what you'd seen counts as seen, so a later question is shown to you before it goes.
    @Test func theSheetKnowsOnlyWhatYouHadSeen() async throws {
        let id = try #require(NodeID("T1"))
        workspace.source.list.account = "User-A"
        workspace.talk.threads = [try thread("T1", line: 4, comments: [try comment("C1", at: 0)])]
        try await load()
        writing.resolve(id, true)
        workspace.talk.threads = [
            try thread(
                "T1", line: 4, comments: [try comment("C1", at: 0), try comment("C2", at: 50)])
        ]
        await workspace.poll()
        let facts = try #require(writing.submitFacts)
        expectEqual(facts.comments, [try #require(NodeID("C1")): Workspace.now])
        #expect(facts.isOwn && writing.submitTitle == "Submit comments \u{00b7} 1 not sent")
        #expect(facts.shows(place(3).comment("")) && !facts.shows(place(110).comment("")))
    }

    // Who could look again comes from what's loaded already. When that isn't all of it, or it's
    // from before a read that failed, nobody's offered.
    @Test func theSheetOffersWhoCanLookAgain() async throws {
        func decision(
            _ login: String, _ state: ReviewState, isBot: Bool = false
        ) -> FullPR.Decision {
            FullPR.Decision(
                login: login, userID: isBot ? nil : NodeID("U_\(login)"), isBot: isBot,
                state: state)
        }
        workspace.source.list.account = "User-A"
        workspace.talk.decisions = [
            decision("user-a", .dismissed), decision("user-b", .changesRequested),
            decision("user-c", .dismissed), decision("user-d", .approved),
            decision("user-e", .changesRequested),
            decision("a-bot", .changesRequested, isBot: true),
        ]
        workspace.talk.requested = ["User-E"]
        try await load()
        expectEqual(writing.submitFacts?.reviewers.map(\.login), ["user-b", "user-c"])
        expectEqual(writing.submitFacts?.reviewers.first?.id, NodeID("U_user-b"))

        workspace.talk.truncated = true
        await workspace.poll()
        expectEqual(writing.submitFacts?.reviewers, [])
        workspace.talk.truncated = false
        await workspace.poll()
        expectEqual(writing.submitFacts?.reviewers.count, 2)

        // Somebody else's isn't yours to ask for.
        workspace.talk.author = "user-f"
        await workspace.poll()
        #expect(writing.submitFacts?.isOwn == false && writing.submitFacts?.reviewers == [])
        workspace.talk.author = "user-a"
        await workspace.poll()
        expectEqual(writing.submitFacts?.reviewers.count, 2)

        // Coming back, the kept conversations are up at once and offer nobody until the new ones
        // are there.
        workspace.page.open(try Workspace.key(2))
        await workspace.poll()
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await workspace.page.files.loading?.value
        await workspace.page.facts.talkRead?.value
        expectEqual(writing.submitFacts?.reviewers.count, 2)
        let gate = TestSignal()
        let talk = workspace.links.talk
        workspace.links.talk = {
            _ = await gate.value(within: testWaitLimit)
            return try await talk($0)
        }
        workspace.page.open(try Workspace.key(2))
        workspace.source.list.lastPoll = Workspace.now.addingTimeInterval(3600)
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await workspace.page.files.loading?.value
        #expect(writing.submitFacts != nil && writing.submitFacts?.reviewers == [])
        gate.send()
        await workspace.page.facts.talkRead?.value
        expectEqual(writing.submitFacts?.reviewers.count, 2)

        workspace.links.talk = { _ in throw Workspace.NotThere() }
        await workspace.poll()
        expectEqual(writing.submitFacts?.reviewers, [])
    }
}
