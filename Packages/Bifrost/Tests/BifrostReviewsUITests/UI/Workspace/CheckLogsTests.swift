// The logs of the failed checks in Checks: which ones are read and when, how much of one is up, and
// the way to the file. No window is needed for that.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite("the logs in Checks", .testTimeLimit)
struct CheckLogsTests {
    static func check(
        _ job: Int, _ name: String? = nil, need: CheckNeed = .required
    ) throws -> HeadCheck {
        HeadCheck(
            name: name ?? "job \(job)", outcome: .failed("FAILURE"),
            source: .actions(job: try #require(JobID(job)), run: try #require(RunID(job + 1000))),
            url: URL(string: "https://github.com/Owner/repo/actions/runs/1/job/\(job)"), need: need)
    }

    static func log(
        file: String? = "Sources/File1.swift", line: Int? = 40, knewFiles: Bool = true
    ) -> CheckLog {
        let lines = (1...60).map { "line \($0)" }
        let reason = FailureReason(message: "line 30", file: file, line: line, lines: 29..<30)
        return CheckLog(
            job: JobRead(workflow: "test", time: 72), step: "unit tests",
            body: .text(LogText(lines: lines, reason: reason)), knewFiles: knewFiles)
    }

    @MainActor
    private struct Fixture {
        let workspace: Workspace
        let asked = Recorder<Int>()
        var page: ReviewPage { workspace.page }
        var logs: CheckLogs { workspace.page.logs }
    }

    private func fixture(
        _ jobs: [Int], _ log: @escaping @MainActor (Int) throws -> CheckLog = { _ in log() }
    ) async throws -> Fixture {
        let f = Fixture(workspace: try Workspace())
        f.workspace.links.checkLog = { [asked = f.asked] _, job in
            asked.record(job.value)
            return try log(job.value)
        }
        f.workspace.head.read.checks = HeadChecks(
            rollup: .failing, checks: try jobs.map { try Self.check($0) }, onHead: true)
        f.page.open(try Workspace.key(1))
        _ = try await f.page.facts.headRead?.value
        return f
    }

    private func look(_ f: Fixture) async {
        f.logs.look()
        for read in f.logs.reads.values { await read.value }
    }

    // Three are read by themselves, and another one once you open it. None is read twice.
    @Test func theFirstOnesOpenByThemselves() async throws {
        let f = try await fixture([11, 12, 13, 14])
        await look(f)
        expectEqual(f.asked.values.sorted(), [11, 12, 13])
        let last = try #require(JobID(14))
        #expect(!f.logs.isOpen(last))
        f.logs.fold(last)
        await look(f)
        expectEqual(f.asked.values.sorted(), [11, 12, 13, 14])
        #expect(f.logs.isOpen(last) && f.logs.logs[last] == .read(Self.log()))
        f.logs.fold(last)
        #expect(!f.logs.isOpen(last))
    }

    // One that comes while you're looking would push down the checks under it, so it waits for a
    // click, and then it's there at once.
    @Test func aLogThatComesWhileYouLookStaysClosed() async throws {
        let f = try await fixture([11, 12])
        f.page.section = .checks
        await look(f)
        let all = try [11, 12].map { try #require(JobID($0)) }
        #expect(f.logs.logs.count == 2 && !all.contains(where: f.logs.isOpen))
        f.logs.fold(all[0])
        expectEqual(all.map(f.logs.isOpen), [true, false])
        await look(f)
        expectEqual(f.asked.values.sorted(), [11, 12])
    }

    // Another check fails while you read, and it's listed before them.
    @Test func whatIsOpenStaysOpen() async throws {
        let f = try await fixture([11, 12, 13])
        await look(f)
        let all = try [10, 11, 12, 13].map { try #require(JobID($0)) }
        f.logs.fold(all[1])
        f.workspace.head.read.checks.checks.insert(try Self.check(10, "a job"), at: 0)
        await f.workspace.poll()
        expectEqual(f.logs.jobs.first, all[0])
        await look(f)
        expectEqual(all.map(f.logs.isOpen), [false, false, true, true])
        expectEqual(f.asked.values.sorted(), [11, 12, 13])
    }

    // Try again after one that failed. GitHub's own words are there to see.
    @Test func aLogThatCouldNotBeRead() async throws {
        let isDown = Recorder<Bool>()
        let f = try await fixture([11]) { _ in
            if isDown.values.isEmpty { throw GitHubError.timedOut }
            return Self.log()
        }
        let job = try #require(JobID(11))
        await look(f)
        expectEqual(f.logs.logs[job], .failed(GitHubError.timedOut.message))
        await look(f)
        expectEqual(f.asked.values.count, 1)
        isDown.record(false)
        f.logs.read(job)
        await f.logs.reads[job]?.value
        expectEqual(f.logs.logs[job], .read(Self.log()))
    }

    // Nothing stays once you're in another pull request or the window is gone, and an answer that
    // comes after that is dropped.
    @Test func nothingIsKept() async throws {
        let f = try await fixture([11])
        await look(f)
        #expect(!f.logs.logs.isEmpty)
        f.page.open(try Workspace.key(2))
        #expect(f.logs.logs.isEmpty)
        _ = try await f.page.facts.headRead?.value
        f.logs.look()
        let read = try #require(f.logs.reads.values.first)
        f.page.stop()
        await read.value
        #expect(f.logs.logs.isEmpty && f.logs.reads.isEmpty)
    }

    // A re-run has jobs of its own, so the logs of the old ones go.
    @Test func newJobsHaveNewLogs() async throws {
        let f = try await fixture([11])
        await look(f)
        f.workspace.head.read.checks.checks = [try Self.check(21)]
        await f.workspace.poll()
        await look(f)
        expectEqual(f.logs.logs.keys.map(\.value), [21])
    }

    @Test func moreOfTheLogAndCopy() async throws {
        let f = try await fixture([11])
        let copied = Recorder<String>()
        f.workspace.links.copy = { copied.record($0) }
        await look(f)
        let job = try #require(JobID(11))
        let text = try #require(Self.log().text)
        expectEqual(f.logs.shown(job, text), 27..<39)
        f.logs.copy(job, text)
        expectEqual(copied.values.last, (28...39).map { "line \($0)" }.joined(separator: "\n"))
        f.logs.showMore(job)
        expectEqual(f.logs.shown(job, text), 7..<59)
        expectEqual(CheckText.lines(7..<59, text), "Lines 8-59 of 60")
        expectEqual(CheckText.lines(4..<5, text), "Line 5 of 60")
        f.logs.showMore(job)
        expectEqual(f.logs.shown(job, text), 0..<60)
    }

    // Open file is there for a file of the pull request, and goes to the line.
    @Test func theWayToTheFile() async throws {
        let f = try await fixture([11])
        let here = try #require(Self.log().text?.reason)
        #expect(f.logs.place(here) == .notKnown)
        f.page.files.load()
        await f.page.files.loading?.value
        #expect(f.logs.place(here) == .here("Sources/File1.swift", line: 40))
        let other = try #require(Self.log(file: "README.md").text?.reason)
        #expect(f.logs.place(other) == .elsewhere && !f.page.showInFiles(other))
        #expect(f.page.section == .overview)
        #expect(f.page.showInFiles(here) && f.page.section == .files)
        expectEqual(f.page.files.reading.fileInView, "Sources/File1.swift")
    }

    // The list leaves it out, and it's in the pull request all the same.
    @Test func theWayToAFileThatIsHidden() async throws {
        let f = try await fixture([11])
        f.page.files.load()
        await f.page.files.loading?.value
        f.page.files.filter = "File2"
        let here = try #require(Self.log().text?.reason)
        #expect(f.page.files.row("Sources/File1.swift") == nil)
        #expect(f.logs.place(here) == .here("Sources/File1.swift", line: 40))
        #expect(f.page.showInFiles(here) && f.page.files.filter.isEmpty)
        expectEqual(f.page.files.reading.fileInView, "Sources/File1.swift")
    }

    // The repository wasn't here when the log came, so it's read once more when it is.
    @Test func aLogIsPlacedOnceTheFilesAreHere() async throws {
        let isHere = Recorder<Bool>()
        let f = try await fixture([11]) { _ in Self.log(knewFiles: !isHere.values.isEmpty) }
        await look(f)
        f.logs.place()
        #expect(f.logs.reads.isEmpty)
        isHere.record(true)
        f.page.files.load()
        await f.page.files.loading?.value
        f.logs.place()
        // What was up stays until then.
        let job = try #require(JobID(11))
        #expect(f.logs.logs[job] == .read(Self.log(knewFiles: false)))
        await f.logs.reads[job]?.value
        #expect(f.logs.logs[job] == .read(Self.log()))
        f.logs.place()
        #expect(f.logs.reads.isEmpty)
    }

    // The files come while the log is still being read, and it's read once more, whatever that
    // one knows.
    @Test func aLogThatLandsAfterTheFilesIsPlaced() async throws {
        let f = try await fixture([11]) { _ in Self.log(knewFiles: false) }
        f.page.files.load()
        await f.page.files.loading?.value
        let job = try #require(JobID(11))
        await look(f)
        await f.logs.reads[job]?.value
        #expect(f.logs.reads.isEmpty && f.logs.logs[job] == .read(Self.log(knewFiles: false)))
        expectEqual(f.asked.values, [11, 11])
        f.logs.place()
        #expect(f.logs.reads.isEmpty)
    }

    @Test func whatTheLineOfACheckSays() throws {
        let check = try Self.check(11)
        expectEqual(CheckText.facts(check, nil), "Failed \u{00B7} required")
        expectEqual(
            CheckText.facts(check, Self.log()), "unit tests \u{00B7} required \u{00B7} 1m 12s")
        var late = check
        late.outcome = .failed("TIMED_OUT")
        late.need = .notKnown
        expectEqual(
            CheckText.facts(late, Self.log()), "unit tests \u{00B7} Timed out \u{00B7} 1m 12s")
        expectEqual([59, 3600, 3725].map(CheckText.time), ["59s", "1h 0m", "1h 2m"])
    }
}
