import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// The store of unsent-text.json (docs/behaviour/stores.md, "unsent-text.json").
@MainActor
@Suite("unsent-text store", .testTimeLimit)
struct UnsentTextStoreTests {
    let folder: TemporaryFolder
    let clock = ManualClock()
    let log = Recorder<StoreEvent>()
    var file: URL { folder.url.appending(path: "unsent-text.json") }
    var copy: URL { folder.url.appending(path: "unsent-text.json.unreadable") }

    init() throws {
        folder = try TemporaryFolder()
    }

    private func open(steps: WriteSteps = .system) async -> UnsentTextStore {
        await UnsentTextStore.open(file: file, clock: clock, log: log, steps: steps)
    }

    private func text() -> String {
        (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    // Two drafts are there after a restart, and a sent one goes without the other. Only the user
    // can read the file, and no temporary file stays beside it.
    @Test func eachDraftSurvivesARestartUntilItsSent() async throws {
        defer { folder.remove() }
        let first = await open()
        first.setMessage("a", "one\ntwo")
        first.setMessage("b", "three")
        await first.saveNow()
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
        expectEqual(mode as? Int, 0o600)
        let second = await open()
        expectEqual(second.message("a"), "one\ntwo")
        expectEqual(second.message("b"), "three")
        second.removeMessage("a")
        await second.saveNow()
        let third = await open()
        expectEqual(third.message("a"), "")
        expectEqual(third.message("b"), "three")
        #expect(third.problem == nil)
        #expect(!text().contains("one"))
        try expectEqual(names(folder.url), ["unsent-text.json"])
        #expect(log.values.isEmpty)
    }

    // The save comes 500 ms after the first change, also while the user types on. A sent message
    // doesn't wait for the timer.
    @Test func typingOnDoesntPutTheSaveOff() async throws {
        defer { folder.remove() }
        let store = await open()
        store.setMessage("a", "h")
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        store.setMessage("a", "hello")
        clock.advance(by: .milliseconds(200))
        await waitUntil { text().contains("hello") }
        store.removeMessage("a")
        await waitUntil { !text().contains("hello") }
        expectEqual(clock.sleeperCount, 0)
    }

    // A file that isn't JSON is kept beside the new one, and the store says where.
    @Test func aDamagedFileIsKept() async throws {
        defer { folder.remove() }
        try Data("{ \"messages\": { \"a\": \"half".utf8).write(to: file)
        let store = await open()
        let problem = try #require(store.problem)
        #expect(problem.hasPrefix("Bifrost couldn't read some of the text you hadn't sent."))
        #expect(problem.contains("unsent-text.json.unreadable"))
        store.setMessage("b", "new")
        await store.saveNow()
        #expect(try String(contentsOf: copy, encoding: .utf8).hasSuffix("half"))
        let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions]
        expectEqual(mode as? Int, 0o600)
        let next = await open()
        expectEqual(next.message("b"), "new")
        #expect(next.problem == nil)
    }

    // A value of another kind doesn't cost the user the other texts, and the file is still kept
    // whole. A field of a newer version stays in the file.
    @Test(arguments: [
        #"{"messages":{"a":"one","b":5},"newSession":"go","later":1}"#,
        #"{"messages":{"a":"one"},"newSession":"go","starting":[],"later":1}"#,
    ])
    func anOddValueKeepsTheOtherTexts(old: String) async throws {
        defer { folder.remove() }
        try Data(old.utf8).write(to: file)
        let store = await open()
        expectEqual(store.message("a"), "one")
        expectEqual(store.promptToShow(), "go")
        #expect(store.problem != nil)
        await store.saveNow()
        try expectEqual(String(contentsOf: copy, encoding: .utf8), old)
        try expectEqual(
            readSaved(file), ["messages": ["a": "one"], "newSession": "go", "later": 1])
    }

    // JSON that isn't an object at all is kept too.
    @Test func aFileOfAnotherShapeIsKept() async throws {
        defer { folder.remove() }
        try Data(#"["one"]"#.utf8).write(to: file)
        let store = await open()
        #expect(store.problem != nil)
        await store.saveNow()
        try expectEqual(String(contentsOf: copy, encoding: .utf8), #"["one"]"#)
    }

    // A file that can't be read stays as it is, and the texts of this run stay in memory.
    @Test func aFileThatCantBeReadIsNeverWrittenOver() async throws {
        defer { folder.remove() }
        // A folder in the place of the file gives a read error.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let store = await open()
        let problem = try #require(store.problem)
        #expect(problem.hasPrefix("Bifrost couldn't open the text you hadn't sent"))
        store.setMessage("a", "one")
        await store.saveNow()
        #expect(isFolder(file))
        expectEqual(store.message("a"), "one")
        try expectEqual(names(folder.url), ["unsent-text.json"])
    }

    // A write that fails, as on a full disk, is tried again without another change.
    @Test func aFailedSaveIsTriedAgain() async throws {
        defer { folder.remove() }
        let store = await open()
        // A folder in the place of the file makes the write fail.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.setMessage("a", "one")
        await store.saveNow()
        expectEqual(log.values.count, 1)
        try FileManager.default.removeItem(at: file)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await waitUntil { text().contains("one") }
    }

    // A quit, or a close of the window, tries a save that failed again at once, as there may be no
    // later try.
    @Test func aQuitTriesAFailedSaveAgain() async throws {
        defer { folder.remove() }
        let store = await open()
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.setMessage("a", "one")
        await store.saveNow()
        try FileManager.default.removeItem(at: file)
        await store.saveNow()
        #expect(text().contains("one"))
    }

    // While the saves fail the store says so, once: closing it lasts until a save has worked and
    // another one fails.
    @Test func aFailedSaveIsSaidOnce() async throws {
        defer { folder.remove() }
        let store = await open()
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.setMessage("a", "one")
        await store.saveNow()
        expectEqual(
            store.saveProblem?.hasPrefix("Bifrost couldn't save the text you haven't"), true)
        store.hideSaveProblem()
        await store.saveNow()
        #expect(store.saveProblem == nil)
        try FileManager.default.removeItem(at: file)
        await store.saveNow()
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.setMessage("a", "two")
        await store.saveNow()
        #expect(store.saveProblem != nil)
        try FileManager.default.removeItem(at: file)
        await store.saveNow()
        #expect(store.saveProblem == nil)
        #expect(text().contains("two"))
    }

    // When a damaged file can't be copied, nothing is written over it, and the store says it's
    // still where it was. It never names a copy that isn't there.
    @Test func aCopyThatFailsLeavesTheDamagedFile() async throws {
        defer { folder.remove() }
        let old = "{ \"messages\": { \"a\": \"half"
        try Data(old.utf8).write(to: file)
        try FileManager.default.createDirectory(
            at: copy.appending(path: "in-the-way"), withIntermediateDirectories: true)
        let store = await open()
        let problem = try #require(store.problem)
        #expect(problem.hasSuffix("/unsent-text.json."))
        #expect(store.saveProblem != nil)
        store.setMessage("b", "new")
        await store.saveNow()
        expectEqual(text(), old)
        try FileManager.default.removeItem(at: copy)
        await store.saveNow()
        try expectEqual(String(contentsOf: copy, encoding: .utf8), old)
        #expect(text().contains("new"))
        #expect(store.saveProblem == nil)
    }

    // No log event has any of the text, whatever goes wrong with the file: it doesn't parse, its
    // copy fails, a save fails, or it can't be read.
    @Test func noLogEventHasTheText() async throws {
        defer { folder.remove() }
        let secret = "do-not-log-me"
        try Data("{ \"messages\": { \"a\": \"\(secret)".utf8).write(to: file)
        // A folder with something in it, in the place of the copy, makes the copy fail.
        try FileManager.default.createDirectory(
            at: copy.appending(path: "in-the-way"), withIntermediateDirectories: true)
        let store = await open()
        store.setMessage("b", secret)
        await store.saveNow()
        try FileManager.default.removeItem(at: copy)
        await store.saveNow()
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.setPrompt(secret)
        await store.saveNow()
        _ = await open()
        #expect(log.values.count >= 4)
        for event in log.values { #expect(!String(reflecting: event).contains(secret)) }
    }

    // The prompt of a start stays on disk until the start works. One that failed, or that a quit
    // cut short, is in the next dialog, above anything typed since.
    @Test func thePromptOfAStartGoesOnlyOnceItWorks() async throws {
        defer { folder.remove() }
        let store = await open()
        store.setPrompt("fix it")
        store.startAccepted("fix it")
        expectEqual(store.promptToShow(), "")
        await store.saveNow()
        // A quit during the start.
        let second = await open()
        expectEqual(second.promptToShow(), "fix it")
        second.startAccepted("fix it")
        second.setPrompt("and this")
        second.startEnded(worked: false)
        expectEqual(second.promptToShow(), "fix it\n\nand this")
        second.startAccepted("fix it\n\nand this")
        second.startEnded(worked: true)
        expectEqual(second.promptToShow(), "")
        await second.saveNow()
        try expectEqual(readSaved(file), ["messages": [:]])
    }

    // A start that fails while the next dialog is open doesn't lose its prompt to the start of
    // that dialog.
    @Test func aFailedPromptWaitsForTheDialogAfterTheOpenOne() async throws {
        defer { folder.remove() }
        let store = await open()
        store.startAccepted("first")
        expectEqual(store.promptToShow(), "")
        store.setPrompt("second")
        store.startEnded(worked: false)
        store.startAccepted("second")
        store.startEnded(worked: true)
        expectEqual(store.promptToShow(), "first")
    }
}
