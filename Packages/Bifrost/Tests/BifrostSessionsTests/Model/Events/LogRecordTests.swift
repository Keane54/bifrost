import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSessions

// The records of the Event log (docs/behaviour/panels.md, "Records"): one row for the same thing
// going wrong again, until it works, and texts that can go to disk. The token is a fake that the
// test makes from repeated characters.

private let refresh = LogTask(.github, "Checking GitHub")
private let token = "ghp_" + String(repeating: "A", count: 24)

private func failure(
    _ task: LogTask = refresh, why: String? = "GitHub couldn't be reached.",
    detail: String? = nil
) -> LogRecord {
    LogRecord(
        task, fault: .outside, "Bifrost couldn't check GitHub.", why: why, detail: detail)
}

@Suite("log record")
struct LogRecordTests {
    @Test func theSameFailureIsOneRowWithACountAndItsLatestDetail() {
        var log = EventLog()
        let first = log.record(failure(detail: "after 10 s"), at: 100)
        _ = log.line("Something else.", at: 150)
        let second = log.record(failure(detail: "after 12 s"), at: 200)
        #expect(second.id == first.id && second.at == 200)
        expectEqual(second.run, LogRun(first: 100, count: 2))
        expectEqual(second.record?.detail, "after 12 s")
        // It moves to its last time, so it's the newest again.
        expectEqual(log.entries.map(\.id), [2, first.id])
        expectEqual(log.entries.map(\.seq), [2, 3])
    }

    @Test func anotherReasonOrAnotherPullRequestIsAnotherRow() {
        var log = EventLog()
        let one = LogTask(.github, "Getting the code", about: .pr("a/b#1"))
        let two = LogTask(.github, "Getting the code", about: .pr("a/b#2"))
        _ = log.record(failure(one), at: 1)
        _ = log.record(failure(two), at: 2)
        _ = log.record(failure(one, why: "The disk is full."), at: 3)
        // Two reasons that take turns stay two rows.
        _ = log.record(failure(one), at: 4)
        _ = log.record(failure(one, why: "The disk is full."), at: 5)
        expectEqual(log.entries.map { $0.run?.count }, [1, 2, 2])
    }

    @Test func itsOverWhenTheTaskWorksAndTheNextFailureIsANewRow() {
        var log = EventLog()
        _ = log.record(failure(), at: 1)
        _ = log.record(failure(why: nil), at: 2)
        let other = log.record(failure(LogTask(.modules, "Checking GitHub")), at: 3)
        let over = log.worked(refresh, at: 9)
        expectEqual(over.map { $0.run?.worked }, [9, 9])
        expectEqual(log.entries.map { $0.run?.worked }, [9, 9, nil])
        expectEqual(log.entries.last, other)
        #expect(log.worked(refresh, at: 10).isEmpty)
        expectEqual(log.record(failure(), at: 11).run, LogRun(first: 11))
        expectEqual(log.entries.count, 4)
    }

    @Test func aRecordThatHasLeftTheListStartsAgainAtOne() {
        var log = EventLog()
        _ = log.record(failure(), at: 1)
        for i in 0..<EventLog.keptMax { _ = log.line("Line \(i).", at: 2) }
        #expect(log.worked(LogTask(.bifrost, "Something else"), at: 3).isEmpty)
        expectEqual(log.record(failure(), at: 4).run, LogRun(first: 4))
        expectEqual(log.entries.count, EventLog.keptMax)
    }

    @Test func aRecordStaysAfter6000ToolEvents() {
        var log = EventLog()
        let record = log.record(failure(), at: 1)
        _ = log.append((0..<6000).map { HookEvent(.postToolUse, "s1", at: $0, toolName: "Bash") })
        expectEqual(log.entries.first, record)
        expectEqual(log.worked(refresh, at: 9).count, 1)
    }

    @Test func everyTextIsSafeForTheDisk() {
        var log = EventLog()
        let entry = log.record(
            LogRecord(
                refresh, fault: .bifrost, "Failed\nwith \(token).", why: "Bad \u{202E}\(token)",
                next: " ", setting: "", detail: "git: /Users/someone/x https://me:pw@host/a.git"),
            at: 1)
        expectEqual(entry.record?.text, "Failed with ***.")
        expectEqual(entry.record?.why, "Bad ***")
        #expect(entry.record?.next == nil && entry.record?.setting == nil)
        expectEqual(entry.record?.detail, "git: ~/x https://host/a.git")
    }

    // A turn that fails twice for the same reason is one row, until a turn of that session ends
    // well. A turn of another session says nothing about it.
    @Test func aFailedTurnIsOverWhenATurnOfTheSessionEndsWell() {
        var log = EventLog()
        for at in 1...2 {
            _ = log.append([HookEvent(.stopFailure, "s1", at: at, reason: "rate_limit")])
        }
        _ = log.append([HookEvent(.stop, "s2", at: 3)])
        let row = log.entries.first { $0.record != nil }
        expectEqual(row?.record?.why, "You've reached a usage limit.")
        expectEqual(row?.run, LogRun(first: 1, count: 2))
        _ = log.append([HookEvent(.stop, "s1", at: 4)])
        expectEqual(log.entries.first { $0.record != nil }?.run?.worked, 4)
    }

    // Claude Code says twice that a turn failed, with the error and without, in either order.
    @Test(arguments: [["rate_limit", nil], [nil, "rate_limit"]])
    func aTurnThatFailsIsOneRowInEitherOrder(_ reasons: [String?]) {
        var log = EventLog()
        for turn in 1...2 {
            for (index, reason) in reasons.enumerated() {
                _ = log.append([
                    HookEvent(.stopFailure, "s1", at: turn * 10 + index, reason: reason)
                ])
            }
            expectEqual(log.entries.count, 1)
            expectEqual(log.entries.first?.record, .failedTurn("s1", "rate_limit"))
            expectEqual(log.entries.first?.run?.count, turn)
        }
        expectEqual(log.entries.first?.id, 1)
        _ = log.append([HookEvent(.stop, "s1", at: 40)])
        expectEqual(log.entries.first?.run?.worked, 40)
    }

    // One without an error that comes later is a turn of its own.
    @Test func aLaterFailureWithNoErrorIsAnotherOne() {
        var log = EventLog()
        _ = log.append([HookEvent(.stopFailure, "s1", at: 0, reason: "rate_limit")])
        _ = log.append([HookEvent(.stopFailure, "s1", at: 60_000)])
        expectEqual(log.entries.map(\.record?.detail).count, 2)
        // Its error comes after all, and it's the one from before.
        _ = log.append([HookEvent(.stopFailure, "s1", at: 60_500, reason: "rate_limit")])
        expectEqual(log.entries.map(\.run), [LogRun(first: 0, count: 2)])
    }

    @Test func turnsThatFailWithoutAnErrorStillCount() {
        var log = EventLog()
        for at in 1...2 { _ = log.append([HookEvent(.stopFailure, "s1", at: at)]) }
        expectEqual(log.entries.map(\.run), [LogRun(first: 1, count: 2)])
    }

    // A usage limit or a sign-in is nothing the agent did.
    @Test func aFailedTurnSaysWhoseItWas() {
        let faults = ["rate_limit", "billing_error", "max_output_tokens", "new_error", nil].map {
            LogRecord.failedTurn("s1", $0).fault
        }
        expectEqual(faults, [.outside, .outside, .agent, nil, nil])
    }

    // A link goes to what's still wrong before something later that's over.
    @Test func aLinkPrefersWhatIsStillWrong() {
        var log = EventLog()
        let pr = LogSubject.pr("a/b#1")
        let approving = LogTask(.github, "Approving", about: pr)
        let line = log.line("Reviewed.", at: 1, from: .github, about: pr)
        #expect(log.find(pr) == line.id && log.find(.pr("a/b#2")) == nil)
        let open = log.record(failure(LogTask(.github, "Merging", about: pr)), at: 2)
        let over = log.record(failure(approving), at: 3)
        _ = log.worked(approving, at: 4)
        expectEqual(log.find(pr), open.id)
        _ = log.worked(LogTask(.github, "Merging", about: pr), at: 5)
        expectEqual(log.find(pr), over.id)
    }

    @Test func anEntryKnowsWhereItComesFromAndHowBadItIs() {
        var log = EventLog()
        let pr = LogSubject.pr("a/b#1")
        let events = log.append([
            HookEvent(.stop, "s1", at: 1), HookEvent(.stopFailure, "s1", at: 2, reason: "x"),
        ])
        let line = log.line("Merged.", at: 3, from: .github, about: pr)
        let plain = log.line("Hello.", at: 4)
        let record = log.record(failure(LogTask(.modules, "Starting", about: .module("m"))), at: 5)
        expectEqual(
            (events + [line, plain, record]).map(\.source),
            [.sessions, .sessions, .github, .bifrost, .modules])
        expectEqual(
            (events + [line, plain, record]).map(\.severity),
            [.info, .error, .info, .info, .error])
        expectEqual(
            (events + [line, plain, record]).map(\.about),
            [.session("s1"), .session("s1"), pr, nil, .module("m")])
    }
}
