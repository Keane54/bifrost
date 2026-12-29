// The findings of a review after you've talked with the agent (ReviewRun.updated): what's yours
// stays, and the rest is what the agent says now.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("an update of the findings", .testTimeLimit)
struct ReviewRunUpdateTests {
    private static let at = Date(timeIntervalSince1970: 1_000)

    private func run(
        _ id: String, _ findings: [Finding], at: Date = Self.at, summary: String = ""
    ) throws -> ReviewRun {
        ReviewRun(
            ReviewOutcome(
                recommendation: .approve, reason: "why", note: "note", summary: summary,
                findings: findings),
            id: id, commit: try ReviewData.commit(), at: at, diff: "")
    }

    private let bug = ReviewData.finding(.bug, line: 4, body: "Off by one.", onDiff: true)
    private let nit = ReviewData.finding(.nit, line: 4, body: "Name it.", onDiff: true)
    private let minor = ReviewData.finding(.minor, line: 9, body: "No test.", onDiff: true)

    // One you never touched goes when the agent drops it. One that's the same is the same one.
    @Test func whatYouLeftAloneIsTheAgents() throws {
        let old = try run("old", [bug, nit])
        let new = old.updated(with: try run("new", [nit, minor], at: Self.at + 60, summary: "S"))
        #expect(new.id == "old" && new.at == Self.at && new.updatedAt == Self.at + 60)
        expectEqual(new.findings.map(\.id), ["old-1", "new-1"])
        expectEqual(new.summary, "S")
    }

    // The same words somewhere else, or other words at the same place, are still that one, so it
    // keeps its tick. Anything more has none, and that's no choice of yours: the next update can
    // take it away again, also after a restart.
    @Test func onlyWhatWasThereKeepsItsTick() throws {
        let moved = ReviewData.finding(.bug, line: 7, body: "Off by one.", onDiff: true)
        let other = ReviewData.finding(.bug, line: 4, body: "It can be nil.", onDiff: true)
        let reworded = ReviewData.finding(.nit, line: 9, body: "Test it.", onDiff: true)
        let new = try run("old", [bug, minor])
            .updated(with: run("new", [other, reworded, moved], at: Self.at + 60))
        expectEqual(new.findings.map(\.finding), [other, reworded, moved])
        expectEqual(new.findings.map(\.state), [.open, .included, .included])
        let read = try #require(ReviewRun(new.json))
        #expect(read == new && read.isSpent)
        #expect(read.updated(with: try run("last", [])).findings.isEmpty)
    }

    // Each of these is something you did, so it stays when the agent leaves the finding out, and
    // one that you could still send says so. The agent's same words for it aren't there twice, and
    // other words are one more, without a tick.
    @Test(arguments: ["edit", "dismiss", "untick", "draft", "sent"])
    func whatYouDidStays(_ what: String) throws {
        var old = try run("old", [bug, nit])
        old.editedSummary = "Mine."
        switch what {
        case "edit": old.findings[0].edited = "My words."
        case "dismiss": old.findings[0].state = .dismissed
        case "untick": old.findings[0].state = .open
        case "draft": old.findings[0].state = .drafted
        default: old.findings[0].state = .submitted
        }
        let yours = old.findings[0]
        let left = try #require(old.updated(with: try run("new", [])).findings.first)
        expectEqual(left.isWithdrawn, !["dismiss", "sent"].contains(what))
        #expect(left.id == yours.id && left.finding == yours.finding)
        #expect(left.state == yours.state && left.edited == yours.edited)
        let other = ReviewData.finding(.bug, line: 4, body: "It can be nil.", onDiff: true)
        let moved = ReviewData.finding(.bug, line: 7, body: "One too many.", onDiff: true)
        // The nit is on the same line, and it's still itself.
        let new = old.updated(with: try run("new", [nit, bug, other, moved]))
        expectEqual(new.findings.map(\.id), ["old-1", "old-0", "new-2", "new-3"])
        #expect(new.findings[0] == old.findings[1] && new.findings[1] == yours)
        #expect(new.findings.suffix(2).allSatisfy { $0.state == .open })
        expectEqual(new.editedSummary, "Mine.")
    }

    // It says what came of it, also after a restart. What you've dismissed isn't gone.
    @Test func anUpdateSaysWhatChanged() throws {
        var old = try run("old", [bug, nit, minor])
        #expect(old.change == nil)
        expectEqual(old.updated(with: try run("same", [bug, nit, minor])).change, FindingsChange())
        let reworded = ReviewData.finding(.bug, line: 4, body: "Off by two.", onDiff: true)
        var again = reworded
        again.earlier = "old-0"
        let other = ReviewData.finding(.nit, line: 12, body: "Another one.", onDiff: true)
        let new = old.updated(with: try run("new", [again, nit, other]))
        expectEqual(new.change, FindingsChange(new: 1, changed: 1, gone: 1))
        expectEqual(ReviewRun(new.json)?.change, new.change)
        old.findings[2].state = .dismissed
        expectEqual(old.updated(with: try run("last", [bug, nit])).change, FindingsChange())
    }

    @Test func theTimeOfAnUpdateIsInTheFile() throws {
        let run = try run("old", [bug]).updated(with: run("new", [bug], at: Self.at + 60))
        expectEqual(ReviewRun(run.json), run)
    }

    // Work right after the result is the end of the agent's own answer. An update starts the time
    // again.
    @Test func onlyWorkAfterTheResultIsATalk() throws {
        let run = try run("old", [bug])
        func row(_ seconds: Double?) -> SessionRow {
            SessionRow(
                sessionId: "s", name: "", claudeName: "", kind: .owned, cwd: "", status: .idle,
                state: .idle, lastActivity: 0,
                lastBusyAt: seconds.map { Int((1_000 + $0) * 1000) }, startedAt: 0)
        }
        #expect(!run.hasTalked(row(nil)) && !run.hasTalked(row(-5)) && !run.hasTalked(row(2)))
        #expect(run.hasTalked(row(60)))
        let updated = run.updated(with: try self.run("new", [], at: Self.at + 60))
        #expect(!updated.hasTalked(row(60)) && updated.hasTalked(row(120)))
    }
}
