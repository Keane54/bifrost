import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSessions

// The records of what a store, the session list and the session commands couldn't do
// (docs/behaviour/panels.md, "What gets a record").

@MainActor
@Suite("records of the stores and the sessions")
struct StoreRecordsTests {
    private let full = FileError.system(.save, path: "/x/settings.json", code: 28)

    // Wait until the log has as many entries as that.
    private func rows(_ log: TestLog, _ count: Int) async -> [LogEntry] {
        await waitUntil { log.log.entries.count == count }
        return log.log.entries
    }

    // A save that fails twice is one row with the system's reason, and the save that works again
    // closes it. The log under it hears everything as before.
    @Test func aFailedSaveIsOneRowUntilItWorks() async throws {
        let (box, base) = (TestLog(), Recorder<StoreEvent>())
        let log = RecordingStoreLog(base, log: box.writer)
        log.record(.saveFailed(what: "the settings", error: full))
        log.record(.saveFailed(what: "the settings", error: full))
        log.worked(.saved(what: "the settings"))
        await waitUntil { box.log.entries.first?.run?.worked != nil }
        let row = try #require(box.log.entries.first)
        #expect(box.log.entries.count == 1 && row.run?.count == 2)
        expectEqual(row.record?.text, "Bifrost couldn't save the settings.")
        expectEqual(row.record?.why, "\(ErrorText.reason(28)).")
        expectEqual(base.values.count, 2)
    }

    // A command that ran into something is a record about its session. A no that belongs to the
    // session isn't, as the notice said so and nothing's broken.
    @Test func onlyACommandThatWentWrongIsARecord() async throws {
        let box = TestLog()
        let log = RecordingSessionsLog(Recorder<SessionsLogEvent>(), log: box.writer)
        log.record(.sessionCommandFailed(.stop, session: "s1", .folderMissing("/x")))
        log.record(.sessionCommandFailed(.stop, session: "s1", .notStopped))
        log.record(.sessionCommandFailed(.stop, session: "s2", .notStopped))
        log.record(.sessionCommandDone(.stop, session: "s1"))
        let rows = await rows(box, 2)
        expectEqual(rows.map(\.about), [.session("s1"), .session("s2")])
        await waitUntil { box.log.entries.first?.run?.worked != nil }
        #expect(box.log.entries.last?.run?.worked == nil)
    }

    // Two files can have the same name for their data, so a read goes by the file.
    @Test func aFileThatCanBeReadAgainIsOverAndAnotherOneIsNot() async throws {
        let box = TestLog()
        let log = RecordingStoreLog(Recorder<StoreEvent>(), log: box.writer)
        for file in ["/x/one.json", "/x/two.json"] {
            log.record(.readFailed(file: file, what: "a review you're writing", error: full))
        }
        log.record(.keptUnreadableCopy(file: "/x/three.json", copy: "/x/three.json.unreadable"))
        log.worked(.read(file: "/x/one.json"))
        log.worked(.read(file: "/x/three.json"))
        await waitUntil { box.problems.count == 1 }
        expectEqual(box.problems.map(\.task.doing), ["Reading /x/two.json"])
    }
}
