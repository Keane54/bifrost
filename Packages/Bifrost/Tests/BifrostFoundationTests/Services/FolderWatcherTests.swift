import BifrostTestSupport
import CoreServices
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BifrostFoundation

// FolderWatcher on a real file system with no fake watcher, each watched folder a dist in a
// temporary folder of its own, as a module's dist sits in the module, so its parent's watch fires
// for nothing but the test. A test that's about one source turns the others off, so kqueue alone
// has to carry a write in place, the poll alone a change nothing else reports, and so on, and
// FSEvents running minutes late on a busy Mac can't stand in for either. Each watcher gets a poll
// of its own, so a test can tell when polling runs. A write in place is one write() over a file
// that's already there, so a look can't land half way through it. A look can land in the middle of
// a rename, and then its name comes twice, so after one a test asks which names were reported and
// not how often (theSameReportAgainReloadsNothing shows the hub doesn't mind). Waits for something
// that must come end as soon as it does, and before a test says nothing more came it lets the
// reconciler's queue and the main actor run everything already sent.

private let quick = Duration.milliseconds(50)
// Long, as fseventsd and the scheduler can fall well behind on a busy Mac. A wait only gets near it
// when a test fails.
private let limit = Duration.seconds(30)

private let code = "module.js"
private let manifest = "bifrost-module.json"
private let sample = "sample-data.json"
private let record = "bifrost-publication.json"
private let watched: Set<String> = [code, manifest, sample, record]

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

    func count(_ name: String) -> Int {
        all.count { $0.name == name }
    }

    var names: [String] { all.map(\.name) }
}

// A value the reconciler's queue and the test both reach.
private final class Shared<Value: Sendable>: Sendable {
    private let state: Mutex<Value>

    init(_ value: Value) {
        state = Mutex(value)
    }

    var value: Value {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    // Sets the value and gives the old one.
    func swap(_ new: Value) -> Value {
        state.withLock { value in
            defer { value = new }
            return value
        }
    }
}

// Watchers whose queue a failing test left stuck, kept so nothing ever stops them and waits.
private let stuckWatchers = Mutex<[FolderWatcher]>([])

// A dist folder in a temporary folder of its own, or, when linked, reached through a link there,
// as a folder in the user's temp folder is (/var/folders/... behind /private/var). The test's own
// link is there whatever TMPDIR the run gives, which can have none.
private struct Dist {
    let root: TemporaryFolder
    let path: String
    private let real: String

    init(linked: Bool = false) throws {
        root = try TemporaryFolder()
        real = linked ? "real/dist" : "dist"
        path = root.appending(linked ? "linked/dist" : "dist")
        if linked {
            try makeFolder(root.appending("real"))
            try FileManager.default.createSymbolicLink(
                atPath: root.appending("linked"), withDestinationPath: root.appending("real"))
        }
        try makeFolder(root.appending(real))
    }

    // The path FSEvents reports, with every link resolved.
    var realPath: String { root.realPath + "/" + real }

    func appending(_ name: String) -> String { "\(path)/\(name)" }

    func remove() { root.remove() }
}

// Writes the text over the file where it is, as a write in place does: the same inode, one write()
// from the start, and the file cut to the text's length if it was longer.
private func writeInPlace(_ text: String, to path: String) throws {
    let descriptor = open(path, O_WRONLY | O_CREAT | O_CLOEXEC, 0o644)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { close(descriptor) }
    let bytes = Array(text.utf8)
    var info = stat()
    guard fstat(descriptor, &info) == 0, pwrite(descriptor, bytes, bytes.count, 0) == bytes.count
    else { throw CocoaError(.fileWriteUnknown) }
    if info.st_size > bytes.count, ftruncate(descriptor, off_t(bytes.count)) != 0 {
        throw CocoaError(.fileWriteUnknown)
    }
}

// Writes the text beside the file and renames it over the name, as a bundler or an editor's safe
// save does, which gives the name a new inode.
private func safeSave(_ text: String, to path: String) throws {
    let staged = path + ".saving"
    try writeInPlace(text, to: staged)
    guard rename(staged, path) == 0 else { throw CocoaError(.fileWriteUnknown) }
}

private func makeFolder(_ path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
}

// A watcher with its own poll, quick to hand FSEvents over. sources says what can start a look.
@MainActor
private func makeWatcher(
    _ sources: FolderReconciler.Sources = .all, poll: FolderPoll = FolderPoll(),
    duringLook: (@Sendable () -> Void)? = nil
) -> FolderWatcher {
    FolderWatcher(latency: quick, poll: poll, sources: sources, duringLook: duringLook)
}

// Holds the main actor until the reconciler has sent it a report, so that report is on its way
// and hasn't run yet.
@MainActor
private func holdUntilSent(_ watcher: FolderWatcher) -> Bool {
    for _ in 0..<30_000 {
        if watcher.counts.sent > 0 { return true }
        usleep(1_000)
    }
    return false
}

// Lets the reconciler finish what's on its queue and the main actor run every report sent so far,
// so a report that was coming has come.
@MainActor
private func settle(_ watcher: FolderWatcher) async {
    watcher.drain()
    let sent = watcher.counts.sent
    await waitUntil(within: limit) { watcher.deliveries >= sent }
}

@MainActor
@Suite("Folder watcher", .testTimeLimit, .tags(.timing))
struct FolderWatcherTests {
    // The folder's reached through a link, so FSEvents reports it by its real path, and the
    // report still names the folder as it was given.
    @Test func aWriteToAWatchedNameIsReported() async throws {
        let dist = try Dist(linked: true)
        defer { dist.remove() }
        #expect(dist.realPath != dist.path)
        try writeInPlace("one()", to: dist.appending(code))
        let watcher = makeWatcher()
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: [code, "other.js"]) { reports.record($0, $1) }

        try writeInPlace("two()", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        expectEqual(reports.all, [Report(folder: dist.path, name: code)])

        try safeSave("two()", to: dist.appending("other.js"))
        #expect(await waitUntil(within: limit) { reports.count("other.js") > 0 })
        await settle(watcher)
        expectEqual(reports.count(code), 1)
        #expect(reports.all.allSatisfy { $0.folder == dist.path })
    }

    @Test func otherNamesAndSubfoldersAreIgnored() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try makeFolder(dist.appending("src"))
        try writeInPlace("{}", to: dist.appending(manifest))
        let watcher = makeWatcher()
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: [code, manifest]) { reports.record($0, $1) }

        try writeInPlace("a()", to: dist.appending("other.js"))
        try writeInPlace("b()", to: dist.appending("src/module.js"))
        try writeInPlace("{}", to: dist.appending("module.json"))
        try writeInPlace("[]", to: dist.appending(manifest))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        watcher.hint()
        await settle(watcher)
        expectEqual(reports.all, [Report(folder: dist.path, name: manifest)])
    }

    // The report has reached the main actor's queue by the stop, and hasn't run.
    @Test func stopEndsReports() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let watcher = makeWatcher()
        let reports = Reports()
        watcher.watch([dist.path], names: [code]) { reports.record($0, $1) }

        try writeInPlace("two()", to: dist.appending(code))
        #expect(holdUntilSent(watcher))
        watcher.stop()
        #expect(await waitUntil(within: limit) { watcher.deliveries == watcher.counts.sent })
        #expect(reports.all.isEmpty)
    }

    // The second watch takes the first one's place: its folder and its callback, and nothing
    // from the first folder reaches either.
    @Test func watchingANewSetDropsTheOld() async throws {
        let (old, new) = (try Dist(), try Dist())
        defer {
            old.remove()
            new.remove()
        }
        for dist in [old, new] { try writeInPlace("one()", to: dist.appending(code)) }
        let watcher = makeWatcher()
        defer { watcher.stop() }
        let (first, second) = (Reports(), Reports())
        watcher.watch([old.path], names: [code]) { first.record($0, $1) }

        try writeInPlace("two()", to: old.appending(code))
        #expect(holdUntilSent(watcher))
        watcher.watch([new.path], names: [code]) { second.record($0, $1) }
        await settle(watcher)
        #expect(first.all.isEmpty)
        #expect(second.all.isEmpty)

        try writeInPlace("two()", to: new.appending(code))
        #expect(await waitUntil(within: limit) { !second.all.isEmpty })
        await settle(watcher)
        #expect(first.all.isEmpty)
        expectEqual(second.all, [Report(folder: new.path, name: code)])
    }

    // A change found but not yet reported when the watch is set again for the same folder isn't
    // lost, and goes to the new callback.
    @Test func settingTheWatchAgainKeepsAChangeOnItsWay() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let watcher = makeWatcher()
        defer { watcher.stop() }
        let (first, second) = (Reports(), Reports())
        watcher.watch([dist.path], names: [code]) { first.record($0, $1) }

        try writeInPlace("two()", to: dist.appending(code))
        #expect(holdUntilSent(watcher))
        watcher.watch([dist.path], names: [code, manifest]) { second.record($0, $1) }
        #expect(await waitUntil(within: limit) { !second.all.isEmpty })
        await settle(watcher)
        #expect(first.all.isEmpty)
        expectEqual(second.all, [Report(folder: dist.path, name: code)])
    }

    // A folder that's new to the watch starts from how it is, so a write before the watch isn't
    // reported, and what happens in it from then on is.
    @Test func aNewFolderGetsNoHistory() async throws {
        let (a, b) = (try Dist(), try Dist())
        defer {
            a.remove()
            b.remove()
        }
        for dist in [a, b] { try writeInPlace("one()", to: dist.appending(code)) }
        let watcher = makeWatcher()
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([a.path], names: [code]) { reports.record($0, $1) }
        try writeInPlace("two()", to: b.appending(code))

        watcher.watch([a.path, b.path], names: [code]) { reports.record($0, $1) }
        try writeInPlace("two()", to: a.appending(code))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        watcher.hint()
        await settle(watcher)
        expectEqual(reports.all, [Report(folder: a.path, name: code)])

        try writeInPlace("three()", to: b.appending(code))
        #expect(await waitUntil(within: limit) { reports.all.contains { $0.folder == b.path } })
    }

    // MARK: What a build does to the folder, with kqueue alone

    // The SDK's writer (publish.ts) publishing a build that changes the code and the manifest but
    // not the sample data: the in-progress marker, the staged files, each changed file renamed over
    // its name, the record renamed last, then the marker and the staging folder removed. Every name
    // the build changed is reported, and the one it left alone never is.
    @Test func aPublicationReportsTheNamesItChanged() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        for name in [code, manifest, sample, record] {
            try writeInPlace("\(name) 1", to: dist.appending(name))
        }
        let watcher = makeWatcher(.kqueue)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        let staging = dist.appending(".staging")
        try writeInPlace("", to: dist.appending(".bifrost-publishing"))
        try makeFolder(staging)
        for name in [code, manifest, record] {
            try writeInPlace("\(name) 2", to: "\(staging)/\(name)")
        }
        for name in [code, manifest, record] {
            expectEqual(rename("\(staging)/\(name)", dist.appending(name)), 0)
        }
        try FileManager.default.removeItem(atPath: dist.appending(".bifrost-publishing"))
        try FileManager.default.removeItem(atPath: staging)

        #expect(await waitUntil(within: limit) { reports.count(record) > 0 })
        watcher.hint()
        await settle(watcher)
        expectEqual(Set(reports.names), [manifest, record, code])
    }

    // Today's bifrost-module build removes the output folder, makes it again and writes each file
    // in place. The parent's watch sees the folder go and come back, and the look arms the new
    // folder and its files before its snapshot, so the new files and later writes to them are all
    // seen. Making a file and writing it are two steps a look can fall between, so each step
    // waits for kqueue's looks to settle and then checks that a look of its own finds nothing new.
    @Test func aFolderRemovedAndMadeAgainIsFollowed() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        for name in [code, manifest] { try writeInPlace("\(name) 1", to: dist.appending(name)) }
        let watcher = makeWatcher(.kqueue)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }
        // Waits for kqueue to bring a report of each name, lets its looks settle, then shows that
        // a look of the test's own finds nothing kqueue's didn't.
        let seen = { (names: [String]) async in
            let before = names.map { reports.count($0) }
            #expect(
                await waitUntil(within: limit) {
                    zip(names, before).allSatisfy { reports.count($0) > $1 }
                })
            try? await Task.sleep(for: .milliseconds(200))
            await settle(watcher)
            let counted = reports.all.count
            watcher.hint()
            await settle(watcher)
            expectEqual(reports.all.count, counted, "a look found what kqueue didn't")
        }

        try FileManager.default.removeItem(atPath: dist.path)
        await seen([code, manifest])
        try makeFolder(dist.path)
        for name in [code, manifest] { try writeInPlace("\(name) 2", to: dist.appending(name)) }
        await seen([code, manifest])
        try writeInPlace("{}", to: dist.appending(sample))
        await seen([sample])
        let codeReports = reports.count(code)
        try writeInPlace("\(code) 3", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { reports.count(code) == codeReports + 1 })
        #expect(reports.all.allSatisfy { $0.folder == dist.path })
    }

    // A new file, which the writer stages and renames in, as it does.
    @Test func aNewSampleFileIsReported() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let watcher = makeWatcher(.kqueue)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        try safeSave("{}", to: dist.appending(sample))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        watcher.hint()
        await settle(watcher)
        expectEqual(Set(reports.names), [sample])
        #expect(reports.all.allSatisfy { $0.folder == dist.path })
    }

    // A safe save gives the name a new inode, and the watch moves to it, so a later write in place
    // to the new file is seen too.
    @Test func aSafeSaveIsReported() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let watcher = makeWatcher(.kqueue)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        try safeSave("two()", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { reports.count(code) > 0 })
        // The rename is over, so after one more look the next report can only be the write's.
        watcher.hint()
        await settle(watcher)
        let renames = reports.count(code)
        try writeInPlace("three()", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { reports.count(code) > renames })
        watcher.hint()
        await settle(watcher)
        expectEqual(reports.count(code), renames + 1)
        expectEqual(Set(reports.names), [code])
    }

    // A write in place changes no entry of the folder, so only the file's own watch sees it.
    @Test func anInPlaceWriteIsReported() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let watcher = makeWatcher(.kqueue)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        try writeInPlace("two()", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { reports.count(code) == 1 })
        try writeInPlace("three(3)", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { reports.count(code) == 2 })
        await settle(watcher)
        expectEqual(reports.names, [code, code])
    }

    // One write that every source tells of, kqueue at once, then the poll, an FSEvents event and
    // more hints, is reported once.
    @Test func theSameWriteSeenTwiceIsReportedOnce() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let poll = FolderPoll(interval: .milliseconds(100))
        let watcher = makeWatcher(poll: poll)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        try writeInPlace("two()", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        let ticks = poll.ticks
        watcher.receive([dist.realPath + "/" + code], flags: [0])
        watcher.hint()
        watcher.hint()
        #expect(await waitUntil(within: limit) { poll.ticks >= ticks + 3 })
        await settle(watcher)
        expectEqual(reports.all, [Report(folder: dist.path, name: code)])
    }

    // A write while a look runs, after its snapshot, fires the file's watch, which can't run until
    // the look ends, so it starts exactly one more look, and that look finds the write.
    @Test func aChangeDuringALookGivesExactlyOneMore() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        let path = dist.appending(code)
        try writeInPlace("one()", to: path)
        let ran = Shared(false)
        let watcher = makeWatcher(.kqueue) {
            guard !ran.swap(true) else { return }
            try? writeInPlace("two()", to: path)
        }
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        watcher.hint()
        #expect(await waitUntil(within: limit) { reports.count(code) == 1 })
        // A look that would wrongly come after the second one would come straight away.
        try await Task.sleep(for: .milliseconds(300))
        await settle(watcher)
        expectEqual(watcher.counts.looks, 2)
        expectEqual(reports.names, [code])
    }

    // However many hints come while a look runs, they start one more look between them.
    @Test func hintsDuringALookStartExactlyOneMore() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        let path = dist.appending(code)
        try writeInPlace("one()", to: path)
        let ran = Shared(false)
        let hinter = Shared<FolderWatcher?>(nil)
        let watcher = makeWatcher([]) {
            guard !ran.swap(true) else { return }
            try? writeInPlace("two()", to: path)
            for _ in 0..<5 { hinter.value?.hint() }
        }
        hinter.value = watcher
        defer {
            watcher.stop()
            hinter.value = nil
        }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        watcher.hint()
        #expect(await waitUntil(within: limit) { reports.count(code) == 1 })
        try await Task.sleep(for: .milliseconds(300))
        await settle(watcher)
        expectEqual(watcher.counts.looks, 2)
        expectEqual(reports.names, [code])
    }

    // A change kqueue and FSEvents never tell of, as when both miss one, is found by the first
    // tick of the one-second poll after it.
    @Test func aChangeHeldBackFromKqueueAndFSEventsIsFoundByThePoll() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let poll = FolderPoll(interval: .seconds(1))
        let watcher = makeWatcher(.poll, poll: poll)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }

        let looks = watcher.counts.looks
        try writeInPlace("two()", to: dist.appending(code))
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        expectEqual(reports.all, [Report(folder: dist.path, name: code)])
        // The look running as the write came may have missed it; the next one can't have.
        #expect(watcher.counts.lastFinding <= looks + 1)
    }

    // A rescan or dropped-events notice says FSEvents may have lost events anywhere, so every
    // folder gets a look, while an ordinary event only hints the folder it's in.
    @Test(arguments: [
        kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped,
        kFSEventStreamEventFlagKernelDropped,
    ])
    func aRescanNoticeLooksAtEveryFolder(_ flag: Int) async throws {
        let (a, b) = (try Dist(), try Dist())
        defer {
            a.remove()
            b.remove()
        }
        for dist in [a, b] { try writeInPlace("one()", to: dist.appending(code)) }
        let watcher = makeWatcher([])
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([a.path, b.path], names: watched) { reports.record($0, $1) }

        for dist in [a, b] { try writeInPlace("two()", to: dist.appending(code)) }
        watcher.receive([a.realPath + "/other.js"], flags: [0])
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        await settle(watcher)
        expectEqual(reports.all, [Report(folder: a.path, name: code)])

        watcher.receive([a.realPath], flags: [FSEventStreamEventFlags(flag)])
        #expect(await waitUntil(within: limit) { reports.all.count == 2 })
        await settle(watcher)
        expectEqual(reports.all.last, Report(folder: b.path, name: code))
    }

    // A watched folder's path changing under the stream, or the event ids wrapping, gets a new
    // stream from now and a look at every folder.
    @Test(arguments: [
        kFSEventStreamEventFlagRootChanged, kFSEventStreamEventFlagEventIdsWrapped,
    ])
    func aRootChangeStartsANewStream(_ flag: Int) async throws {
        let dist = try Dist()
        defer { dist.remove() }
        try writeInPlace("one()", to: dist.appending(code))
        let watcher = makeWatcher(.fsEvents)
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([dist.path], names: watched) { reports.record($0, $1) }
        expectEqual(watcher.counts.streams, 1)

        try writeInPlace("two()", to: dist.appending(code))
        watcher.receive([dist.realPath], flags: [FSEventStreamEventFlags(flag)])
        #expect(await waitUntil(within: limit) { watcher.counts.streams == 2 })
        #expect(await waitUntil(within: limit) { !reports.all.isEmpty })
        expectEqual(reports.all.first, Report(folder: dist.path, name: code))
    }

    // A folder made again is armed before its snapshot, so a file made in it straight after the
    // snapshot fires the new folder's watch and the next look finds it. Were the snapshot taken
    // first, the file would come before the folder's watch and kqueue would never tell of it.
    @Test func aFolderMadeAgainIsArmedBeforeItsSnapshot() async throws {
        let dist = try Dist()
        defer { dist.remove() }
        let (folder, path) = (dist.path, dist.appending(code))
        try writeInPlace("one()", to: path)
        let ready = Shared(false)
        let watcher = makeWatcher(.kqueue) {
            // Once, in the first look that sees the folder back.
            guard fileExists(folder), ready.swap(false) else { return }
            try? writeInPlace("two()", to: path)
        }
        defer { watcher.stop() }
        let reports = Reports()
        watcher.watch([folder], names: watched) { reports.record($0, $1) }

        try FileManager.default.removeItem(atPath: folder)
        #expect(await waitUntil(within: limit) { reports.count(code) == 1 })
        watcher.drain()
        ready.value = true
        try makeFolder(folder)
        #expect(await waitUntil(within: limit) { reports.count(code) == 2 })
        #expect(!ready.value, "the look that saw the folder back made the file")
    }

    // A watched folder that's a link, pointed at another folder: the look that sees the change
    // gets a stream over the new real path, so FSEvents never goes on watching the old one.
    @Test func aFolderWhoseRealPathChangesGetsANewStream() async throws {
        let root = try TemporaryFolder()
        defer { root.remove() }
        for name in ["one", "two"] { try makeFolder(root.appending(name)) }
        let link = root.appending("dist")
        expectEqual(symlink(root.appending("one"), link), 0)
        let watcher = makeWatcher(.fsEvents)
        defer { watcher.stop() }
        watcher.watch([link], names: watched) { _, _ in }
        expectEqual(watcher.counts.roots, [root.realPath + "/one"])

        expectEqual(unlink(link), 0)
        expectEqual(symlink(root.appending("two"), link), 0)
        watcher.hint()
        watcher.drain()
        expectEqual(watcher.counts.roots, [root.realPath + "/two"])
        #expect(watcher.counts.streams >= 2)
    }

    // A FIFO where a watched folder or its parent should be. Opening one for events would wait for
    // a writer for ever on the poll's queue, and then every look, watch and stop would wait behind
    // it, so the watch has to pass over it. The poll's ticks run on that queue, so ticks going on
    // show it isn't stuck, which the test checks before anything that would wait on the queue.
    @Test func aFIFOInAWatchedPlaceHoldsNothingUp() async throws {
        let (a, b) = (try Dist(), try TemporaryFolder())
        defer {
            a.remove()
            b.remove()
        }
        try writeInPlace("one()", to: a.appending(code))
        let inner = b.appending("module")
        try makeFolder(inner)
        try makeFolder(inner + "/dist")
        let poll = FolderPoll(interval: .milliseconds(100))
        let watcher = makeWatcher([.kqueue, .poll], poll: poll)
        let reports = Reports()
        watcher.watch([a.path, inner + "/dist"], names: watched) { reports.record($0, $1) }

        // The first folder becomes a FIFO, and so does the second one's parent.
        try FileManager.default.removeItem(atPath: a.path)
        expectEqual(mkfifo(a.path, 0o600), 0)
        try FileManager.default.removeItem(atPath: inner)
        expectEqual(mkfifo(inner, 0o600), 0)
        watcher.hint()
        let ticks = poll.ticks
        guard await waitUntil(within: .seconds(10), { poll.ticks >= ticks + 5 }) else {
            // The queue is stuck, so stopping the watcher, here or as it goes, would hang the run.
            stuckWatchers.withLock { $0.append(watcher) }
            return
        }
        watcher.drain()
        #expect(await waitUntil(within: limit) { reports.count(code) == 1 })

        // A folder in the FIFO's place again is watched as before.
        try FileManager.default.removeItem(atPath: a.path)
        try makeFolder(a.path)
        try writeInPlace("two()", to: a.appending(code))
        // Making the file and writing it are two steps a look can fall between.
        #expect(await waitUntil(within: limit) { reports.count(code) >= 2 })
        watcher.watch([a.path, inner + "/dist", inner + "/other"], names: watched) {
            reports.record($0, $1)
        }
        watcher.stop()
        #expect(!poll.isRunning)
    }

    // MARK: Polling

    @Test func pollingRunsOnlyWhileSomethingIsWatched() throws {
        let dist = try Dist()
        defer { dist.remove() }
        let poll = FolderPoll()
        let watcher = makeWatcher(poll: poll)
        defer { watcher.stop() }
        #expect(!poll.isRunning)

        watcher.watch([dist.path], names: watched) { _, _ in }
        #expect(poll.isRunning)
        watcher.watch([], names: watched) { _, _ in }
        #expect(!poll.isRunning)
        watcher.watch([dist.path], names: []) { _, _ in }
        #expect(!poll.isRunning)
        watcher.watch([dist.path], names: watched) { _, _ in }
        #expect(poll.isRunning)
        watcher.stop()
        #expect(!poll.isRunning)

        // A watcher that doesn't poll never starts the timer.
        let quiet = makeWatcher([.kqueue, .fsEvents], poll: poll)
        defer { quiet.stop() }
        quiet.watch([dist.path], names: watched) { _, _ in }
        #expect(!poll.isRunning)
    }

    // Every watcher on a poll shares its one timer, each tick looks at every watcher's folders, and
    // the timer stops once the last one stops watching.
    @Test func oneTimerServesEveryWatcher() async throws {
        let (a, b) = (try Dist(), try Dist())
        defer {
            a.remove()
            b.remove()
        }
        let poll = FolderPoll(interval: .milliseconds(100))
        let (first, second) = (makeWatcher(.poll, poll: poll), makeWatcher(.poll, poll: poll))
        defer {
            first.stop()
            second.stop()
        }
        first.watch([a.path], names: watched) { _, _ in }
        second.watch([b.path], names: watched) { _, _ in }
        let ticks = poll.ticks
        #expect(await waitUntil(within: limit) { poll.ticks >= ticks + 3 })
        first.drain()
        // Each tick gave each watcher one look, give or take the tick running now.
        let looks = [first.counts.looks, second.counts.looks]
        #expect(looks.allSatisfy { abs($0 - poll.ticks) <= 1 }, "\(looks), \(poll.ticks) ticks")

        first.stop()
        #expect(poll.isRunning)
        second.stop()
        #expect(!poll.isRunning)
    }
}
