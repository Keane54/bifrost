import BifrostFoundation
import BifrostLive
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

// What the parser makes of the field now: all of its facts, no bad ones, and no secret.

private let session = "73b5ca76-a4a8-4f97-9764-e41657296414"
private let received = 100_000

private func parse(_ kind: String, _ now: String, _ more: String = "") -> LiveEvent? {
    LiveEvent(
        line: """
            {"v": 1, "sid": "\(session)", "at": 99000, "seq": 1, "kind": "\(kind)",
             "now": \(now)\(more)}
            """, receivedAt: received)
}

private func doing(_ now: String) -> LiveDoing? {
    guard case .doing(_, _, _, let doing)? = parse("doing", now) else { return nil }
    return doing
}

@Suite("the doing lines of the mod")
struct LiveDoingLineTests {
    @Test func aWholeLineGivesEachFact() throws {
        let found = try #require(
            doing(
                """
                {"status": "waiting", "waitingFor": "permission prompt", "turn": 90000,
                 "end": {"at": 80000, "reason": "aborted"}, "seen": 98000,
                 "tool": {"name": "Bash", "arg": "npm test", "since": 95000},
                 "ask": {"name": "Bash", "arg": "npm publish", "agent": "a1", "since": 97000},
                 "asks": 1, "shells": ["npm run dev"],
                 "agents": [
                  {"id": "a2", "state": "finished", "parent": "a1", "start": 92000, "end": 93000,
                   "earlier": 500, "seen": 93000, "result": "All good."},
                  {"id": "a1", "state": "running", "task": "Look at the tests", "type": "Explore",
                   "cwd": "/work/app/.claude/worktrees/one", "start": 91000, "seen": 96000}]}
                """))
        expectEqual(
            found,
            LiveDoing(
                status: .waiting, waitingFor: "permission prompt", turn: 90000,
                end: .init(at: 80000, isInterrupted: true), seen: 98000,
                tool: ToolRun("npm test", since: 95000, isCommand: true),
                request: .approval(.command("npm publish"), agent: "Look at the tests"),
                undecided: 1, background: ["npm run dev"],
                agents: [
                    SessionAgent(
                        id: "a1", state: .approval, task: "Look at the tests", type: "Explore",
                        lastActivityAt: 96000, startedAt: 91000),
                    SessionAgent(
                        id: "a2", parent: "a1", state: .finished, lastActivityAt: 93000,
                        startedAt: 92000, endedAt: 93000, earlier: .milliseconds(500),
                        result: "All good."),
                ], folders: ["a1": "/work/app/.claude/worktrees/one"]))
    }

    // A Claude Code or a mod to come can send anything. A bad field goes and the rest stays.
    @Test func aBadFieldGoesAlone() throws {
        let found = try #require(
            doing(
                """
                {"status": 7, "waitingFor": [], "turn": "x", "end": {}, "seen": 98000, "tool": 1,
                 "ask": "x", "asks": "x", "shells": ["ls", 4],
                 "agents": [{"id": "a"}, {"id": "b", "state": "dancing"}, 3,
                  {"id": "c", "state": "running", "start": -4, "tool": {}}]}
                """))
        // An agent with one bad field goes as a whole, as half an agent could be a wrong one.
        expectEqual(found, LiveDoing(seen: 98000, background: ["ls"]))
        expectEqual(doing("{}"), LiveDoing())
        #expect(parse("doing", "7") == nil)
    }

    // A clock that's ahead would have a tool run for minus ten seconds.
    @Test func noTimeIsLaterThanNow() throws {
        let found = try #require(
            doing(
                """
                {"turn": 1e300, "seen": 100005, "tool": {"name": "Read", "since": 100004},
                 "agents": [{"id": "a", "state": "failed", "start": 100001, "end": 100002}]}
                """))
        #expect(found.turn == received && found.seen == received)
        expectEqual(found.tool?.since, received)
        expectEqual(found.agents.first?.startedAt, received)
        expectEqual(found.agents.first?.endedAt, received)
    }

    // The state lines have it too, and stay good without it or with a bad one.
    @Test func aStateLineCanSayWhatTheSessionDoes() throws {
        func event(_ now: String, _ more: String) throws -> HookEvent {
            guard case .state(let event)? = parse("turn.complete", now, more) else {
                throw CancellationError()
            }
            return event
        }
        let more = #", "reason": "answer", "answer": "Start", "answerEnd": "Shall I go on?""#
        let good = try event(#"{"end": {"at": 90000, "reason": "answer"}}"#, more)
        #expect(good.name == .stop && good.doing?.end == .init(at: 90000))
        expectEqual(good.answerEnd, "Shall I go on?")
        let bad = try event("7", more)
        #expect(bad.name == .stop && bad.doing == nil)
    }

    // A made-up token in every text of a line, and none of it left in what the app keeps.
    @Test func noTokenComesThrough() throws {
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let secret = "export PASSWORD=hunter2hunter2 && gh auth \(token)"
        let found = try #require(
            doing(
                """
                {"tool": {"name": "Bash", "arg": "\(secret)", "since": 1},
                 "ask": {"questions": [{"text": "\(secret)", "choices": ["\(secret)"]}]},
                 "waitingFor": "x", "shells": ["\(secret)"],
                 "agents": [{"id": "a", "state": "finished", "task": "\(secret)",
                  "type": "\(secret)", "start": 1, "end": 2, "result": "\(secret)",
                  "tool": {"name": "Edit", "arg": "/tmp/\(token)"}}]}
                """))
        let kept = String(describing: found)
        #expect(!kept.contains("a1B2") && !kept.contains("hunter2"), "\(kept)")
        #expect(found.request != nil && found.agents.count == 1 && found.background.count == 1)

        let asked = try #require(
            doing(#"{"ask": {"name": "Bash", "arg": "\#(secret)"}, "status": "waiting"}"#))
        #expect(!String(describing: asked).contains("hunter2"))
    }

    // The largest line the mod sends, with a hundred agents, is read in a moment, about
    // 60 ms on the Mac it was made on.
    @Test func aLargeLineIsQuick() throws {
        let agents = (0..<100).map { index in
            """
            {"id": "a\(index)", "state": "running", "task": "Look at part \(index) of it",
             "start": 1000, "seen": 2000,
             "tool": {"name": "Bash", "arg": "\(String(repeating: "npm test ", count: 20))"}}
            """
        }
        var found: LiveDoing?
        let time = threadTime {
            found = doing(#"{"agents": [\#(agents.joined(separator: ","))]}"#)
        }
        expectEqual(found?.agents.count, 100)
        #expect(time < .seconds(1), "\(time)")
    }
}
