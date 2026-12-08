import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// FolderWatcher on real FSEvents, over folders in the test's own temporary folder, with a short
// latency so the tests are quick, and every wait bounded by 5 s. FSEvents hands a stream's
// events over in order, so once a watched file's report has come, anything an earlier write
// would have reported has come too. A test that shows a stream reports nothing more has a batch
// on its way at the stop: it writes, then flushes the stream, so the batch has reached the main
// actor's queue while the test still holds the main actor, and stops. A control watcher on the
// same folder is the barrier, as every watcher uses one serial queue and the control's batch
// queues on the main actor after the stale one. Once the control has reported, the stale batch has
// run, and been dropped if the watcher is correct.

private let quick = Duration.milliseconds(50)
// Every wait on this limit waits for something that must come, and ends as soon as it does, so the
// limit only matters when a test fails. It's long because fseventsd can fall well behind on a busy
// Mac, and a short limit failed correct builds there.
private let limit = Duration.seconds(30)

private struct Report: Equatable {
    var folder: String
    var name: String
}

// What one watch reported, in order.
@MainActor
private final class Reports {
    var all: [Report] = []

    func record(_ folder: String, _ name: String) {
        all.append(Report(folder: folder, name: name))
    }
}

private func write(_ text: String, to path: String) throws {
    try Data(text.utf8).write(to: URL(filePath: path))
}

// Flushes the watcher until the batch for a write has come, holding the main actor all the while,
// so the batch's Task is queued and has not run. FSEvents may not know of the write at the first
// flush, so it tries again, for up to 30 s on a busy Mac.
@MainActor
private func flushUntilBatch(_ watcher: FolderWatcher) -> Bool {
    for _ in 0..<3_000 {
        if watcher.flush() > 0 { return true }
        usleep(10_000)
    }
    return false
}

@MainActor
@Suite("Folder watcher", .testTimeLimit, .tags(.timing))
struct FolderWatcherTests {
    // The temporary folder sits behind /var, so FSEvents reports it as /private/var/..., and the
    // report still names the folder as it was given.
    @Test func aWriteToAWatchedNameIsReported() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        #expect(folder.realPath != folder.path)
        let watcher = FolderWatcher(latency: quick)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([folder.path], names: ["module.js", "other.js"]) {
            reports.record($0, $1)
        }
        let code = Report(folder: folder.path, name: "module.js")

        try write("one()", to: folder.appending("module.js"))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        #expect(reports.all.allSatisfy { $0 == code })

        // A bundler writes a temporary file and renames it over the old one. The name is another
        // one, so the wait is for the rename's own report, and a late batch from the first write
        // can only add module.js beside it.
        reports.all = []
        try write("two()", to: folder.appending("other.js.tmp"))
        #expect(rename(folder.appending("other.js.tmp"), folder.appending("other.js")) == 0)
        let renamed = Report(folder: folder.path, name: "other.js")
        #expect(await waitUntil(within: limit) { reports.all.contains(renamed) })
        #expect(reports.all.allSatisfy { $0 == renamed || $0 == code })
    }

    @Test func otherNamesAndSubfoldersAreIgnored() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let source = folder.appending("src")
        try FileManager.default.createDirectory(
            atPath: source, withIntermediateDirectories: false)
        let watcher = FolderWatcher(latency: quick)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([folder.path], names: ["module.js", "bifrost-module.json"]) {
            reports.record($0, $1)
        }

        try write("a()", to: folder.appending("other.js"))
        try write("b()", to: "\(source)/module.js")
        try write("{}", to: folder.appending("module.json"))
        try write("{}", to: folder.appending("bifrost-module.json"))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        #expect(
            reports.all.allSatisfy {
                $0 == Report(folder: folder.path, name: "bifrost-module.json")
            })
    }

    @Test func stopEndsReports() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let watcher = FolderWatcher(latency: quick)
        let control = FolderWatcher(latency: quick)
        defer { control.stop() }
        let (reports, controlReports) = (Reports(), Reports())
        watcher.watch([folder.path], names: ["module.js"]) { reports.record($0, $1) }
        control.watch([folder.path], names: ["module.js"]) { controlReports.record($0, $1) }

        // The batch has reached the main actor's queue by the stop, and has not run.
        try write("one()", to: folder.appending("module.js"))
        #expect(flushUntilBatch(watcher))
        control.flush()
        watcher.stop()
        #expect(await waitUntil(within: limit) { !controlReports.all.isEmpty })
        #expect(reports.all.isEmpty)
    }

    // The second watch takes the first one's place: its folder and its callback, and nothing
    // from the first folder reaches either.
    @Test func watchingANewSetDropsTheOld() async throws {
        let (old, new) = (try TemporaryFolder(), try TemporaryFolder())
        defer {
            old.remove()
            new.remove()
        }
        let watcher = FolderWatcher(latency: quick)
        let control = FolderWatcher(latency: quick)
        defer {
            watcher.stop()
            control.stop()
        }
        let (first, second, controlReports) = (Reports(), Reports(), Reports())
        watcher.watch([old.path], names: ["module.js"]) { first.record($0, $1) }
        control.watch([old.path], names: ["module.js"]) { controlReports.record($0, $1) }

        try write("one()", to: old.appending("module.js"))
        #expect(flushUntilBatch(watcher))
        control.flush()
        watcher.watch([new.path], names: ["module.js"]) { second.record($0, $1) }
        #expect(await waitUntil(within: limit) { !controlReports.all.isEmpty })
        #expect(first.all.isEmpty)

        try write("two()", to: new.appending("module.js"))
        #expect(await waitUntil(within: limit) { !second.all.isEmpty })
        #expect(first.all.isEmpty)
        #expect(second.all.allSatisfy { $0 == Report(folder: new.path, name: "module.js") })
    }

    // A change that FSEvents has handed over, but that the main actor hasn't reported when the
    // watch is set again, isn't lost: the new watch carries on from the old one's last report.
    @Test func settingTheWatchAgainKeepsAChangeOnItsWay() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let watcher = FolderWatcher(latency: quick)
        defer { watcher.stop() }
        let (first, second) = (Reports(), Reports())
        watcher.watch([folder.path], names: ["module.js"]) { first.record($0, $1) }

        try write("one()", to: folder.appending("module.js"))
        #expect(flushUntilBatch(watcher))
        watcher.watch([folder.path], names: ["module.js", "bifrost-module.json"]) {
            second.record($0, $1)
        }
        #expect(await waitUntil(within: limit) { !second.all.isEmpty })
        #expect(first.all.isEmpty)
        #expect(second.all.allSatisfy { $0 == Report(folder: folder.path, name: "module.js") })
    }

    // A folder that's new to the watch gets no replay of what happened in it before, but what
    // happens in it from then on is reported.
    @Test func aNewFolderGetsNoHistory() async throws {
        let (a, b) = (try TemporaryFolder(), try TemporaryFolder())
        defer {
            a.remove()
            b.remove()
        }
        let watcher = FolderWatcher(latency: quick)
        let control = FolderWatcher(latency: quick)
        defer {
            watcher.stop()
            control.stop()
        }
        let reports = Reports()
        watcher.watch([a.path], names: ["module.js"]) { reports.record($0, $1) }
        // The control sees the write in B, so FSEvents holds it as history before the next watch.
        let seen = Reports()
        control.watch([b.path], names: ["module.js"]) { seen.record($0, $1) }
        try write("one()", to: b.appending("module.js"))
        #expect(await waitUntil(within: limit) { !seen.all.isEmpty })

        watcher.watch([a.path, b.path], names: ["module.js"]) { reports.record($0, $1) }
        watcher.flush()
        // A's report comes after the history, so by then B's would have come.
        try write("two()", to: a.appending("module.js"))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        #expect(reports.all.allSatisfy { $0.folder == a.path })

        try write("three()", to: b.appending("module.js"))
        #expect(await waitUntil(within: limit) { reports.all.contains { $0.folder == b.path } })
    }
}
