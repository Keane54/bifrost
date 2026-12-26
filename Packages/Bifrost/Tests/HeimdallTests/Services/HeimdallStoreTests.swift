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
        expectEqual(store.record("ideas"), ModuleRecord())
        let ideas = ModuleRecord(
            grants: grants([.notify, .jobs], removed: [.readSessions]),
            suggests: JobSuggestion(model: .opus, dailyCap: 200), model: .haiku, dailyCap: 20,
            jobDay: "2026-12-01", jobsToday: 3)
        store.update("ideas") { $0 = ideas }
        store.update("notes") { $0.grants.allowed = [.discuss] }
        await ended(store.addDiscussSession("session-1"))
        expectEqual(store.record("ideas"), ideas)
        let file = HeimdallStore.file(in: support.url)
        expectEqual(file.path(percentEncoded: false), support.appending("Modules/heimdall.json"))
        try expectEqual(mode(support.appending("Modules")), 0o700)
        try expectEqual(mode(file.path(percentEncoded: false)), 0o600)
        let object = try readObject(file)
        expectEqual(object?["version"] as? Int, 1)
        expectEqual(object?["discussSessions"] as? [String], ["session-1"])
        let notes = (object?["modules"] as? [String: Any])?["notes"] as? [String: Any]
        expectEqual((notes?["settings"] as? [String: Any])?.isEmpty, true)
        let settings = (object?["modules"] as? [String: Any])?["ideas"] as? [String: Any]
        let jobs = (settings?["settings"] as? [String: Any])?["llm-jobs"] as? [String: Any]
        #expect(jobs?["model"] as? String == "haiku" && jobs?["dailyCap"] as? Int == 20)
        #expect(notes?["jobDay"] is NSNull)
        expectEqual(notes?["jobsToday"] as? Int, 0)
        let reopened = await openStore(support)
        expectEqual(reopened.records, store.records)
        expectEqual(reopened.records.count, 2)
        expectEqual(reopened.discussSessions, ["session-1"])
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
        try expectEqual(Data(contentsOf: copy), Data(text.utf8))
        await expectEqual(openStore(support).record("ideas").jobsToday, 1)
    }

    // Only grants that can't be read cost the user their answers. Any other field this build can't
    // use takes the strict end: a cap over the range is the top of it and one under it or of the
    // wrong type the bottom, a count or its day that can't be read is a cap that's reached, and
    // channels or hosts that can't be read are none. The record goes back as it came until
    // something in it changes, apart from a count that can't be read, which goes out as the cap
    // reached today. It's the same for a setting under its permission and for one that a Bifrost
    // Dev build wrote loose on the record.
    @Test(arguments: [true, false])
    func aFieldThatCantBeReadTakesTheStrictEnd(loose: Bool) async throws {
        let field = { (permission: ModulePermission, text: String) in
            loose ? text : "\"settings\":{\"\(permission.rawValue)\":{\(text)}}"
        }
        let range = CallLimits.standard.dailyCapRange
        let (top, bottom) = (range.upperBound, range.lowerBound)
        let caps: [(String, Int)] = [
            ("800", top), ("1e30", top), ("0", bottom), ("-3", bottom), ("2.5", bottom),
            (#""200""#, bottom), ("{}", bottom),
        ]
        let full = { (record: ModuleRecord) in
            record.usedToday(JobsService.today()) == JobsInAll.most
        }
        var cases: [(String, (ModuleRecord) -> Bool)] = []
        for (cap, read) in caps {
            cases.append((field(.jobs, #""dailyCap":\#(cap)"#), { $0.dailyCap == read }))
            cases.append(
                (
                    field(.jobs, #""suggests":{"dailyCap":\#(cap),"model":"opus"}"#),
                    { $0.suggests == JobSuggestion(model: .opus, dailyCap: read) }
                ))
        }
        cases += [
            (field(.jobs, #""suggests":5"#), { $0.suggests == JobSuggestion(dailyCap: bottom) }),
            (
                field(.jobs, #""suggests":{"dailyCap":5,"model":7}"#),
                { $0.suggests == JobSuggestion(dailyCap: 5) }
            ),
            (field(.jobs, #""model":7"#), { $0.model == nil }),
            (#""jobDay":"2026-12-01","jobsToday":-1"#, full), (#""jobsToday":"3""#, full),
            (#""jobsToday":1e30"#, full), (#""jobDay":7,"jobsToday":3"#, full),
            (#""jobDay":"yesterday","jobsToday":3"#, full),
            (field(.slackRead, #""workspaces":"C0123ABCD""#), { !$0.keepsChannels }),
            (
                field(.slackRead, #""workspaces":{"T0EXAMPLE1":["C0123ABCD",7]}"#),
                { !$0.keepsChannels }
            ),
            (field(.slackRead, #""channels":["C0123ABCD"]"#), { !$0.keepsChannels }),
            (field(.openLinks, #""hosts":"example.com""#), { $0.hosts == [] }),
            (field(.openLinks, #""hosts":{"example.com":true}"#), { $0.hosts == [] }),
        ]
        let grants = #""grants":{"allowed":["llm-jobs","notify","slack-read","open-links"],"#
            + #""removed":["discuss"]}"#
        let records = Dictionary(
            uniqueKeysWithValues: cases.enumerated().map { index, each in
                ("case-\(index)", "{\(grants),\(each.0)}")
            })
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try StoreText.writeGrants(records, in: folder.url)
        let store = await openStore(folder)
        for (index, (text, reads)) in cases.enumerated() {
            let record = store.record("case-\(index)")
            expectEqual(record.grants.allowed, [.jobs, .notify, .slackRead, .openLinks], "\(text)")
            expectEqual(record.grants.removed, [.discuss], "\(text)")
            #expect(reads(record), "\(text): \(record)")
        }
        await ended(store.addDiscussSession("session"))
        for (index, (text, _)) in cases.enumerated() {
            let id = "case-\(index)"
            var expected = try StoreText.json(try #require(records[id]))
            if text.contains("jobsToday") {
                expected = expected.setting(["jobDay"], to: .string(JobsService.today()))
                    .setting(["jobsToday"], to: .int(JobsInAll.most))
            }
            try expectEqual(StoreText.record(id, in: folder.url), expected, "\(text)")
        }
        await ended(store.update("case-0") { $0.grants.set(.notify, on: false) })
        let saved = try StoreText.record("case-0", in: folder.url)
        let jobs = saved?.object?["settings"]?.object?["llm-jobs"]
        expectEqual(jobs?.object?["dailyCap"], .int(top))
    }

    // A count that can't be read holds the jobs back for the day it's found and no longer, so the
    // open writes it down as the cap reached that day, with nothing else having to change first.
    // The rest of the record goes back as it came, and a launch later that day still has none.
    @Test func aCountThatCantBeReadOnlyHoldsForTheDay() async throws {
        let today = JobsService.today()
        let bad = [
            #""jobDay":"\#(today)","jobsToday":-1"#, #""jobDay":"yesterday","jobsToday":3"#,
            #""jobDay":"2026-12-01","jobsToday":"3""#, #""jobDay":7"#,
        ]
        for count in bad {
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            let grants = #""grants":{"allowed":["llm-jobs"],"removed":[]}"#
            let text = "{\(grants),\"dailyCap\":800,\"later\":[1],\(count)}"
            let fine = #"{"grants":{"allowed":[],"removed":[]},"dailyCap":800,"jobsToday":2}"#
            try StoreText.writeGrants(["demo": text, "fine": fine], in: folder.url)
            let store = await openStore(folder)
            expectEqual(store.record("demo").usedToday(today), JobsInAll.most, "\(count)")
            await store.retryNow()
            let written = try StoreText.json(text)
                .setting(["jobDay"], to: .string(today))
                .setting(["jobsToday"], to: .int(JobsInAll.most))
            try expectEqual(StoreText.record("demo", in: folder.url), written, "\(count)")
            try expectEqual(StoreText.record("fine", in: folder.url), StoreText.json(fine))
            let next = await openStore(folder).record("demo")
            expectEqual(next.usedToday(today), JobsInAll.most, "\(count)")
            #expect(next.usedToday("2999-01-01") == 0 && next.grants.allowed == [.jobs])
        }
    }

    // A record of the wrong shape, with grants it can't read or under an id Load wouldn't take goes
    // on its own, as does a session id that isn't text, so the next save doesn't lose the
    // others. A model or a permission from a later version isn't bad: it reads as nil, or gives
    // nothing.
    @Test func aBadEntryGoesAlone() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let good = #"{"grants":{"allowed":["notify"],"removed":[]},"jobsToday":2}"#
        let later = #"{"grants":{"allowed":["notify","llm-jobs","later-thing"]},"#
            + #""model":"later-model","suggests":{"dailyCap":5,"model":"later-model"}}"#
        let modules = #""../up":\#(good),"Ideas":\#(good),"bad":{"grants":[]},"#
            + #""good":\#(good),"later":\#(later),"worse":5"#
        let text = #"{"discussSessions":["s1",7,"s2"],"modules":{\#(modules)},"version":1}"#
        let file = try writeStore(support, text)
        try StoreText.stamp(["good", "later"], in: support.url)
        let log = Recorder<StoreEvent>()
        let store = await openStore(support, log: log)
        expectEqual(store.records.keys.sorted(), ["good", "later"])
        expectEqual(store.record("good"), ModuleRecord(grants: grants([.notify]), jobsToday: 2))
        let read = store.record("later")
        #expect(read.grants.allowed == [.notify, .jobs] && read.grants.removed.isEmpty)
        #expect(read.model == nil && read.suggests == JobSuggestion(dailyCap: 5))
        expectEqual(store.discussSessions, ["s1", "s2"])
        let dropped = [
            "modules...?up", "modules.?deas", "modules.bad", "modules.worse", "discussSessions[1]",
        ]
        expectEqual(log.values, [.defaulted(file: file.path(percentEncoded: false), keys: dropped)])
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
        try expectEqual(Data(contentsOf: URL(filePath: backup)), Data(text.utf8))
        let object = try readObject(file)
        expectEqual(object?["version"] as? Int, 1)
        expectEqual(object?["extra"] as? Bool, true)
        await expectEqual(openStore(support).records.keys.sorted(), ["maps", "notes"])
    }

    @Test func forgetDropsTheRecord() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        store.update("ideas") { $0.grants.allowed = [.notify] }
        store.update("notes") { $0.dailyCap = 5 }
        await ended(store.forget("ideas"))
        expectEqual(store.records.keys.sorted(), ["notes"])
        expectEqual(store.record("ideas"), ModuleRecord())
        await expectEqual(openStore(support).records.keys.sorted(), ["notes"])
    }

    // Each start records two ids, so 1,000 ids keep the newest 500 starts.
    @Test func discussSessionsKeepTheNewest1000() async throws {
        expectEqual(HeimdallStore.sessionsKept, 1_000)
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        var last: Task<Void, Never>?
        for index in 0...1_000 { last = store.addDiscussSession("s\(index)") }
        await ended(last)
        let kept = (1...1_000).map { "s\($0)" }
        expectEqual(store.discussSessions, kept)
        await expectEqual(openStore(support).discussSessions, kept)
    }

    @Test func aNewDayStartsTheCountAgain() {
        var record = ModuleRecord(jobDay: "2026-12-01", jobsToday: 7)
        expectEqual(record.usedToday("2026-12-01"), 7)
        expectEqual(record.usedToday("2026-12-02"), 0)
        expectEqual(ModuleRecord().usedToday("2026-12-01"), 0)
        record.countJob(on: "2026-12-02")
        expectEqual(record.jobDay, "2026-12-02")
        expectEqual(record.usedToday("2026-12-02"), 1)
    }

    // A flight west after midnight takes the date back a day, and the jobs counted already still
    // count, then and once their own day comes round again. Two days back is another day.
    @Test func theDayBeforeGoesOnWithTheCount() async throws {
        var record = ModuleRecord(jobDay: "2026-03-01", jobsToday: 7)
        expectEqual(record.usedToday("2026-02-28"), 7)
        expectEqual(record.usedToday("2026-02-27"), 0)
        record.countJob(on: "2026-02-28")
        expectEqual(record.jobDay, "2026-03-01")
        expectEqual(record.usedToday("2026-03-01"), 8)

        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        store.countJobInAll(on: "2026-03-01")
        await ended(store.countJobInAll(on: "2026-02-28"))
        expectEqual(store.jobsInAll, JobsInAll(day: "2026-03-01", count: 2))
        expectEqual(store.usedInAll(on: "2026-02-28"), 2)
    }

    // The cap for all modules and the day's count of every module's jobs go out as null until
    // they're set, sit beside the records, so forgetting a module leaves them, and come back as
    // they were. nil puts the standard cap back.
    @Test func theCapInAllAndItsCountRoundTrip() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        #expect(store.dailyCapInAll == nil && store.jobsInAll == nil)
        await ended(store.update("ideas") { $0.jobsToday = 1 })
        let file = HeimdallStore.file(in: support.url)
        var object = try readObject(file)
        #expect(object?["dailyCapInAll"] is NSNull)
        #expect(object?["jobsInAll"] is NSNull)

        store.setDailyCapInAll(1_000)
        store.countJobInAll(on: "2026-12-01")
        await ended(store.countJobInAll(on: "2026-12-01"))
        object = try readObject(file)
        expectEqual(object?["dailyCapInAll"] as? Int, 1_000)
        let counted = object?["jobsInAll"] as? [String: Any]
        expectEqual(counted?["day"] as? String, "2026-12-01")
        expectEqual(counted?["count"] as? Int, 2)
        await ended(store.forget("ideas"))
        let reopened = await openStore(support)
        #expect(reopened.records.isEmpty)
        expectEqual(reopened.dailyCapInAll, 1_000)
        expectEqual(reopened.jobsInAll, JobsInAll(day: "2026-12-01", count: 2))

        await ended(reopened.setDailyCapInAll(nil))
        #expect(try readObject(file)?["dailyCapInAll"] is NSNull)
        let third = await openStore(support)
        #expect(third.dailyCapInAll == nil)
        expectEqual(third.usedInAll(on: "2026-12-01"), 2)
    }

    // The count is for the day it names, so the first job of a new day starts it again from one.
    @Test func theCountInAllStartsAgainOnANewDay() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        let store = await openStore(support)
        expectEqual(store.usedInAll(on: "2026-12-01"), 0)
        store.countJobInAll(on: "2026-12-01")
        store.countJobInAll(on: "2026-12-01")
        expectEqual(store.usedInAll(on: "2026-12-01"), 2)
        expectEqual(store.usedInAll(on: "2026-12-02"), 0)
        await ended(store.countJobInAll(on: "2026-12-02"))
        expectEqual(store.jobsInAll, JobsInAll(day: "2026-12-02", count: 1))
        expectEqual(store.usedInAll(on: "2026-12-03"), 0)
        await expectEqual(openStore(support).usedInAll(on: "2026-12-02"), 1)
    }

    // A cap Settings wouldn't take, or a count that isn't a day with a whole number from 0 to a
    // million, goes on its own and is logged, so the records stay, the file reads as the standard
    // cap and the count as the cap reached today, and a hand-edited count can't overflow later.
    // The ends of the range and the counts at either end are taken.
    @Test func aBadCapOrCountInAllGoesAlone() async throws {
        let bad = [
            ("0", #"{"count":-1,"day":"2026-12-01"}"#), ("1001", #"{"count":3}"#),
            (#""200""#, "5"), ("2.5", #"{"count":"3","day":"2026-12-01"}"#),
            ("-5", #"{"count":1000001,"day":"2026-12-01"}"#),
            ("2000", #"{"count":\#(Int.max),"day":"2026-12-01"}"#),
        ]
        for (cap, count) in bad {
            let support = try TemporaryFolder()
            defer { support.remove() }
            let records = #""modules":{"good":{"jobsToday":2}},"version":1"#
            let text = #"{"dailyCapInAll":\#(cap),"jobsInAll":\#(count),\#(records)}"#
            let file = try writeStore(support, text)
            let log = Recorder<StoreEvent>()
            let store = await openStore(support, log: log)
            #expect(store.dailyCapInAll == nil, "\(cap) \(count)")
            let full = JobsInAll(day: JobsService.today(), count: JobsInAll.most)
            expectEqual(store.jobsInAll, full, "\(cap) \(count)")
            expectEqual(store.records, ["good": ModuleRecord(jobsToday: 2)])
            let path = file.path(percentEncoded: false)
            await store.retryNow()
            expectEqual(log.values, [.defaulted(file: path, keys: ["dailyCapInAll", "jobsInAll"])])
        }
        for (cap, count) in [(1, 0), (1_000, 7), (200, 1_000_000)] {
            let support = try TemporaryFolder()
            defer { support.remove() }
            let counted = #"{"count":\#(count),"day":"2026-12-01"}"#
            try writeStore(
                support, #"{"dailyCapInAll":\#(cap),"jobsInAll":\#(counted),"version":1}"#)
            let store = await openStore(support)
            expectEqual(store.dailyCapInAll, cap)
            expectEqual(store.jobsInAll, JobsInAll(day: "2026-12-01", count: count))
        }
    }

    // A count for all modules that can't be read, one out of range or with a day that isn't a
    // yyyy-MM-dd date, reads as the cap reached today rather than as no jobs, so a bad file holds
    // every module's jobs back for the day instead of starting the count again. The open writes
    // that down, so the next launch reads the same that day and nothing used the day after.
    @Test func aCountInAllThatCantBeReadIsTheCapReachedToday() async throws {
        let today = JobsService.today()
        let bad = [
            #"{"count":-1,"day":"\#(today)"}"#, #"{"count":1000001,"day":"\#(today)"}"#,
            #"{"count":-1,"day":"2000-01-01"}"#, #"{"count":3,"day":"yesterday"}"#,
            #"{"count":3,"day":"2026-12-1"}"#, #"{"count":3,"day":"2026-13-01"}"#,
            #"{"count":3,"day":"2026-12-00"}"#, #"{"count":3,"day":""}"#, #"{"count":3}"#, "5",
            #"{"count":"3","day":"\#(today)"}"#,
        ]
        let most = CallLimits.standard.dailyCapInAllRange.upperBound
        for counted in bad {
            let support = try TemporaryFolder()
            defer { support.remove() }
            try writeStore(support, #"{"jobsInAll":\#(counted),"version":1}"#)
            let store = await openStore(support)
            #expect(store.usedInAll(on: today) > most, "\(counted)")
            await store.retryNow()
            let written = try StoreText.read(StoreText.grants, in: support.url)
            expectEqual(
                written.object?["jobsInAll"],
                ["count": .int(JobsInAll.most), "day": .string(today)], "\(counted)")
            let next = await openStore(support)
            #expect(next.usedInAll(on: today) > most, "\(counted)")
            await next.retryNow()
        }
    }

    // A file from before the cap for all modules has neither key, which isn't bad: it reads as
    // the standard cap with no jobs counted, logs nothing and keeps its records.
    @Test func anOldFileHasNoCapOrCountInAll() async throws {
        let support = try TemporaryFolder()
        defer { support.remove() }
        try writeStore(support, #"{"modules":{"good":{"jobsToday":2}},"version":1}"#)
        let log = Recorder<StoreEvent>()
        let store = await openStore(support, log: log)
        #expect(store.dailyCapInAll == nil && store.jobsInAll == nil)
        expectEqual(store.records, ["good": ModuleRecord(jobsToday: 2)])
        #expect(log.values.isEmpty)
    }
}
