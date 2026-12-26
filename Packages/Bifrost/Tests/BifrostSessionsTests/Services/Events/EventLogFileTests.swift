import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

// What the Event log keeps on disk (docs/behaviour/panels.md, "On disk"), each test in a folder of
// its own. The token is a fake that the test makes from repeated characters.

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 24 * 3600
private let refresh = LogTask(.github, "Checking GitHub")
private let failure = LogRecord(refresh, fault: .outside, "Bifrost couldn't check GitHub.")

@MainActor
@Suite("event log file")
struct EventLogFileTests {
    private func model(_ folder: TemporaryFolder, _ time: Date = start) async -> EventLogModel {
        let model = EventLogModel(clock: ManualClock(), now: { time })
        await model.open(URL(filePath: folder.path))
        return model
    }

    // What the file has now, read by a log of its own. A log that opens a file with entries saves
    // it again right after, so this waits for that save. Left to itself it can land on top of what
    // the test does to the file next, and put the old entries back.
    private func saved(_ folder: TemporaryFolder) async -> [LogEntry] {
        let reader = await model(folder)
        await reader.saveNow()
        return reader.entries
    }

    private func file(_ folder: TemporaryFolder) -> String {
        folder.path + "/" + EventLogModel.file
    }

    @Test func linesAndRecordsComeBackAndGoOnCounting() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let first = await model(folder)
        first.line("Merged.", from: .github, about: .pr("a/b#1"))
        first.record(failure)
        await first.saveNow()

        let later = await model(folder, start + day)
        expectEqual(later.entries.map(LogView.text), ["Merged.", "Bifrost couldn't check GitHub."])
        expectEqual(later.entries.first?.source, .github)
        expectEqual(later.entries.first?.about, .pr("a/b#1"))
        later.record(failure)
        later.worked(refresh)
        await later.saveNow()

        let last = await model(folder, start + 2 * day)
        let run = LogRun(
            first: start.millisecondsSince1970, count: 2,
            worked: (start + day).millisecondsSince1970)
        expectEqual(last.entries.map(\.run), [nil, run])
        expectEqual(Set(last.entries.map(\.id)).count, 2)
    }

    // What the sessions did and what a module logs can hold anything, so neither gets to the disk.
    @Test func theFileHasNoEventNoLineOfAModuleAndNoToken() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let model = await model(folder)
        let token = "ghp_" + String(repeating: "A", count: 24)
        model.append([HookEvent(.preToolUse, "session-one", at: 1, toolName: "SecretTool")])
        model.line("notes: what somebody wrote", from: .modules)
        model.line("Refused \(token), kept /Users/someone/x.")
        model.record(
            LogRecord(
                LogTask(.github, "Explaining code"), fault: .agent, "No explanation.",
                said: "what the agent printed"))
        await model.saveNow()
        let text = try String(contentsOfFile: file(folder), encoding: .utf8)
        #expect(text.contains("Refused ***, kept ~"))
        #expect(text.contains("No explanation."))
        for part in ["session-one", "SecretTool", "somebody", "AAAA", "someone", "printed"] {
            #expect(!text.contains(part))
        }
        let mode = try FileManager.default.attributesOfItem(atPath: file(folder))[.posixPermissions]
        expectEqual(mode as? Int, 0o600)
    }

    @Test func anEntryGoesAfter14Days() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let first = await model(folder)
        first.line("Old.")
        await first.saveNow()
        let later = await model(folder, start + 13 * day)
        later.line("New.")
        await later.saveNow()
        let last = await model(folder, start + 15 * day)
        expectEqual(last.entries.map(LogView.text), ["New."])
        await last.saveNow()
        #expect(try !String(contentsOfFile: file(folder), encoding: .utf8).contains("Old."))
    }

    @Test func clearEmptiesTheLogAndTheFile() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let model = await model(folder)
        model.append([HookEvent(.stop, "s1", at: 1)])
        model.record(failure)
        await model.saveNow()
        model.clear()
        await model.saveNow()
        #expect(model.entries.isEmpty)
        #expect(try !String(contentsOfFile: file(folder), encoding: .utf8).contains("GitHub"))
        // The next failure is a first one again.
        model.record(failure)
        await model.saveNow()
        await expectEqual(self.model(folder).entries.map { $0.run?.count }, [1])
    }

    // One entry of a newer Bifrost doesn't take the others with it, and a broken file starts anew.
    @Test func anEntryThatMakesNoSenseIsLeftOut() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let at = start.millisecondsSince1970
        let text = """
            {"version": 2, "entries": [{"at": \(at), "line": "One.", "source": "later"},
            {"at": \(at), "line": "Two.", "source": "github"}, 7]}
            """
        try text.write(toFile: file(folder), atomically: true, encoding: .utf8)
        await expectEqual(saved(folder).map(LogView.text), ["Two."])
        try "{".write(toFile: file(folder), atomically: true, encoding: .utf8)
        let broken = await model(folder)
        #expect(broken.entries.isEmpty)
        broken.line("Three.")
        await broken.saveNow()
        await expectEqual(model(folder).entries.map(LogView.text), ["Three."])
    }

    // The first one is on disk at once, as a crash can come right after it, and the rest of a burst
    // goes together.
    @Test func aBurstOfFailuresIsTwoSaves() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let clock = ManualClock()
        let model = EventLogModel(clock: clock, now: { start })
        await model.open(URL(filePath: folder.path))
        model.record(failure)
        await waitUntil { FileManager.default.fileExists(atPath: file(folder)) }
        for _ in 0..<49 { model.record(failure) }
        await expectEqual(saved(folder).map { $0.run?.count }, [1])
        // The gap of the panel and the gap of the save.
        await clock.waitForSleepers(2)
        clock.advance(by: EventLogModel.saveGap)
        await waitUntil {
            (try? String(contentsOfFile: file(folder), encoding: .utf8))?.contains("50") == true
        }
        await expectEqual(self.model(folder).entries.map { $0.run?.count }, [50])
    }

    // The stores open before the log has its file, so what they say then counts for the entries
    // that come from it, and for nothing that went wrong since.
    @Test func whatWorkedBeforeTheFileWasReadIsOver() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let other = LogRecord(LogTask(.github, "Merging"), fault: .outside, "No merge.")
        let first = await model(folder)
        first.record(failure)
        first.record(other)
        await first.saveNow()

        let later = EventLogModel(clock: ManualClock(), now: { start + day })
        later.worked(refresh)
        later.record(failure)
        await later.open(URL(filePath: folder.path))
        expectEqual(later.entries.map(\.record), [failure, other, failure])
        expectEqual(later.entries.map { $0.run?.worked != nil }, [true, false, false])
    }
}
