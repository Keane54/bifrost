import BifrostDailyUpdate
import BifrostFoundation
import BifrostLive
import BifrostReviews
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostApp
@testable import Heimdall

// What the agent or its CLI printed can hold a prompt, code or somebody's words, so it's in the
// Event log for as long as Bifrost runs and never on disk. Each part that passes such words on
// fails here once. A new one joins the test, and gives its record the words as said (LogRecord).
// theTestKnowsEachPartThatPassesThemOn notices one that's missing here.
@MainActor
@Suite("printed words in the Event log", .testTimeLimit, .tags(.realProcess))
struct PrintedWordsTests {
    private let words = "I read secret-plan.md and it says"
    private let readTool = "mcp__board__work_items_get"
    private let writeTool = "mcp__board__work_items_update"

    @Test func noneOfThemReachTheDisk() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let records = Recorder<LogRecord>()
        let log = LogWriter(record: { records.record($0) }, worked: { _ in })

        let sessions = RecordingSessionsLog(Recorder<SessionsLogEvent>(), log: log)
        // The log counts the failed lists itself, so these two come from there.
        log.record(RecordingSessionsLog.list(.commandFailed(detail: words)))
        log.record(RecordingSessionsLog.list(.badJSON(detail: words)))
        sessions.record(.sessionCommandFailed(.stop, session: "s1", .claudeReported(words)))
        let live = RecordingLiveLog(SilentLiveLog(), log: log)
        live.record(
            .pluginListUnreadable(.unreadableList(.plugin, end: .exited(1), stderr: words)))
        live.record(.skillsStartFailed(.commandFailed(end: .exited(1), stderr: words)))

        try await failTickets(in: folder, log)
        try await failExplain(in: folder, log)
        try await failJob(in: folder, log)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        for kind in [PRSessionKind.review, .request, .conflict, .ci] {
            let failure = RoundFailure.startFailed(StepReason(.claudeReported(words)))
            log.record(try #require(failure.record(for: pr, kind: kind)))
        }

        let daily: [DailyRunEvent] = [
            .failed(.claudeFailed(words)), .rewriteFailed(.claudeFailed(words)),
            .styleFailed(.claudeFailed(words)), .fixFailed(.claudeFailed(words)),
            .boardMissing(.sourceUnavailable(server: "board", status: words)),
        ]
        for event in daily { log.record(try #require(event.record)) }

        await waitUntil { records.values.count == 18 }
        var kept = EventLog()
        for record in records.values {
            expectEqual(record.detail?.contains(words), true, "\(record.task.doing)")
            #expect(record.keepsDetailInMemory, "\(record.task.doing)")
            _ = kept.record(record, at: 1)
        }
        let saved = try JSONEncoder().encode(kept.saved(at: 1))
        let text = String(decoding: saved, as: UTF8.self)
        #expect(text.contains("Bifrost couldn't get an explanation."))
        #expect(!text.contains("secret-plan"))
    }

    // The files that give a record words as said, read from the sources. Each needs its failure in
    // noneOfThemReachTheDisk before it goes on this list.
    @Test func theTestKnowsEachPartThatPassesThemOn() throws {
        let known: Set = [
            "BoardTickets.swift", "DailyRunEvent.swift", "ExplainRun.swift", "JobRun.swift",
            "LiveLog.swift", "RoundRecords.swift", "StoreRecords.swift",
        ]
        let package = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = package.appending(path: "Sources").path(percentEncoded: false)
        let paths = try FileManager.default.subpathsOfDirectory(atPath: sources)
        var found: Set<String> = []
        for path in paths where path.hasSuffix(".swift") {
            let text = try String(contentsOfFile: sources + "/" + path, encoding: .utf8)
            guard text.contains("LogRecord("), text.contains(/[,(]\s*said:/) else { continue }
            found.insert((path as NSString).lastPathComponent)
        }
        expectEqual(found, known)
    }

    // A CLI that starts well, says the words as its error and fails. Asked for plain JSON it prints
    // the result alone, as the real one does.
    private func cli(_ name: String, in folder: TemporaryFolder, tools: [String] = []) throws
        -> ClaudeRunner
    {
        let list = tools.map { "\"\($0)\"" }.joined(separator: ",")
        let servers = tools.isEmpty ? "" : #"{"name":"board","status":"connected"}"#
        let start = SealedEvents.start(tools: "[\(list)]", servers: "[\(servers)]")
        let path = folder.appending(name)
        let script = """
            #!/bin/sh
            if [ "$*" = "--version" ]; then echo "2.1.318 (Claude Code)"; exit 0; fi
            case "$*" in
            *"--output-format json"*) ;;
            *) echo '\(start)' ;;
            esac
            echo '{"type":"result","is_error":true,"result":"\(words)"}'
            exit 1
            """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return ClaudeRunner(
            path: path, baseEnvironment: ["PATH": "/usr/bin:/bin"], runner: ProcessRunner())
    }

    private func failTickets(in folder: TemporaryFolder, _ log: LogWriter) async throws {
        var settings = DailySettings.defaults
        settings.source = DailySource(server: "board", tools: [readTool])
        settings.ticketEdits = TicketEdits(fields: [.criteria], tools: [.criteria: writeTool])
        let board = BoardTickets(
            runner: TicketJobRunner(
                claude: try cli("tickets", in: folder, tools: [readTool, writeTool]),
                layout: DailyLayout(folder: folder.url.appending(path: "daily-update")),
                clock: ManualClock()),
            settings: { settings }, log: log)
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let read = await board.prepare(pr, key: "PTF-1", field: .criteria, change: "More")
        expectEqual(read, .failed)
        let write = await board.apply(
            pr, key: "PTF-1", field: .criteria, expected: "a", new: "b")
        #expect(write == nil)
    }

    private func failExplain(in folder: TemporaryFolder, _ log: LogWriter) async throws {
        let request = try ExplainRequest(
            FindingPlace(path: "a.swift", line: 1, side: .right),
            in: #require(FileDiff(old: ["a + b"], new: ["a + b"], changes: [])))
        let run = ExplainRun(
            claude: try cli("explain", in: folder),
            folder: folder.url.appending(path: "explaining", directoryHint: .isDirectory),
            log: log)
        _ = await run.run(request, model: .standard, refused: nil)
    }

    private func failJob(in folder: TemporaryFolder, _ log: LogWriter) async throws {
        let job = JobRun(
            claude: try cli("job", in: folder),
            root: folder.url.appending(path: "jobs", directoryHint: .isDirectory),
            limits: .standard, records: log, log: { _ in })
        let answer = await job.run(
            JobRequest(prompt: "Go.", input: "", json: false), module: "demo", model: .standard,
            secrets: [])
        expectEqual(answer, .failure(.jobFailed))
    }
}

private struct SilentLiveLog: LiveLog {
    func record(_ event: LiveLogEvent) {}
}
