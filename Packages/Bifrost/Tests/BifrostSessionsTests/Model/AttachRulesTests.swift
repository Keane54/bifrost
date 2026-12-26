// The attach rules (docs/behaviour/pty.md): the target of a chat window, the check of a PTY open,
// and the short ID that is the only argument of claude attach.
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostSessions

// An owned, idle session "alpha" with the short ID aaaaaaaa.
private func row(
    sessionId: String = "s1", shortId: ShortID? = "aaaaaaaa", kind: SessionKind = .owned,
    cwd: String = "/p", state: SessionState = .idle, prSession: Bool = false
) -> SessionRow {
    SessionRow(
        sessionId: sessionId, shortId: shortId, name: "alpha", claudeName: "alpha", kind: kind,
        cwd: cwd, status: .idle, state: state, lastActivity: 1, startedAt: 1, prSession: prSession)
}

private let sessionID: SessionID = "f3a9c2d1-4b5e-4c6d-8e7f-0a1b2c3d4e5f"
private let sessionS = sessionID.text
private let sessionT = "a1b2c3d4-0000-4000-8000-000000000000"

@Suite("the short ID")
struct ShortIDTests {
    @Test(
        "a short ID is 8 lower-case hex digits",
        arguments: [
            ("2f493bf0", true), ("00000000", true), ("abcdef12", true),
            ("ABCDEF12", false), ("2f493bf", false), ("2f493bf01", false), ("2f493bg0", false),
            ("", false), ("2f493bf0\n", false), (" 2f493bf0", false), ("٣٣٣٣٣٣٣٣", false),
            ("-2f493bf", false), ("--help00", false), ("-0000000", false),
        ])
    func form(text: String, expected: Bool) {
        // A String value, not a literal: the test support makes a literal a ShortID at once.
        expectEqual((ShortID(text) != nil), expected)
        expectEqual(ShortID(text)?.text, (expected ? text : nil))
    }

    // A short ID is the only argument of claude attach after "attach". An id of claude agents
    // --json that starts with "-" is no short ID, so its row waits for a short ID and no PTY
    // opens: the text can never reach claude as an option.
    @Test(arguments: ["-rf", "--help", "-0000000", "--resume", "-", ""])
    func anIdThatIsNotAShortIDNeverReachesClaudeAttach(id: String) {
        let list = AgentList(output: 
            #"[{"sessionId":"\#(sessionS)","kind":"background","id":"\#(id)","pid":5}]"#)
        #expect(list.entries.first?.id == nil)
        var registry = SessionRegistry(store: RegistryStore(), escalation: .seconds(600))
        registry.applyAgents(list.entries, sampledAt: 1)
        let item = registry.rows().first
        #expect(item?.shortId == nil)
        expectEqual(AttachRules.target(item, loaded: true), .refused(.waitingForID))
    }
}

@Suite("the check of a PTY open")
struct AttachCheckTests {
    private let rows = [
        row(sessionId: sessionS, shortId: "abcd1234"),
        row(sessionId: sessionT, shortId: "ef567890"),
    ]

    @Test func aChatAttachesToItsOwnSession() throws {
        let checked = try AttachRules.check(rows, view: .chat(sessionID), shortId: "abcd1234")
        expectEqual(checked.view, .chat(sessionID))
        expectEqual(checked.shortId, "abcd1234")
    }

    @Test func theHiddenAttachOfTheSessionInputIsForItsSession() throws {
        let checked = try AttachRules.check(rows, view: .input(sessionS), shortId: "abcd1234")
        expectEqual(checked.view, .input(sessionS))
        expectEqual(checked.shortId, "abcd1234")
    }

    @Test func theShortIDOfAnotherSessionIsRefused() {
        for view in [PTYView.chat(sessionID), .input(sessionS)] {
            #expect(throws: AttachRefusal.otherSession) {
                try AttachRules.check(rows, view: view, shortId: "ef567890")
            }
        }
    }

    @Test func aParkedOrExternalRowOrAnUnknownShortIDIsRefused() {
        for changed in [
            row(sessionId: sessionS, shortId: "abcd1234", state: .parked),
            row(sessionId: sessionS, shortId: "abcd1234", kind: .external),
        ] {
            #expect(throws: AttachRefusal.notOwnedAttach) {
                try AttachRules.check([changed], view: .chat(sessionID), shortId: "abcd1234")
            }
        }
        #expect(throws: AttachRefusal.notOwnedAttach) {
            try AttachRules.check(rows, view: .chat(sessionID), shortId: "00000000")
        }
    }

    // Two rows with one short ID: no attach, because the input could go to either session.
    @Test func aShortIDOfTwoRowsIsRefused() {
        let shared = [
            row(sessionId: sessionS, shortId: "abcd1234"),
            row(sessionId: sessionT, shortId: "abcd1234"),
        ]
        #expect(throws: AttachRefusal.notOwnedAttach) {
            try AttachRules.check(shared, view: .chat(sessionID), shortId: "abcd1234")
        }
    }

    @Test func eachStateThatRunsAttachesAndAParkedRowDoesNot() throws {
        for state in [SessionState.idle, .working, .needsYou, .error] {
            let item = row(sessionId: sessionS, cwd: "/wt/a", state: state)
            let checked = try AttachRules.check([item], view: .chat(sessionID), shortId: "aaaaaaaa")
            expectEqual(checked.shortId, "aaaaaaaa")
        }
        let parked = row(sessionId: sessionS, state: .parked)
        #expect(throws: AttachRefusal.notOwnedAttach) {
            try AttachRules.check([parked], view: .chat(sessionID), shortId: "aaaaaaaa")
        }
    }

}

@Suite("the attach target of a chat window")
struct AttachTargetTests {
    @Test func aWindowWaitsForTheList() {
        expectEqual(AttachRules.target(nil, loaded: false), .refused(.waitingForList))
    }

    @Test("each row that cannot attach gives its own reason")
    func theReasons() {
        let fail = { (row: SessionRow?) in AttachRules.target(row, loaded: true) }
        expectEqual(fail(nil), .refused(.gone))
        expectEqual(fail(row(sessionId: "x", kind: .external)), .refused(.external))
        expectEqual(fail(row(sessionId: "x", state: .parked)), .refused(.parked))
        expectEqual(fail(row(sessionId: "x", shortId: nil)), .refused(.waitingForID))
    }

    @Test func theShortIDOfTheRow() {
        let ready = AttachRules.target(row(sessionId: "x", cwd: "/p"), loaded: true)
        expectEqual(ready, .ready(shortId: "aaaaaaaa"))
    }

    // A chat window shows these texts.
    @Test func theTextsOfTheReasons() {
        expectEqual(AttachRefusal.waitingForList.message, "Waiting for the session list.")
        expectEqual(AttachRefusal.gone.message, "This session isn't in the list any more.")
        expectEqual(
            AttachRefusal.external.message,
            "Runs in another terminal, only the status is available.")
        expectEqual(AttachRefusal.parked.message, "This session is parked. Resume it first.")
        expectEqual(AttachRefusal.waitingForID.message, "Waiting for the session ID.")
        expectEqual(
            AttachRefusal.claudeNotFound.message,
            "Bifrost can't find Claude Code. Install it, then open Bifrost again.")
    }
}
