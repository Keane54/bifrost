// The files of your reviews (ReviewFiles) and their form (SavedReview): what a write, a crash in
// the middle of one, a damaged file, a file of a later Bifrost and the clean-up do
// (docs/behaviour/reviews.md, "What's saved of your review").
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the files of your reviews", .testTimeLimit)
struct ReviewFilesTests {
    private let folder: TemporaryFolder
    private let layout: ReviewsLayout
    private let log = Recorder<StoreEvent>()
    private let clock = ManualClock()
    private let pr: PRKey

    init() throws {
        folder = try TemporaryFolder()
        layout = ReviewsLayout(
            folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory))
        pr = try ReviewData.pr()
    }

    private func open(steps: WriteSteps = .system) async throws -> ReviewsStore {
        try await ReviewsStore.open(layout: layout, log: log, steps: steps, clock: clock)
    }

    private var file: URL { layout.reviewFile(pr) }

    private func fields() throws -> [String: JSONValue] {
        try #require(
            try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)).object)
    }

    private func put(_ text: String) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    // The run of a round with your summary on it.
    private func run(_ summary: String?, at: Date = Rows.at(-5)) throws -> ReviewRun {
        var run = ReviewRun(
            RecommendationMark(
                value: .comment, why: "Why.", headSHA: try ReviewData.commit(), reviewID: nil,
                at: at, note: "Note.", findings: FlowFixture.findings))
        run.editedSummary = summary
        return run
    }

    private func summaries(_ store: ReviewsStore) -> [String?] {
        store.files[pr].runs.map(\.editedSummary)
    }

    // The file has a place of its own by the repository and the number in lower case, only you can
    // read it, and it isn't in state.json.
    @Test func eachPRHasItsOwnFile() async throws {
        let store = try await open()
        let run = try run("Two points.")
        #expect(await store.files.save(pr) { $0.keep(run) })
        expectEqual(
            file.path(percentEncoded: false),
            folder.realPath + "/reviews/prs/owner-a/repo-a/7.json")
        let mode = try FileManager.default.attributesOfItem(
            atPath: file.path(percentEncoded: false))[.posixPermissions]
        expectEqual(mode as? Int, 0o600)
        #expect(try fields()["version"] == 1 && fields()["pr"] == .string(pr.text))
        await ended(store.close())
        let next = try await open()
        #expect(next.files[pr].runs == [run] && next.state.prs[pr] == nil)
        // With nothing left in it, the next start takes the file away.
        #expect(await next.files.save(pr) { $0 = SavedReview() })
        await ended(next.close())
        await ended(try await open().close())
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        folder.remove()
    }

    // What's saved comes back for every name GitHub allows, also one that looks like a hidden file,
    // a saved file, a leftover or an app on the disk. A name in another case is the same
    // repository.
    @Test(arguments: [
        ".github", ".json", "site.json", "7.json", "x.tmp", "Site.app", "notes.", "...", "_",
    ])
    func everyRepositoryNameComesBack(_ name: String) async throws {
        let pr = try ReviewData.pr("Owner-A/\(name)#7")
        let store = try await open()
        #expect(await store.files.save(pr) { $0.earlier = ["Two points."] })
        await ended(store.close())
        // A file of the Finder beside the folders and the files is nobody's.
        for folder in [layout.reviewsFolder, layout.reviewFile(pr).deletingLastPathComponent()] {
            try Data("x".utf8).write(to: folder.appending(path: ".DS_Store"))
        }
        let next = try await open()
        expectEqual(next.files.prs, [pr])
        let same = try ReviewData.pr("owner-a/\(name.uppercased())#7")
        expectEqual(next.files[same].earlier, ["Two points."])
        await ended(next.close())
        folder.remove()
    }

    // Typing writes at most once a second, and a close writes what still waits.
    @Test func typingWaitsASecondAndACloseWritesAtOnce() async throws {
        let renames = Mutex(0)
        let system = WriteSteps.system
        let steps = WriteSteps(
            sync: system.sync,
            rename: { from, to in
                if to.hasSuffix("/7.json") { renames.withLock { $0 += 1 } }
                try system.rename(from, to)
            })
        let store = try await open(steps: steps)
        for text in ["T", "Tw", "Two"] {
            let run = try run(text)
            store.files.type(pr) { $0.keep(run) }
        }
        #expect(summaries(store) == ["Two"] && renames.withLock { $0 } == 0)
        await clock.waitForSleepers(1)
        let waiting = store.files.typingTask(pr)
        clock.advance(by: ReviewFiles.typingWait)
        await ended(waiting)
        let last = try run("Two points")
        store.files.type(pr) { $0.keep(last) }
        await ended(store.close())
        expectEqual(renames.withLock { $0 }, 2)
        let next = try await open()
        expectEqual(next.files[pr].runs, [last])
        await ended(next.close())
        folder.remove()
    }

    // Bifrost stops in the middle of a write: the file still holds the text from before, whole.
    @Test func aWriteThatStopsHalfwayLeavesTheTextFromBefore() async throws {
        let store = try await open()
        let before = try run("Before.")
        #expect(await store.files.save(pr) { $0.keep(before) })
        await ended(store.close())
        let system = WriteSteps.system
        let steps = WriteSteps(
            sync: system.sync,
            rename: { from, to in
                if to.hasSuffix("/7.json") { throw POSIXError(.EIO) }
                try system.rename(from, to)
            })
        let broken = try await open(steps: steps)
        let after = try run("After.")
        #expect(await !broken.files.save(pr) { $0.keep(after) })
        expectEqual(broken.files[pr].runs, [after])
        await ended(broken.close())
        let next = try await open()
        expectEqual(next.files[pr].runs, [before])
        await ended(next.close())
        folder.remove()
    }

    // A file Bifrost can't make sense of moves aside whole, and nothing writes over it, not even a
    // second one.
    @Test(arguments: [
        "{\"version\": 1, \"runs\"", "[]", "{\"version\": 1, \"runs\": 3}",
        "{\"version\": 1, \"earlier\": [1]}",
    ])
    func aFileThatDoesNotReadIsKeptAside(_ text: String) async throws {
        var names: Set<String> = []
        for _ in 0..<2 {
            try put(text)
            let store = try await open()
            let name = try #require(store.files.unreadable(pr))
            names.insert(name)
            let kept = file.deletingLastPathComponent().appending(path: name)
            try expectEqual(String(contentsOf: kept, encoding: .utf8), text)
            let run = try run("New.")
            #expect(await store.files.save(pr) { $0.keep(run) })
            try expectEqual(String(contentsOf: kept, encoding: .utf8), text)
            await ended(store.close())
        }
        expectEqual(names.count, 2)
        folder.remove()
    }

    // The file that was moved aside still counts at the next start, until you delete it.
    @Test func aFileThatWasMovedAsideIsStillMentionedLater() async throws {
        try put("[]")
        await ended(try await open().close())
        var store = try await open()
        let name = try #require(store.files.unreadable(pr))
        await ended(store.close())
        try FileManager.default.removeItem(
            at: file.deletingLastPathComponent().appending(path: name))
        store = try await open()
        #expect(store.files.unreadable(pr) == nil)
        await ended(store.close())
        folder.remove()
    }

    // What a crash left of a write goes once a later write is in place. Without one it stays, as
    // it may hold the last thing you typed.
    @Test(arguments: [false, true])
    func theRestOfAWriteGoesAfterTheNextOne(_ later: Bool) async throws {
        try put("{\"version\": 1, \"earlier\": [\"Before.\"]}")
        let left = URL(filePath: file.path(percentEncoded: false) + ".0f3c.tmp")
        try Data("{".utf8).write(to: left)
        let saved = try #require(
            try file.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate)
        try FileManager.default.setAttributes(
            [.modificationDate: saved.addingTimeInterval(later ? -1 : 1)],
            ofItemAtPath: left.path(percentEncoded: false))
        let store = try await open()
        expectEqual(store.files[pr].earlier, ["Before."])
        expectEqual(
            FileManager.default.fileExists(atPath: left.path(percentEncoded: false)), !later)
        await ended(store.close())
        folder.remove()
    }

    // A file of a later Bifrost stays as it is, so nothing is saved for its PR, and a review that
    // needs a record first can't go.
    @Test func aFileOfALaterBifrostIsLeftAlone() async throws {
        let text = "{\"version\": 2, \"typed\": 3}"
        try put(text)
        let store = try await open()
        let run = try run("New.")
        store.files.type(pr) { $0.keep(run) }
        #expect(await !store.files.save(pr) { $0.keep(run) })
        await ended(store.close())
        try expectEqual(String(contentsOf: file, encoding: .utf8), text)
        folder.remove()
    }

    // A review as it went, in an operation of the file.
    private let content = """
        {"verdict": "COMMENT", "run": "r1", "findings": ["r1-0"], "body": "S", "comments": [],
         "more": 1}
        """

    // What a later Bifrost adds to a file of this version stays when this one saves, at every
    // level. An operation of a kind, a state or a content it doesn't know keeps the submission
    // open, so nothing goes for the PR.
    @Test(arguments: [
        ("reply", "sent", true), ("review", "queued", true), ("review", "sent", false),
    ])
    func whatThisBifrostDoesNotKnowStays(_ kind: String, _ state: String, _ known: Bool)
        async throws
    {
        let content = known ? content : "{\"verdict\": \"PRAISE\"}"
        let operation = """
            {"id": "o1", "kind": "\(kind)", "state": "\(state)", "sentAt": 1794312000000,
             "before": ["PRR_1"], "githubId": "PRR_2", "content": \(content), "tries": [{"n": 1}]}
            """
        let finding = """
            {"id": "r1-0", "state": "queued", "kind": "bug", "body": "B", "onDiff": false, "new": 1}
            """
        let run = """
            {"id": "r1", "commit": "\(try ReviewData.commit().hex)", "at": 1794312000000,
             "verdict": "comment", "reason": "", "note": "", "summary": "S", "tone": "dry",
             "findings": [\(finding)]}
            """
        let laterRun = "{\"id\": \"r2\", \"verdict\": \"praise\"}"
        try put(
            """
            {"version": 1, "pr": "Owner-A/Repo-A#7", "notes": ["n"], "runs": [\(laterRun), \(run)],
             "submission":
             {"id": "s1", "clickedAt": 1794312000000, "account": "viewer-a", "extra": true,
              "commit": "\(try ReviewData.commit().hex)", "operations": [\(operation)]}}
            """)
        let store = try await open()
        let writes = ReviewWrites(files: store.files, clock: ManualClock())
        #expect(writes.waitsForPoll(pr))
        // A finding in a state it doesn't know is never picked.
        expectEqual(store.files[pr].runs.map(\.included), [[]])
        #expect(!store.files[pr].isSpent && store.files[pr].runs.map(\.isSpent) == [false])
        #expect(await store.files.save(pr) { $0.earlier = ["Mine."] })
        func json(_ text: String) throws -> JSONValue {
            try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        }
        let saved = try fields()
        #expect(try saved["notes"] == ["n"] && saved["runs"]?.array == [json(laterRun), json(run)])
        let submission = try #require(saved["submission"]?.object)
        expectEqual(submission["extra"], true)
        expectEqual(submission["operations"]?.array?.first, (try json(operation)))
        await ended(store.close())
        folder.remove()
    }

    // The texts of the panel had a form of their own before the runs. They come back as earlier
    // text, and the file is saved in the new form.
    @Test func textsFromBeforeTheRunsComeBackAsEarlierText() async throws {
        try put(
            """
            {"version": 1, "pr": "Owner-A/Repo-A#7", "earlier": ["Old."], "goneSince": "x", "typed":
             {"summary": "Mine.", "draft": {"summary": "Theirs.", "comments": [
              {"path": "a.swift", "line": 4, "was": "One.", "text": "Changed."},
              {"path": "b.swift", "was": "Two.", "text": "Two."},
              {"path": "c.swift", "was": "Three.", "text": "Kept.", "removed": true}]}}}
            """)
        let store = try await open()
        // One you edited and then took out is there too. A date that doesn't read costs nothing.
        let texts = ["Old.", "Mine.", "a.swift line 4\nChanged.", "c.swift\nKept."]
        expectEqual(store.files[pr].earlier, texts)
        #expect(await store.files.save(pr) { $0.goneSince = nil })
        #expect(await store.files.save(pr) { $0.earlier.append("New.") })
        let saved = try fields()
        #expect(saved["typed"] == nil && saved["earlier"]?.array?.count == 5)
        await ended(store.close())
        folder.remove()
    }

    // A run keeps every merge base of its moment. One from before that has none, and one that
    // doesn't read stays as it is and costs nothing else.
    @Test func aRunKeepsItsBase() throws {
        var fields = try #require(try run(nil).json.object)
        #expect(ReviewRun(.object(fields))?.base == nil && fields["base"] == nil)
        let bases = [try ReviewData.commit(), try ReviewData.commit(ReviewData.oldHex)]
        fields["base"] = ReviewedBase(branch: "main", mergeBases: bases).json
        let kept = try #require(ReviewRun(.object(fields)))
        #expect(kept.base?.mergeBases == bases && kept.json == .object(fields))
        fields["base"] = ["branch": "main", "mergeBases": ["x"]]
        let odd = try #require(ReviewRun(.object(fields)))
        #expect(odd.base == nil && odd.json == .object(fields))
    }

    // A result that's saved a second time, as after a crash in the middle of a round's last step or
    // when its review goes, keeps what you did to it.
    @Test func aResultSavedTwiceKeepsYourEdits() throws {
        let result = try run(nil)
        var edited = try run("Mine.")
        edited.findings[0].edited = "My words."
        edited.findings[1].state = .dismissed
        var review = SavedReview()
        review.add(result)
        review.keep(edited)
        review.add(result)
        expectEqual(review.runs, [edited])
    }

    // Before a review went, whatever you did to its run is your work: a text, a tick, a dismissal,
    // a summary you cleared. Once it went only a text you haven't sent is.
    @Test func anythingYouDidToARunOutlastsTheCleanUp() throws {
        let run = try run(nil)
        #expect(run.isSpent && !run.findings.isEmpty)
        let changes: [(inout ReviewRun) -> Void] = [
            { $0.editedSummary = "" }, { $0.editedSummary = "Mine." },
            { $0.findings[0].edited = "Mine." }, { $0.findings[0].state = .dismissed },
            { $0.findings[0].state = $0.findings[0].state == .open ? .included : .open },
        ]
        for change in changes {
            var changed = run
            change(&changed)
            #expect(!changed.isSpent)
        }
        var sent = run
        sent.findings[0].edited = "Mine."
        sent.submitted([sent.findings[0].id])
        #expect(sent.isSpent && sent.sent && ReviewRun(sent.json) == sent)
        sent.editedSummary = "One more thing."
        #expect(!sent.isSpent)
    }

    // Your draft has the summary then, and once it went the agent's doesn't come back.
    @Test func aSummaryInYourDraftIsNotLeftInTheRun() throws {
        var run = try run("Mine.")
        #expect(!run.isSpent && run.typedTexts == ["Mine."])
        run.markSummary(.drafted)
        #expect(run.isSpent && run.typedTexts.isEmpty && ReviewRun(run.json) == run)
        var review = SavedReview()
        review.keep(run)
        review.draft.summary = "Mine."
        review.changeDraft { $0.summary = "Mine, changed." }
        expectEqual(review.runs[0].summaryState, .drafted)
        review.changeDraft { $0.summary = "" }
        expectEqual(review.runs[0].summaryState, .open)
        review.change(run: run.id) { $0.markSummary(.drafted) }
        review.summaryWent()
        review.changeDraft { $0.summary = "Another." }
        review.changeDraft { $0.summary = "" }
        expectEqual(review.runs[0].summaryState, .submitted)
    }

    // You select all of it and type something else. What the agent said isn't in there any more, so
    // you can add it again, and Cmd+Z in the text puts it back.
    @Test func aSummaryTypedOverIsAnotherOne() throws {
        var review = SavedReview()
        review.keep(try run("Mine."))
        for (text, state) in [
            ("Mine.", SavedFinding.State.drafted), ("T", .open), ("Mine.", .drafted),
            ("Mine", .drafted), ("", .open),
        ] {
            review.changeDraft { $0.summary = text }
            expectEqual(review.runs[0].summaryState, state)
        }
    }

    // A finding you edited and then added to your draft is a text of the draft from then on.
    @Test func aTextInYourDraftIsNoUnsentTextOfTheRun() throws {
        var run = try run(nil)
        run.findings[0].edited = "Mine."
        #expect(run.typedTexts.count == 1 && run.hasMoreToSend && !run.isSpent)
        run.findings[0].state = .drafted
        #expect(run.typedTexts.isEmpty && !run.hasMoreToSend && run.isSpent)
        // Your words are there again when you delete the comment.
        run.deleteTyped()
        expectEqual(run.findings[0].edited, "Mine.")
    }

    // What's saved of a PR goes 30 days after it left every list, but never a text you typed or a
    // review that may be on its way. A poll that didn't get every list doesn't count, and a PR that
    // comes back starts again.
    @Test func theCleanUpOnlyTakesWhatNobodyMisses() async throws {
        let store = try await open()
        let (typed, unsure) = (
            try ReviewData.pr("Owner-A/Repo-A#8"), try ReviewData.pr("Owner-A/Repo-A#9")
        )
        let commit = try ReviewData.commit()
        let submission = Submission(
            SentReview(.comment, run: nil, findings: [], body: "S", comments: []),
            account: "viewer-a", commit: commit, before: [], at: Rows.now)
        let (plain, edited) = (try run(nil), try run("Mine."))
        #expect(await store.files.save(pr) { $0.keep(plain) })
        #expect(await store.files.save(typed) { $0.keep(edited) })
        #expect(await store.files.save(unsure) { $0.submission = submission })
        // gone: what the poll says of every PR, nil when it can't tell.
        func tidy(_ days: Double, gone: Bool? = true) {
            store.files.tidy(now: Rows.now.addingTimeInterval(days * 86_400)) { _ in gone }
        }
        tidy(0)
        tidy(29.9)
        expectEqual(store.files[pr].runs, [plain])
        // It's in a list again, so its time starts again.
        tidy(29.9, gone: false)
        tidy(31)
        tidy(62, gone: nil)
        expectEqual(store.files[pr].runs, [plain])
        tidy(60.9)
        expectEqual(store.files[pr].runs, [plain])
        tidy(61)
        #expect(store.files[pr].isEmpty)
        #expect(store.files[typed].runs == [edited] && store.files[unsure].submission == submission)
        await ended(store.close())
        await ended(try await open().close())
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        folder.remove()
    }
}
