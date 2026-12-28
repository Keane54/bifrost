import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The store of state.json and its lock (docs/behaviour/daily-update.md, "The store").
@MainActor
@Suite("the Daily update store", .testTimeLimit)
struct DailyStateStoreTests {
    private struct Setup {
        let home: TemporaryFolder
        let layout: DailyLayout
        let log = Recorder<StoreEvent>()

        // A test home with a saved state file, or with no file.
        init(saved: Bool) throws {
            home = try TemporaryFolder()
            layout = DailyLayout(folder: home.url.appending(path: "daily-update"))
            if saved {
                try FileManager.default.createDirectory(
                    at: layout.folder, withIntermediateDirectories: true)
                try fixtureData("daily-update/state.json").write(to: layout.stateFile)
            }
        }

        func open() async throws -> DailyStateStore {
            try await DailyStateStore.open(layout: layout, log: log)
        }
    }

    // The next open has what the last one saved, and the folder gets no other file.
    @Test func aSaveIsThereAtTheNextOpen() async throws {
        let setup = try Setup(saved: true)
        defer { setup.home.remove() }
        let store = try await setup.open()
        var next = store.state
        next.setSkipped(true)
        store.keep(next)
        await store.saved()
        await store.close()
        let again = try await setup.open()
        #expect(again.state.marks.skipped)
        try expectEqual(names(setup.layout.folder), [".lock", "state.json"])
        #expect(setup.log.values.isEmpty)
    }

    @Test func aSavedStateOpensWithEveryValue() async throws {
        let setup = try Setup(saved: true)
        defer { setup.home.remove() }
        let store = try await setup.open()
        let state = store.state
        expectEqual(state.marks.date, "2026-11-17")
        #expect(state.marks.firstShown)
        #expect(!state.marks.secondShown)
        expectEqual(state.marks.sent, ["area-2": Date(timeIntervalSince1970: 1_780_001_000)])
        expectEqual(state.lastSent, ["area-1": Date(timeIntervalSince1970: 1_779_900_000)])
        expectEqual(state.prevSent, ["area-1": Date(timeIntervalSince1970: 1_779_800_000)])
        let view = try #require(state.areas["area-1"])
        expectEqual(view.draft, "**Update**\nDone: one thing")
        #expect(view.edited)
        #expect(view.moved)
        expectEqual(view.pending, "**Update**\nA newer draft")
        expectEqual(view.since, Date(timeIntervalSince1970: 1_780_000_000))
        expectEqual(
            view.items.first,
            DailyItem(
                kind: .ticket, id: "T-1", title: "A ticket", from: "Open", to: "Done",
                url: "https://example.test/T-1"))
        expectEqual(view.items.last, DailyItem(kind: .pr, id: "PR-7", title: "A merged PR"))
        #expect(state.areas["area-2"]?.since == nil)
        expectEqual(state.unplaced, [DailyItem(kind: .ticket, id: "T-9", title: "Unplaced")])
        expectEqual(
            state.lastRun,
            DailyRun(
                at: Date(timeIntervalSince1970: 1_780_003_600), ok: false, failure: .timeout))
        // A save of the same state gives the same file.
        store.keep(state)
        await store.saved()
        try expectEqual(readSaved(setup.layout.stateFile), fixtureJSON("daily-update/state.json"))
    }

    @Test func aMissingFileGivesTheEmptyState() async throws {
        let setup = try Setup(saved: false)
        defer { setup.home.remove() }
        let store = try await setup.open()
        expectEqual(store.state, .empty)
        var next = store.state
        next.rollDay(to: "2026-11-18")
        store.keep(next)
        await store.saved()
        try expectEqual(readSaved(setup.layout.stateFile).fields?["version"], 1)
    }

    @Test func aSecondOpenIsRefused() async throws {
        let setup = try Setup(saved: false)
        defer { setup.home.remove() }
        let first = try await setup.open()
        // A state file appears while the first copy runs.
        try fixtureData("daily-update/state.json").write(to: setup.layout.stateFile)
        await #expect(throws: DailyStoreError.otherCopy) { try await setup.open() }
        expectEqual(
            DailyStoreError.otherCopy.message,
            "Daily update is running in another copy of Bifrost.")
        // The refused copy wrote nothing.
        try expectEqual(names(setup.layout.folder), [".lock", "state.json"])
        try expectEqual(
            Data(contentsOf: setup.layout.stateFile), fixtureData("daily-update/state.json"))
        await first.close()
    }

    @Test func aClosedStoreFreesTheLock() async throws {
        let setup = try Setup(saved: false)
        defer { setup.home.remove() }
        let first = try await setup.open()
        await first.close()
        // A closed store keeps and writes nothing.
        var next = first.state
        next.rollDay(to: "2026-11-18")
        first.keep(next)
        await first.saved()
        expectEqual(first.state, .empty)
        #expect(!FileManager.default.fileExists(atPath: path(setup.layout.stateFile)))
        let second = try await setup.open()
        await second.close()
    }

    // Two closes at the same time both end, and they free the lock one time.
    @Test func aSecondCloseWaitsForTheFirst() async throws {
        let setup = try Setup(saved: false)
        defer { setup.home.remove() }
        let first = try await setup.open()
        var next = first.state
        next.rollDay(to: "2026-11-18")
        first.keep(next)
        await first.saved()
        async let one: Void = first.close()
        async let two: Void = first.close()
        _ = await (one, two)
        #expect(FileManager.default.fileExists(atPath: path(setup.layout.stateFile)))
        let second = try await setup.open()
        expectEqual(second.state, next)
        await second.close()
    }

    // A file that can't be read, here a folder at its path, is never written over. The state then
    // lasts until the quit.
    @Test func aFileThatCannotBeReadKeepsTheStateInMemory() async throws {
        let setup = try Setup(saved: false)
        defer { setup.home.remove() }
        try FileManager.default.createDirectory(
            at: setup.layout.stateFile, withIntermediateDirectories: true)
        let store = try await setup.open()
        expectEqual(store.state, .empty)
        let failed = setup.log.values.contains {
            if case .readFailed = $0 { true } else { false }
        }
        #expect(failed)
        var next = store.state
        next.setSkipped(true)
        store.keep(next)
        await store.saved()
        #expect(store.state.marks.skipped)
        await store.close()
        try expectEqual(names(setup.layout.folder), [".lock", "state.json"])
        try expectEqual(names(setup.layout.stateFile), [])
    }

    @Test func theLayoutHasItsFiles() {
        let layout = DailyLayout(
            folder: URL(filePath: "/tmp/x/daily-update", directoryHint: .isDirectory))
        expectEqual(layout.stateFile.lastPathComponent, "state.json")
        expectEqual(layout.exportFile.lastPathComponent, "settings.json")
        expectEqual(layout.runsFolder.lastPathComponent, "runs")
        expectEqual(layout.lockFile.lastPathComponent, ".lock")
    }
}
