// Your draft of a review in its PR's file (ReviewDraft, SavedReview, ReviewFiles): what a kill, a
// disk that refuses, a quit, a push and a file from another Bifrost leave of it
// (docs/behaviour/reviews.md, "Your draft").
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

@MainActor
@Suite("your draft of a review", .testTimeLimit)
struct ReviewDraftTests {
    private let folder: TemporaryFolder
    private let layout: ReviewsLayout
    private let clock = ManualClock()
    private let pr: PRKey

    init() throws {
        folder = try TemporaryFolder()
        layout = ReviewsLayout(
            folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory))
        pr = try ReviewData.pr()
    }

    private var file: URL { layout.reviewFile(pr) }

    private func open(steps: WriteSteps = .system) async throws -> ReviewsStore {
        try await ReviewsStore.open(
            layout: layout, log: Recorder<StoreEvent>(), steps: steps, clock: clock)
    }

    // What a Bifrost that starts now would find in the file, or nil with no file.
    private func onDisk() throws -> SavedReview? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard case .review(let review) = SavedReview.read(data) else {
            Issue.record("The file doesn't read.")
            return nil
        }
        return review
    }

    private func note(
        _ text: String, line: Int = 12, startLine: Int? = nil, lines: String = "let two = 3",
        side: DiffSide = .right, finished: Bool = true
    ) throws -> DraftNote {
        DraftNote(
            anchor: Anchor(
                commit: try ReviewData.commit(), base: try ReviewData.commit(ReviewData.baseHex),
                place: FindingPlace(
                    path: "src/a.swift", line: line, side: side, startLine: startLine),
                text: lines),
            text: text, finished: finished)
    }

    // A disk that refuses the file of the PR while refuses is true.
    private final class Disk: Sendable {
        private let refusing = Mutex(true)

        func heal() { refusing.withLock { $0 = false } }

        var steps: WriteSteps {
            let system = WriteSteps.system
            return WriteSteps(
                sync: system.sync,
                rename: { [self] from, to in
                    if to.hasSuffix("/7.json"), refusing.withLock({ $0 }) {
                        throw POSIXError(.ENOSPC)
                    }
                    try system.rename(from, to)
                })
        }
    }

    // A tick that came with a fix goes when that one is taken out, and one you made yourself stays.
    // The message you're writing for its commit is beside the draft, so nothing sends it, and it's
    // there after a quit.
    @Test func whatBelongsToAFixIsKeptWithIt() async throws {
        let fix = try ReviewData.node("t1")
        let (one, other) = (try ReviewData.node("c1"), try ReviewData.node("c2"))
        let store = try await open()
        store.files.type(pr) { saved in
            saved.messages[fix] = "fix: half a"
            saved.draft.resolves = [
                ResolveTick(conversation: one, lastSeen: Rows.now, fix: fix),
                ResolveTick(conversation: other, lastSeen: Rows.now),
            ]
        }
        await store.close().value
        var saved = try #require(try onDisk())
        expectEqual(saved.messages, [fix: "fix: half a"])
        expectEqual(saved.draft.resolves.map(\.fix), [fix, nil])
        #expect(saved.draft.finishedCount == 0 && saved.draft.texts.count == 1)
        saved.draft.takeOut(fix)
        expectEqual(saved.draft.resolves.map(\.conversation), [other])
        // On a pull request that's gone nobody misses the message.
        saved.draft.delete()
        #expect(saved.isSpent && !saved.isEmpty && !saved.hasUnsentText)
    }

    // MARK: - On the disk

    // Everything of the draft comes back after a quit as it was, the text of an open box and the
    // files you've viewed too. A tick on Resolve is only in its own list.
    @Test func everythingYouTypedComesBack() async throws {
        let thread = try ReviewData.node("PRRT_1")
        let store = try await open()
        let box = try note("Not done yet", line: 14, startLine: 12, finished: false)
        let done = DraftNote(
            anchor: box.anchor, text: "Use `<` here.", finished: true, finding: "r1-0")
        let reply = DraftReply(
            conversation: thread, lastSeen: Rows.at(-10), text: "It does now.",
            finished: true)
        store.files.type(pr) {
            $0.draft.comments = [box, done]
            $0.draft.replies = [reply]
            $0.draft.summary = "Two points."
            $0.viewed = [
                "src/a.swift": ViewedMark(
                    old: ReviewData.oldHex, new: ReviewData.headHex, oldMode: "100644",
                    newMode: "100755", oldPath: "src/before.swift"),
                "new.txt": ViewedMark(old: nil, new: ReviewData.headHex),
            ]
            $0.place = LinePlace(path: "src/a.swift", side: .left, line: 3)
        }
        let before = store.files[pr].draft
        let tick = ResolveTick(conversation: thread, lastSeen: Rows.at(-5))
        store.files.type(pr) { $0.draft.resolves = [tick] }
        expectEqual(store.files[pr].draft.replies, before.replies)
        expectEqual(store.files[pr].draft.comments, before.comments)
        let saved = store.files[pr]
        await ended(store.close())
        let next = try await open()
        #expect(next.files[pr] == saved && next.files[pr].draft.comments == [box, done])
        #expect(next.files[pr].place?.line == 3 && next.files[pr].viewed.count == 2)
        // Which decision you'd take isn't in the file, so a restart never has one ready to go.
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("verdict") && !text.contains("APPROVE"))
        await ended(next.close())
        folder.remove()
    }

    // Somebody types a letter every tenth of a second, and Bifrost is killed after any of them.
    // What the file holds then is never older than a second.
    @Test func aKillCostsAtMostTheLastSecond() async throws {
        let store = try await open()
        let box = try note("", finished: false)
        for key in 1...35 {
            var typed = box
            typed.text = String(repeating: "x", count: key)
            store.files.type(pr) { $0.draft.comments = [typed] }
            await clock.waitForSleepers(1)
            let timer = store.files.typingTask(pr)
            let step = Duration.milliseconds(100)
            let isDue = try #require(clock.nextDeadline) <= clock.now.advanced(by: step)
            clock.advance(by: step)
            if isDue {
                await ended(timer)
                await ended(store.files.writeTask(pr))
            }
            // The letters from before the last second, the first of them at the start.
            let kept = try onDisk()?.draft.comments.first?.text.count ?? 0
            #expect(kept >= key - 9, "after \(key) letters")
        }
        await ended(store.close())
        try expectEqual(onDisk()?.draft.comments.first?.text.count, 35)
        folder.remove()
    }

    // A save that fails says so and the text stays. The next one that works takes that back, and a
    // quit tries again at once rather than waiting for its turn.
    @Test func aFailedSaveSaysSoAndAQuitTriesAgain() async throws {
        let disk = Disk()
        let store = try await open(steps: disk.steps)
        store.files.type(pr) { $0.draft.summary = "Two points." }
        #expect(store.files.unsaved.isEmpty)
        store.files.writeNow()
        await ended(store.files.writeTask(pr))
        #expect(store.files.unsaved == [pr] && store.files[pr].draft.summary == "Two points.")
        #expect(try onDisk() == nil)
        disk.heal()
        await ended(store.close())
        #expect(store.files.unsaved.isEmpty)
        try expectEqual(onDisk()?.draft.summary, "Two points.")
        folder.remove()
    }

    // With the disk still refusing at the close, the tries end there. One that came later would
    // write over what the next store has saved by then.
    @Test func noTryOutlivesTheStore() async throws {
        let disk = Disk()
        let store = try await open(steps: disk.steps)
        #expect(await !store.files.save(pr) { $0.draft.summary = "Old." })
        expectEqual(store.files.unsaved, [pr])
        await ended(store.close())
        disk.heal()
        await clock.waitUntilNoSleepers()
        let next = try await open()
        #expect(await next.files.save(pr) { $0.draft.summary = "New." })
        clock.advance(by: .seconds(120))
        try expectEqual(onDisk()?.draft.summary, "New.")
        await ended(next.close())
        folder.remove()
    }

    // MARK: - Other Bifrosts

    // What a later Bifrost adds stays at every level, and a comment this one can't read stays
    // beside the others. A mark or a place you change is yours from then on.
    @Test func whatThisBifrostDoesNotKnowStays() async throws {
        let commit = ReviewData.headHex
        let known = """
            {"id": "6f1f0c1e-9a0b-4b0e-8a55-0a4f3f0d2c11", "commit": "\(commit)",
             "base": "\(commit)", "path": "a.swift", "line": 4, "side": "RIGHT",
             "lines": "x", "text": "One.", "finished": true, "new": 1}
            """
        let odd = "{\"id\": \"later\", \"text\": \"Two.\"}"
        let reply = """
            {"id": "6f1f0c1e-9a0b-4b0e-8a55-0a4f3f0d2c12", "conversation": "PRRT_1",
             "lastSeen": 1794312000000, "text": "Yes.", "finished": false, "new": [2]}
            """
        let tick = "{\"conversation\": \"PRRT_1\", \"lastSeen\": 1794312000000, \"new\": 3}"
        let text = """
            {"version": 1, "pr": "Owner-A/Repo-A#7", "earlier": ["Old."], "notes": ["n"],
             "draft": {"comments": [\(odd), \(known)], "replies": [\(reply)], "summary": "S",
                       "resolves": [3, \(tick)], "new": {"a": 1}},
             "viewed": {"a.swift": {"new": "\(commit)", "at": 5}, "b.swift": "seen",
                        "c.swift": {"old": "\(commit)", "at": 6}},
             "place": {"path": "a.swift", "side": "RIGHT", "line": 4, "column": 2}}
            """
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        let store = try await open()
        let draft = store.files[pr].draft
        #expect(draft.comments.map(\.text) == ["One."] && draft.replies.map(\.text) == ["Yes."])
        #expect(draft.summary == "S" && draft.resolves.count == 1 && draft.hasUnread)
        expectEqual(store.files[pr].viewed.keys.sorted(), ["a.swift", "c.swift"])
        #expect(await store.files.save(pr) { $0.goneSince = Rows.now })
        func json(_ data: Data) throws -> [String: JSONValue] {
            try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
        }
        var expected = try json(Data(text.utf8))
        expected["goneSince"] = .time(Rows.now)
        try expectEqual(json(Data(contentsOf: file)), expected)
        // Now you change some of it.
        #expect(
            await store.files.save(pr) {
                $0.draft.comments[0].text = "Mine."
                $0.viewed["a.swift"] = nil
                $0.viewed["b.swift"] = ViewedMark(old: nil, new: commit)
                $0.place = LinePlace(path: "a.swift", side: .right, line: 5)
            })
        let saved = try json(Data(contentsOf: file))
        let comments = try #require(saved["draft"]?.object?["comments"]?.array)
        #expect(comments.last?.object?["text"] == "Mine." && comments.last?.object?["new"] == 1)
        #expect(comments.count == 2 && comments.first?.object?["text"] == "Two.")
        expectEqual(
            saved["viewed"],
            [
                "b.swift": ["new": .string(commit)], "c.swift": ["old": .string(commit), "at": 6],
            ])
        expectEqual(saved["place"], ["path": "a.swift", "side": "RIGHT", "line": 5])
        await ended(store.close())
        folder.remove()
    }

    // A draft or a submission in a form this Bifrost doesn't know at all isn't guessed at. The file
    // stays where it is with nothing written over it, for the Bifrost that knows it. Marks and
    // places are only that, so they don't cost the file.
    @Test func aDraftOfAnotherFormIsLeftAlone() async throws {
        for part in [
            "\"draft\": 3", "\"draft\": {\"comments\": 3}", "\"draft\": {\"summary\": 1}",
            "\"draft\": {\"resolves\": \"x\"}", "\"submission\": {}",
            "\"tried\": {\"a\": 1}",
        ] {
            let text = "{\"version\": 1, \"earlier\": [\"Old.\"], \(part)}"
            expectEqual(SavedReview.read(Data(text.utf8)), .later)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            let store = try await open()
            #expect(store.files.shut(pr) == .later && store.files.unreadable(pr) == nil)
            store.files.type(pr) { $0.draft.summary = "Mine." }
            #expect(await !store.files.save(pr) { $0.draft.summary = "Mine." })
            await ended(store.close())
            try expectEqual(String(contentsOf: file, encoding: .utf8), text)
        }
        let odd = Data("{\"version\": 1, \"viewed\": 3, \"place\": 4}".utf8)
        guard case .review(let review) = SavedReview.read(odd) else {
            Issue.record("The marks cost the file.")
            return
        }
        let json = review.json(pr).object
        #expect(json?["viewed"] == 3 && json?["place"] == 4)
        folder.remove()
    }

    // A PR that's gone keeps its file while there's something of yours in the draft. Files you've
    // viewed and a box you left empty aren't that.
    @Test func onlyWhatYouDidOutlastsThePR() throws {
        var review = SavedReview()
        review.viewed["a.swift"] = ViewedMark(old: nil, new: ReviewData.headHex)
        review.draft.comments = [try note(" \n", finished: false)]
        #expect(review.isSpent && !review.isEmpty)
        let thread = try ReviewData.node("PRRT_1")
        let tick = ResolveTick(conversation: thread, lastSeen: Rows.now)
        let changes: [(inout ReviewDraft) throws -> Void] = [
            { $0.comments[0].text = "x" }, { $0.summary = "S" }, { $0.resolves = [tick] },
            {
                $0.replies = [
                    DraftReply(
                        conversation: thread, lastSeen: Rows.now, text: "Yes.", finished: false)
                ]
            },
        ]
        for change in changes {
            var changed = review
            try change(&changed.draft)
            #expect(!changed.isSpent)
        }
    }

    // New words for a comment you've sent come back as they were, and one that says what the
    // comment says doesn't keep the file.
    @Test func changesToSentCommentsStayInTheFile() async throws {
        let store = try await open()
        var edit = CommentEdit(comment: try Rows.node("C_1"), was: "Teh end", text: "The end")
        store.files.type(pr) { $0.edits = [edit] }
        #expect(!store.files[pr].isSpent && store.files[pr].draft == ReviewDraft())
        await ended(store.close())
        try expectEqual(onDisk()?.edits, [edit])
        edit.text = edit.was
        #expect(edit.isNothing)
        let text = """
            {"version": 1, "edits": [{"id": "x"}, {"id": "\(edit.id)", "comment": "C_1",
            "was": "a", "text": "a"}]}
            """
        guard case .review(let odd) = SavedReview.read(Data(text.utf8)) else {
            Issue.record("The edits cost the file.")
            return
        }
        #expect(odd.edits.map(\.id) == [edit.id] && !odd.isSpent)
        expectEqual(odd.json(pr).object?["edits"]?.array?.count, 2)
    }

    // Your notes come back as they were. One this Bifrost can't read stays in the file, and none of
    // them goes with a PR that's gone.
    @Test func privateNotesStayInTheFile() async throws {
        let store = try await open()
        let line = PrivateNote(
            anchor: try note("", line: 14, startLine: 12).anchor, text: "Ask about this")
        let whole = PrivateNote(anchor: nil, text: "Read it again")
        store.files.type(pr) { $0.notes = [line, whole] }
        #expect(!store.files[pr].isSpent && store.files[pr].draft == ReviewDraft())
        await ended(store.close())
        try expectEqual(onDisk()?.notes, [line, whole])
        let text = """
            {"version": 1, "notes": [{"id": "x"}, {"id": "\(whole.id)", "text": "", "colour": 2},
            {"id": "\(line.id)", "text": "Half a place", "path": "a.swift"}]}
            """
        guard case .review(var odd) = SavedReview.read(Data(text.utf8)) else {
            Issue.record("The notes cost the file.")
            return
        }
        #expect(odd.notes.map(\.id) == [whole.id] && !odd.isSpent)
        odd.notes = []
        #expect(odd.json(pr).object?["notes"]?.array?.count == 2 && !odd.isSpent)
        expectEqual(SavedReview.read(Data(#"{"version": 1, "notes": 3}"#.utf8)), .later)
        folder.remove()
    }

    // What a PR with no window shows of its draft: all you wrote, and that there's more. Deleting
    // it leaves what you couldn't see.
    @Test func theDraftReadsAsTexts() throws {
        let thread = try ReviewData.node("PRRT_1")
        let later: JSONValue = [
            "comments": [["id": "later"]],
            "resolves": [["conversation": "PRRT_2", "lastSeen": .time(Rows.now)]],
        ]
        var draft = try #require(ReviewDraft(later))
        draft.comments = [try note("Use `<`."), try note(" ", finished: false)]
        draft.replies = [
            DraftReply(conversation: thread, lastSeen: Rows.now, text: "Yes.", finished: false)
        ]
        draft.summary = "Two points."
        expectEqual(
            draft.texts,
            [
                "Two points.", "src/a.swift line 12\nUse `<`.", "Yes.",
                "1 conversation to resolve", "Something only a newer Bifrost can read",
            ])
        draft.delete()
        #expect(draft.texts == ["Something only a newer Bifrost can read"] && !draft.isSpent)
        expectEqual(draft.json, ["comments": [["id": "later"]]])
    }

    // MARK: - After a push

    // Fifty comments on a file of 400 lines, ten of them on old lines, and a push with another
    // merge base that adds, removes and changes lines all over both sides. The look-up here
    // answers with whatever is on the old line number when the lines themselves have gone, which
    // is the mistake that would put a comment on somebody else's line. Each comment ends on its
    // own lines or stays where it was, and what's typed meanwhile stays. Telling two lines apart
    // that read the same is up to the look-up (CloneReader.move).
    @Test func fiftyCommentsMoveOverAPush() async throws {
        // Each line has a number of its own, so two that read the same can still be told apart.
        struct Line { var own: Int, text: String }
        let old = (0..<400).map { Line(own: $0, text: $0 % 5 == 4 ? "}" : "let a = \($0 % 90)") }
        var pushed = old
        for index in pushed.indices where index % 23 == 0 { pushed[index].text += " // changed" }
        pushed.removeAll { $0.own % 31 == 8 }
        for (at, own) in [(300, 1000), (120, 1010), (3, 1020)] {
            pushed.insert(contentsOf: (0..<7).map { Line(own: own + $0, text: "}") }, at: at)
        }
        let new = pushed
        let head = try ReviewData.commit(ReviewData.oldHex)
        let base = try ReviewData.commit(String(repeating: "d", count: 40))
        func text(_ lines: ArraySlice<Line>) -> String {
            lines.map(\.text).joined(separator: "\n")
        }
        let notes = try (0..<50).map { index in
            let last = index * 8 + 3
            let first = index % 3 == 0 ? last - 2 : last
            return try note(
                "Comment \(index)", line: last + 1, startLine: first == last ? nil : first + 1,
                lines: text(old[first...last]), side: index % 5 == 0 ? .left : .right)
        }
        // The lines of a comment, by the numbers of their own.
        func own(_ note: DraftNote, in lines: [Line]) -> [Int] {
            let place = note.anchor.place
            return lines[((place.startLine ?? place.line) - 1)..<place.line].map(\.own)
        }
        let find = { (anchor: Anchor) async throws -> Anchor? in
            var place = anchor.place
            let count = place.line - (place.startLine ?? place.line)
            let wanted = old[place.line - 1].own
            let last = new.firstIndex { $0.own == wanted } ?? place.line - 1
            guard last >= count else { return nil }
            (place.line, place.startLine) = (last + 1, count == 0 ? nil : last + 1 - count)
            return Anchor(
                commit: head, base: base, place: place, text: text(new[(last - count)...last]))
        }
        let store = try await open()
        #expect(await store.files.save(pr) { $0.draft.comments = notes })
        let moves = try await store.files[pr].draft.moves(to: head, base: base, find)
        store.files.type(pr) { $0.draft.comments[1].text = "Typed meanwhile" }
        #expect(await store.files.save(pr) { $0.draft.move(moves, to: head, base: base) })
        await ended(store.close())
        let draft = try #require(try onDisk()).draft
        #expect(draft.comments.count == 50 && draft.comments[1].text == "Typed meanwhile")
        let left = Set(draft.notPlaced(on: head, base: base).map(\.id))
        for (before, after) in zip(notes, draft.comments) {
            let lines = own(before, in: old)
            // The same lines, still in one piece.
            let at = new.firstIndex { $0.own == lines[0] } ?? new.count
            let now = new.dropFirst(at).prefix(lines.count)
            let isThere =
                now.map(\.own) == lines && now.map(\.text) == lines.map { old[$0].text }
            if left.contains(after.id) {
                #expect(after.anchor == before.anchor && !isThere)
            } else {
                expectEqual(own(after, in: new), lines)
            }
        }
        #expect((1..<25).contains(left.count))
        folder.remove()
    }

    // Another target can change the merge base and leave the head. Old lines are then lines of
    // another version, so a comment there has to be placed again, and one on a new line hasn't
    // moved.
    @Test func anotherMergeBaseUnplacesOldLines() async throws {
        let (head, old) = (try ReviewData.commit(), try ReviewData.commit(ReviewData.baseHex))
        let base = try ReviewData.commit(ReviewData.oldHex)
        var draft = ReviewDraft()
        draft.comments = [
            try note("Old", line: 40, lines: "}", side: .left), try note("New", line: 40),
        ]
        #expect(draft.notPlaced(on: head, base: old).isEmpty)
        expectEqual(draft.notPlaced(on: head, base: base).map(\.text), ["Old"])
        // An answer for the merge base of before is no place.
        let stale = try await draft.moves(to: head, base: base) { $0 }
        draft.move(stale, to: head, base: base)
        #expect(stale.count == 1 && draft.notPlaced(on: head, base: base).count == 1)
        let moves = try await draft.moves(to: head, base: base) { anchor in
            var anchor = anchor
            (anchor.base, anchor.place.line) = (base, 52)
            return anchor
        }
        draft.move(moves, to: head, base: base)
        #expect(draft.notPlaced(on: head, base: base).isEmpty)
        expectEqual(draft.comments.map(\.anchor.place.line), [52, 40])
    }

    // A place on the other side, on another commit or with fewer lines is never taken, nor is one
    // for a comment you've placed yourself since. An error while looking moves nothing.
    @Test func onlyTheSameLinesTakeAComment() async throws {
        let head = try ReviewData.commit(ReviewData.oldHex)
        let base = try ReviewData.commit(ReviewData.baseHex)
        var draft = ReviewDraft()
        draft.comments = [try note("One.", line: 12, startLine: 11, lines: "a\nb")]
        let from = draft.comments[0].anchor
        var good = from
        (good.commit, good.place.line, good.place.startLine) = (head, 20, 19)
        let changes: [(inout Anchor) -> Void] = [
            { $0.place.side = .left }, { $0.commit = from.commit }, { $0.text = "a\nc" },
            { $0.place.startLine = nil },
        ]
        for change in changes {
            var bad = good
            change(&bad)
            let moves = try await draft.moves(to: head, base: base) { _ in bad }
            var moved = draft
            moved.move(moves, to: head, base: base)
            #expect(moved == draft && moved.notPlaced(on: head, base: base).count == 1)
        }
        let moves = try await draft.moves(to: head, base: base) { _ in good }
        var placed = draft
        placed.comments[0].anchor.place.line = 30
        let before = placed
        placed.move(moves, to: head, base: base)
        expectEqual(placed, before)
        draft.move(moves, to: head, base: base)
        #expect(draft.comments[0].anchor == good && draft.notPlaced(on: head, base: base).isEmpty)
        await #expect(throws: GitHubError.timedOut) {
            _ = try await before.moves(to: head, base: base) { _ in throw GitHubError.timedOut }
        }
    }
}
