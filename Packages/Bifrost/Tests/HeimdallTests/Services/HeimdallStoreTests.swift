import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The store of <support>/Modules/heimdall.json. Each test's support folder is its own temporary
// folder.

@MainActor
private func openStore(
    _ support: TemporaryFolder, log: Recorder<StoreEvent> = .init()
) async -> HeimdallStore {
    await HeimdallStore.open(folder: support.url, log: log)
}

// Writes the store's file by hand and gives its URL.
@discardableResult
private func writeStore(_ support: TemporaryFolder, _ text: String) throws -> URL {
    let file = HeimdallStore.file(in: support.url)
    try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    return file
}

private func readObject(_ file: URL) throws -> [String: Any]? {
    try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
}

private func mode(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
}

private func grants(_ allowed: Set<ModulePermission>, removed: Set<ModulePermission> = [])
    -> ModuleGrants
{
    var grants = ModuleGrants()
    grants.allowed = allowed
    grants.removed = removed
    return grants
}

@MainActor
@Suite("Heimdall store", .testTimeLimit)
struct HeimdallStoreTests {
    // A record with no choices writes null for each, and every field comes back as it was.
    @Test func theStoreRoundTrips() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        #expect(store.records.isEmpty)
        #expect(store.record("ideas") == ModuleRecord())
        let ideas = ModuleRecord(
            grants: grants([.notify, .jobs], removed: [.readSessions]),
            suggests: JobSuggestion(model: .opus, dailyCap: 200), model: .haiku, dailyCap: 20,
            jobDay: "2026-12-01", jobsToday: 3)
        store.update("ideas") { $0 = ideas }
        store.update("notes") { $0.grants.allowed = [.discuss] }
        await ended(store.addDiscussSession("session-1"))
        #expect(store.record("ideas") == ideas)
        let file = HeimdallStore.file(in: support.url)
        #expect(file.path(percentEncoded: false) == support.appending("Modules/heimdall.json"))
        #expect(try mode(support.appending("Modules")) == 0o700)
        #expect(try mode(file.path(percentEncoded: false)) == 0o600)
        let object = try readObject(file)
        #expect(object?["version"] as? Int == 1)
        #expect(object?["discussSessions"] as? [String] == ["session-1"])
        let notes = (object?["modules"] as? [String: Any])?["notes"] as? [String: Any]
        #expect(notes?["suggests"] is NSNull)
        #expect(notes?["model"] is NSNull)
        #expect(notes?["dailyCap"] is NSNull)
        #expect(notes?["jobDay"] is NSNull)
        #expect(notes?["jobsToday"] as? Int == 0)
        let reopened = await openStore(support)
        #expect(reopened.records == store.records)
        #expect(reopened.records.count == 2)
        #expect(reopened.discussSessions == ["session-1"])
    }

    @Test func aCorruptStoreOpensEmptyAndKeepsACopy() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let text = "{not JSON"
        let file = try writeStore(support, text)
        let store = await openStore(support)
        #expect(store.records.isEmpty)
        #expect(store.discussSessions.isEmpty)
        await ended(store.update("ideas") { $0.jobsToday = 1 })
        let copy = URL(filePath: file.path(percentEncoded: false) + ".unreadable")
        #expect(try Data(contentsOf: copy) == Data(text.utf8))
        #expect(await openStore(support).record("ideas").jobsToday == 1)
    }

    // A record of the wrong shape, with a count below 0 or under an id Load wouldn't take goes
    // on its own, as does a session id that isn't text, so the next save doesn't lose the
    // others. A model or a permission from a later version isn't bad: it reads as nil, or is
    // left out.
    @Test func aBadEntryGoesAlone() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let good = #"{"grants":{"allowed":["notify"],"removed":[]},"jobsToday":2}"#
        let later = #"{"grants":{"allowed":["notify","later-thing"]},"model":"later-model","#
            + #""suggests":{"dailyCap":5,"model":"later-model"}}"#
        let modules = #""../up":\#(good),"Ideas":\#(good),"bad":{"jobsToday":-1},"#
            + #""good":\#(good),"later":\#(later),"worse":5"#
        let text = #"{"discussSessions":["s1",7,"s2"],"modules":{\#(modules)},"version":1}"#
        let file = try writeStore(support, text)
        let log = Recorder<StoreEvent>()
        let store = await openStore(support, log: log)
        #expect(
            store.records == [
                "good": ModuleRecord(grants: grants([.notify]), jobsToday: 2),
                "later": ModuleRecord(
                    grants: grants([.notify]), suggests: JobSuggestion(dailyCap: 5)),
            ])
        #expect(store.discussSessions == ["s1", "s2"])
        let dropped = [
            "modules...?up", "modules.?deas", "modules.bad", "modules.worse", "discussSessions[1]",
        ]
        #expect(log.values == [.defaulted(file: file.path(percentEncoded: false), keys: dropped)])
    }

    // A file of a later version opens empty and is copied once, before the first save over it.
    // Its unknown keys stay in the file.
    @Test func aLaterVersionGetsItsBackup() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let text = #"{"discussSessions":["s1"],"extra":true,"modules":{"ideas":{}},"version":2}"#
        let file = try writeStore(support, text)
        let store = await openStore(support)
        #expect(store.records.isEmpty)
        #expect(store.discussSessions.isEmpty)
        store.update("notes") { $0.jobsToday = 1 }
        await ended(store.update("maps") { $0.jobsToday = 2 })
        let backup = support.appending("Modules/heimdall.v2.backup.json")
        #expect(try Data(contentsOf: URL(filePath: backup)) == Data(text.utf8))
        let object = try readObject(file)
        #expect(object?["version"] as? Int == 1)
        #expect(object?["extra"] as? Bool == true)
        #expect(await openStore(support).records.keys.sorted() == ["maps", "notes"])
    }

    @Test func forgetDropsTheRecord() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        store.update("ideas") { $0.grants.allowed = [.notify] }
        store.update("notes") { $0.dailyCap = 5 }
        await ended(store.forget("ideas"))
        #expect(store.records.keys.sorted() == ["notes"])
        #expect(store.record("ideas") == ModuleRecord())
        #expect(await openStore(support).records.keys.sorted() == ["notes"])
    }

    // Each start records two ids, so 1,000 ids keep the newest 500 starts.
    @Test func discussSessionsKeepTheNewest1000() async throws {
        #expect(HeimdallStore.sessionsKept == 1_000)
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        var last: Task<Void, Never>?
        for index in 0...1_000 { last = store.addDiscussSession("s\(index)") }
        await ended(last)
        let kept = (1...1_000).map { "s\($0)" }
        #expect(store.discussSessions == kept)
        #expect(await openStore(support).discussSessions == kept)
    }

    @Test func aNewDayStartsTheCountAgain() {
        let record = ModuleRecord(jobDay: "2026-12-01", jobsToday: 7)
        #expect(record.usedToday("2026-12-01") == 7)
        #expect(record.usedToday("2026-12-02") == 0)
        #expect(ModuleRecord().usedToday("2026-12-01") == 0)
    }
}
