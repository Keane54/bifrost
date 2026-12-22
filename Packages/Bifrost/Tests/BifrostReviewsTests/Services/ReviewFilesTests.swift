// The files of what you typed (ReviewFiles) and their form (SavedReview): what a write, a crash in
// the middle of one, a damaged file and a file of a later Bifrost do
// (docs/behaviour/reviews.md, "What's saved of your review").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the files of your typed reviews", .testTimeLimit)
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

    private func typed(_ summary: String) throws -> TypedReview {
        let mark = RecommendationMark(
            value: .approve, why: "", headSHA: try ReviewData.commit(), reviewID: nil,
            at: Rows.at(-5))
        return TypedReview(mark, summary: summary, form: .findings([0, 2]))
    }

    // The file has a place of its own by the repository and the number in lower case, only you can
    // read it, and it isn't in state.json.
    @Test func eachPRHasItsOwnFile() async throws {
        let store = try await open()
        let typed = try typed("Two points.")
        #expect(await store.files.save(pr) { $0.typed = typed })
        #expect(
            file.path(percentEncoded: false)
                == folder.realPath + "/reviews/prs/owner-a/repo-a/7.json")
        let mode = try FileManager.default.attributesOfItem(
            atPath: file.path(percentEncoded: false))[.posixPermissions]
        #expect(mode as? Int == 0o600)
        #expect(try fields()["version"] == 1 && fields()["pr"] == .string(pr.text))
        await ended(store.close())
        let next = try await open()
        #expect(next.files[pr].typed == typed && next.state.prs[pr] == nil)
        // With nothing left in it, the next start takes the file away.
        #expect(await next.files.save(pr) { $0.typed = nil })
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
        let typed = try typed("Two points.")
        #expect(await store.files.save(pr) { $0.typed = typed })
        await ended(store.close())
        // A file of the Finder beside the folders and the files is nobody's.
        for folder in [layout.reviewsFolder, layout.reviewFile(pr).deletingLastPathComponent()] {
            try Data("x".utf8).write(to: folder.appending(path: ".DS_Store"))
        }
        let next = try await open()
        #expect(next.files.prs == [pr])
        #expect(next.files[try ReviewData.pr("owner-a/\(name.uppercased())#7")].typed == typed)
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
            let typed = try typed(text)
            store.files.type(pr) { $0.typed = typed }
        }
        #expect(store.files[pr].typed?.summary == "Two" && renames.withLock { $0 } == 0)
        await clock.waitForSleepers(1)
        let waiting = store.files.typingTask(pr)
        clock.advance(by: ReviewFiles.typingWait)
        await ended(waiting)
        let last = try typed("Two points")
        store.files.type(pr) { $0.typed = last }
        await ended(store.close())
        #expect(renames.withLock { $0 } == 2)
        let next = try await open()
        #expect(next.files[pr].typed == last)
        await ended(next.close())
        folder.remove()
    }

    // Bifrost stops in the middle of a write: the file still holds the text from before, whole.
    @Test func aWriteThatStopsHalfwayLeavesTheTextFromBefore() async throws {
        let store = try await open()
        let before = try typed("Before.")
        #expect(await store.files.save(pr) { $0.typed = before })
        await ended(store.close())
        let system = WriteSteps.system
        let steps = WriteSteps(
            sync: system.sync,
            rename: { from, to in
                if to.hasSuffix("/7.json") { throw POSIXError(.EIO) }
                try system.rename(from, to)
            })
        let broken = try await open(steps: steps)
        let after = try typed("After.")
        #expect(await !broken.files.save(pr) { $0.typed = after })
        #expect(broken.files[pr].typed == after)
        await ended(broken.close())
        let next = try await open()
        #expect(next.files[pr].typed == before)
        await ended(next.close())
        folder.remove()
    }

    // A file Bifrost can't make sense of moves aside whole, and nothing writes over it, not even a
    // second one.
    @Test(arguments: ["{\"version\": 1, \"typed\"", "[]", "{\"version\": 1, \"typed\": 3}"])
    func aFileThatDoesNotReadIsKeptAside(_ text: String) async throws {
        var names: Set<String> = []
        for _ in 0..<2 {
            try put(text)
            let store = try await open()
            let name = try #require(store.files.unreadable(pr))
            names.insert(name)
            let kept = file.deletingLastPathComponent().appending(path: name)
            #expect(try String(contentsOf: kept, encoding: .utf8) == text)
            let typed = try typed("New.")
            #expect(await store.files.save(pr) { $0.typed = typed })
            #expect(try String(contentsOf: kept, encoding: .utf8) == text)
            await ended(store.close())
        }
        #expect(names.count == 2)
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
        #expect(store.files[pr].earlier == ["Before."])
        #expect(
            FileManager.default.fileExists(atPath: left.path(percentEncoded: false)) == !later)
        await ended(store.close())
        folder.remove()
    }

    // A file of a later Bifrost stays as it is, so nothing is saved for its PR, and a review that
    // needs a record first can't go.
    @Test func aFileOfALaterBifrostIsLeftAlone() async throws {
        let text = "{\"version\": 2, \"typed\": 3}"
        try put(text)
        let store = try await open()
        let typed = try typed("New.")
        store.files.type(pr) { $0.typed = typed }
        #expect(await !store.files.save(pr) { $0.typed = typed })
        let writes = ReviewWrites(files: store.files, clock: ManualClock())
        #expect(
            await !writes.willSend(pr, account: Rows.viewer, commit: try ReviewData.commit()))
        await ended(store.close())
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
        folder.remove()
    }

    // What a later Bifrost adds to a file of this version stays when this one saves, and an
    // operation of a kind or a state it doesn't know keeps the submission open.
    @Test(arguments: [("reply", "sent"), ("review", "queued")])
    func whatThisBifrostDoesNotKnowStays(_ kind: String, _ state: String) async throws {
        let operation = """
            {"id": "o1", "kind": "\(kind)", "state": "\(state)", "sentAt": 1794312000000,
             "content": {"verdict": "COMMENT", "summary": "S"}, "tries": [{"n": 1}]}
            """
        try put(
            """
            {"version": 1, "pr": "Owner-A/Repo-A#7", "notes": ["n"], "submission":
             {"id": "s1", "clickedAt": 1794312000000, "account": "viewer-a", "extra": true,
              "commit": "\(try ReviewData.commit().hex)", "operations": [\(operation)]}}
            """)
        let store = try await open()
        let writes = ReviewWrites(files: store.files, clock: ManualClock())
        #expect(writes.waitsForPoll(pr))
        writes.checkComments()
        #expect(writes.checkTask(pr) == nil)
        let typed = try typed("New.")
        #expect(await store.files.save(pr) { $0.typed = typed })
        let saved = try fields()
        #expect(saved["notes"] == ["n"])
        let submission = try #require(saved["submission"]?.object)
        #expect(submission["extra"] == true)
        #expect(
            submission["operations"]?.array?.first
                == (try JSONDecoder().decode(JSONValue.self, from: Data(operation.utf8))))
        await ended(store.close())
        folder.remove()
    }
}
