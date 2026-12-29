import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

// The rules of the Event log (docs/behaviour/panels.md, The Event log). Each token of a test is a
// fake that the test makes from repeated characters.

private func event(
    _ i: Int, _ name: HookEventName = .stop, session: String = "s1", tool: String? = nil,
    seq: Int? = nil
) -> HookEvent {
    HookEvent(name, session, at: 1000 + i, seq: seq, toolName: tool)
}

private let token = "ghp_" + String(repeating: "A", count: 24)

@Suite("event log")
struct EventLogTests {
    @Test func appendGivesEachEventANumberAndItsTool() {
        var log = EventLog()
        let added = log.append([
            event(1, .preToolUse, tool: "AskUserQuestion"),
            event(2, .permissionRequest, session: "s2", tool: "Bash"),
            event(3, .turnAborted),
        ])
        expectEqual(
            added,
            [
                LogEntry(
                    seq: 1, at: 1001, sessionId: "s1", name: .preToolUse,
                    tool: "AskUserQuestion"),
                LogEntry(
                    seq: 2, at: 1002, sessionId: "s2", name: .permissionRequest, tool: "Bash"),
                LogEntry(seq: 3, at: 1003, sessionId: "s1", name: .turnAborted),
            ])
        #expect(added[2].tool == nil)
        expectEqual(log.entries, added)
    }

    @Test func theNumberOfAnEntryIsTheNumberOfTheLogNotTheNumberOfTheMod() {
        var log = EventLog()
        expectEqual(log.append([event(1, seq: 77)]).map(\.seq), [1])
        expectEqual(log.append([event(2, seq: 3)]).map(\.seq), [2])
    }

    @Test func theLogKeepsTheNewest5000() {
        expectEqual(EventLog.max, 5000)
        var log = EventLog()
        _ = log.append((0..<4900).map { event($0, .postToolUse) })
        let burst = log.append((0..<300).map { event($0, .postToolUse) })
        expectEqual(burst.count, 300)
        expectEqual(log.entries.count, 5000)
        expectEqual(log.entries.first?.seq, 201)
        expectEqual(log.entries.last?.seq, 5200)
        // One event at a time, as the shell gives them.
        for i in 0..<12_000 { _ = log.append([event(i, .postToolUse)]) }
        expectEqual(log.entries.count, 5000)
        expectEqual(log.entries.first?.seq, 12_201)
        expectEqual(log.entries.last?.seq, 17_200)
        expectEqual(log.entries.map(\.seq), Array(12_201...17_200))
    }

    @Test func aLogWithASmallerMaxKeepsThatMany() {
        var log = EventLog(max: 3)
        for i in 1...7 { _ = log.append([event(i, .postToolUse)]) }
        expectEqual(log.entries.map(\.seq), [5, 6, 7])
        _ = log.line("A line.", at: 9)
        // A line of Bifrost has its own list, so it takes no place from an event.
        expectEqual(log.entries.map(\.seq), [5, 6, 7, 8])
    }

    // A busy session never pushes out why something failed: a line of Bifrost and a failed turn
    // are still there after 6,000 tool events, in their place by time.
    @Test func anErrorStaysAfter6000ToolEvents() {
        var log = EventLog()
        _ = log.append([event(1, .postToolUse)])
        let line = log.line("Reviews: The review of a/b#7 failed.", at: 5)
        let failed = log.append([
            HookEvent(.stopFailure, "s1", at: 6, reason: "overloaded \(token)")
        ])
        expectEqual(failed.map(LogView.text), ["The agent's turn ended with an error."])
        expectEqual(failed.first?.record?.detail, "overloaded ***")
        for i in 0..<6000 { _ = log.append([event(i, .postToolUse, tool: "Bash")]) }
        expectEqual(log.entries.count, 5002)
        expectEqual(Array(log.entries.prefix(2)), [line] + failed)
        let last = log.line("Later.", at: 9)
        expectEqual(log.entries.last, last)
        expectEqual(log.entries.map(\.seq), log.entries.map(\.seq).sorted())
    }

    // What a session did an hour ago is still there too, for somebody who's been away.
    @Test func whatTheSessionsDidStaysAfter6000ToolEvents() {
        var log = EventLog()
        let did = log.append([
            event(1), event(2, .preToolUse, tool: "AskUserQuestion"),
            event(3, .permissionRequest, tool: "Bash"),
        ])
        let line = log.line("Merged.", at: 4)
        for i in 0..<6000 { _ = log.append([event(i, .postToolUse, tool: "Bash")]) }
        expectEqual(log.entries.count, 5004)
        expectEqual(Array(log.entries.prefix(4)), did + [line])
        for i in 0..<2500 { _ = log.append([event(i)]) }
        expectEqual(log.entries.count, 5001 + EventLog.activityMax)
        expectEqual(log.entries.map(\.seq), log.entries.map(\.seq).sorted())
        log.clear()
        #expect(log.entries.isEmpty)
    }

    @Test func theLogKeepsTheNewest1000OfItsOwnLines() {
        var log = EventLog()
        for i in 0..<2500 { _ = log.line("Line \(i).", at: i) }
        expectEqual(log.entries.count, EventLog.keptMax)
        expectEqual(log.entries.last.map(LogView.text), "Line 2499.")
    }

    @Test func aLineShowsEachTime() {
        var log = EventLog()
        let text = "Daily update: the drafts are ready."
        expectEqual(
            log.line(text, at: 5000),
            LogEntry(seq: 1, at: 5000, notice: text))
        expectEqual(log.line(text, at: 6000).seq, 2)
        expectEqual(log.entries.count, 2)
    }

    @Test func aLineHasTheMask() {
        var log = EventLog()
        expectEqual(log.lineText("bad credentials \(token)", at: 1), "bad credentials ***")
        expectEqual(log.entries.map(LogView.text), ["bad credentials ***"])
    }

    @Test func aLineHasNoHomeFolderAndNoSignIn() {
        var log = EventLog()
        expectEqual(
            log.lineText("Kept /Users/someone/x, from https://me:pw@host/a.git.", at: 1),
            "Kept ~/x, from https://host/a.git.")
    }

    @Test func theToolOfAnEventHasTheMask() {
        var log = EventLog()
        let added = log.append([event(1, .postToolUse, tool: "mcp \(token) end")])
        expectEqual(added.first?.tool, "mcp *** end")
        expectEqual(log.entries.first?.tool, "mcp *** end")
    }

    // A text from Claude Code can hold a bidi control, which can reverse how the rest of the
    // row reads, or a line break, which breaks the row.
    @Test func theTextsOfTheLogHaveNoHiddenCharacters() {
        var log = EventLog()
        let added = log.append([
            event(1, .postToolUse, tool: "Bash\u{202E}txt.exe"),
            event(2, .postToolUse, tool: "a\u{200B}b\u{0}c\u{7F}d\u{2066}e\u{FEFF}f"),
            event(3, .postToolUse, tool: "one\ntwo\r\nthree\tfour\u{2028}five"),
        ])
        expectEqual(added.map(\.tool), ["Bashtxt.exe", "abcdef", "one two  three four five"])
        expectEqual(log.lineText("x\u{202D}y\nz", at: 1), "xy z")
    }

    // The mask comes after the clean, so an invisible character inside a token does not stop
    // it: a hidden character of the name rule or a default-ignorable character.
    @Test func aHiddenCharacterInsideATokenDoesNotStopTheMask() {
        var log = EventLog()
        let half = String(repeating: "A", count: 12)
        let splitters = [
            "\u{200B}", "\u{AD}", "\u{2060}", "\u{2062}", "\u{180E}", "\u{34F}", "\u{FE0F}",
            "\u{E0020}", "\u{3164}",
        ]
        for splitter in splitters {
            let split = "ghp_" + half + splitter + half
            expectEqual(log.append([event(1, .postToolUse, tool: split)]).first?.tool, "***")
            expectEqual(log.lineText("key \(split)", at: 1), "key ***")
        }
        let bearer = "Bearer abcdefgh\u{2060}ijklmnop"
        expectEqual(log.lineText(bearer, at: 1), "Bearer ***")
    }

    // A visible mark (a combining accent or a no-break space) shows on screen, so it stays. The
    // text then has no token of a known form.
    @Test func aVisibleMarkInsideATokenStays() {
        var log = EventLog()
        let half = String(repeating: "A", count: 12)
        expectEqual(log.lineText("ghp_\(half)\u{301}\(half)", at: 1), "ghp_\(half)\u{301}\(half)")
        expectEqual(log.lineText("ghp_\(half)\u{A0}\(half)", at: 2), "ghp_\(half)\u{A0}\(half)")
    }

    @Test func aLongTextIsCutWithAnEllipsis() {
        expectEqual(SafeLogText.max, 500)
        var log = EventLog()
        let long = String(repeating: "é", count: 600)
        let detail = log.append([event(1, .postToolUse, tool: long)]).first?.tool ?? ""
        expectEqual(detail.count, 500)
        expectEqual(detail, String(repeating: "é", count: 499) + "…")
        let exact = String(repeating: "x", count: 500)
        expectEqual(log.lineText(exact, at: 1), exact)
        expectEqual(log.lineText(exact + "y", at: 2), String(repeating: "x", count: 499) + "…")
    }

    // The cut comes after the mask, so a cut never leaves a part of a token.
    @Test func theCutNeverLeavesAPartOfAToken() {
        var log = EventLog()
        let text = String(repeating: "x", count: 480) + " " + token
        expectEqual(log.lineText(text, at: 1), String(repeating: "x", count: 480) + " ***")
    }
}

extension EventLog {
    // Add a line, and give the text of its entry.
    fileprivate mutating func lineText(_ text: String, at: Int) -> String {
        LogView.text(line(text, at: at))
    }
}
