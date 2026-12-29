import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

// The rules of the Event log panel (docs/behaviour/panels.md, The Event log panel): the filter,
// the texts of a row and its details, the session labels and the options of the last menu.

private func entry(
    _ seq: Int, _ session: String = "s1", name: HookEventName = .stop, tool: String? = nil
) -> LogEntry {
    LogEntry(seq: seq, at: seq, sessionId: session, name: name, tool: tool)
}

private func notice(_ seq: Int, _ text: String) -> LogEntry {
    LogEntry(seq: seq, at: seq, notice: text)
}

@Suite("event log view")
struct LogViewTests {
    // One of each: an event, a line, a warning from GitHub, an error from GitHub about a pull
    // request and an error of a session.
    private static let all: [LogEntry] = {
        var log = EventLog()
        _ = log.append([HookEvent(.preToolUse, "s1", at: 1, toolName: "Bash")])
        _ = log.line("Merged.", at: 2, from: .github)
        let refresh = LogTask(.github, "Checking GitHub")
        _ = log.record(
            LogRecord(
                refresh, .warning, fault: .outside, "Bifrost couldn't check GitHub.",
                why: "GitHub didn't answer in time."), at: 3)
        _ = log.record(
            LogRecord(
                LogTask(.github, "Approving", about: .pr("a/b#7")), fault: .outside,
                "GitHub didn't take the approval of a/b#7.", detail: "Resource not accessible"),
            at: 4)
        _ = log.append([HookEvent(.stopFailure, "s1", at: 5, reason: "rate_limit")])
        return log.entries
    }()

    private static let filters: [(LogFilter, [Int])] = [
        (LogFilter(level: .everything), [1, 2, 3, 4, 5]),
        (LogFilter(), [3, 4, 5]),
        (LogFilter(level: .errors), [4, 5]),
        (LogFilter(level: .activity), [5]),
        (LogFilter(level: .activity, search: "error usage"), [5]),
        (LogFilter(level: .activity, search: "turn ended"), []),
        (LogFilter(level: .errors, source: .github), [4]),
        (LogFilter(level: .everything, source: .github), [2, 3, 4]),
        (LogFilter(level: .everything, about: .session("s1")), [1, 5]),
        (LogFilter(level: .everything, about: .pr("a/b#7")), [4]),
        (LogFilter(level: .everything, search: "ANSWER github"), [3]),
        (LogFilter(level: .everything, search: "accessible"), [4]),
        (LogFilter(level: .everything, search: "alpha"), [1, 5]),
        (LogFilter(level: .errors, search: "merged"), []),
    ]

    // Which kind, where from, what about and the search all have to fit.
    @Test(arguments: filters)
    func theFilterKeepsWhatFitsAllOfIt(_ filter: LogFilter, _ kept: [Int]) {
        expectEqual(filter.apply(to: Self.all, names: ["s1": "alpha"]).map(\.seq), kept)
    }

    // A row says how bad it is, how often it happened, and when it's over.
    @Test func theRowOfARecordHasItsMarkAndItsCount() {
        var log = EventLog()
        let task = LogTask(.github, "Checking GitHub")
        let record = LogRecord(task, .warning, fault: .outside, "Bifrost couldn't check GitHub.")
        #expect(LogView.row(log.record(record, at: 1), names: [:]).count == nil)
        let twice = LogView.row(log.record(record, at: 2), names: [:])
        #expect(twice.mark == .warning && twice.count == "2×")
        let over = log.worked(task, at: 3)
        expectEqual(over.map { LogView.row($0, names: [:]).mark }, [.over])
    }

    // The details and their copy have all that Bifrost knows, and nothing for what it doesn't.
    @Test func theDetailsSayWhatIsKnown() throws {
        var log = EventLog()
        let zone = try #require(TimeZone(identifier: "Europe/London"))
        let task = LogTask(.github, "Approving", about: .pr("a/b#7"))
        let record = LogRecord(
            task, fault: .outside, "GitHub didn't take the approval of a/b#7.",
            why: "You can't approve it.", next: "Ask somebody else.", detail: "gh: 422")
        // 14:00 and 14:05 on 1 July 2026, in London.
        let first = 1_782_910_800_000
        _ = log.record(record, at: first)
        let twice = log.record(record, at: first + 300_000)
        expectEqual(
            LogDetail(twice, names: [:], now: first, zone: zone).copied,
            """
            GitHub didn't take the approval of a/b#7.
            Why: You can't approve it.
            What to do: Ask somebody else.
            What failed: Outside Bifrost
            While: Approving
            When: 2 times, first 14:00, last 14:05
            From: GitHub and pull requests, a/b#7
            It said: gh: 422
            """)
        let over = try #require(log.worked(task, at: first + 600_000).first)
        let lines = LogDetail(over, names: [:], now: first, zone: zone).lines
        #expect(lines.contains { $0.text.hasSuffix("last 14:05. Worked again 14:10") })
        let event = entry(1, name: .postToolUse, tool: "Bash")
        expectEqual(
            LogDetail(event, names: ["s1": "alpha"], now: 1, zone: zone).lines.map(\.label),
            [nil, "When", "From"])
    }

    // The agent has its name where it works on a pull request, and nowhere else.
    @Test(arguments: [(LogSubject.pr("a/b#7"), "Huginn"), (.session("s1"), "Agent")])
    func theAgentOfAPullRequestGoesByItsName(_ about: LogSubject, _ name: String) {
        var log = EventLog()
        let task = LogTask(.github, "Reviewing", about: about)
        let entry = log.record(LogRecord(task, fault: .agent, "It failed."), at: 1)
        let lines = LogDetail(entry, names: [:], now: 1).lines
        expectEqual(lines.first { $0.label == "What failed" }?.text, name)
    }

    // Under Activity a session goes by the words of the Overview, and what isn't about what it did
    // isn't there.
    @Test func activityHasItsOwnWords() {
        let shown = [
            entry(1), entry(2, name: .preToolUse, tool: "AskUserQuestion"),
            entry(3, name: .permissionRequest, tool: "Bash"),
            entry(4, name: .permissionRequest, tool: "mcp__tickets__create_ticket"),
            entry(5, name: .permissionRequest), entry(6, name: .preToolUse, tool: "Bash"),
            entry(7, name: .turnAborted), notice(8, "Merged."),
        ].map(LogView.activity)
        expectEqual(
            shown,
            [
                "New response", "Question", "Requires approval, Command",
                "Requires approval, tickets create ticket", "Requires approval", nil, nil, nil,
            ])
        let names = ["s1": "alpha"]
        expectEqual(
            LogView.copied(entry(7), names: names, under: .activity),
            "\(TimeText.clockMs(7))  alpha  New response")
        var log = EventLog()
        let failed = log.append([HookEvent(.stopFailure, "s1", at: 5, reason: "rate_limit")])
        expectEqual(
            failed.map { LogView.row($0, names: names, under: .activity) },
            [
                LogRow(
                    mark: .error, session: "alpha", text: "Error, You've reached a usage limit.")
            ])
        // Its details still say all of it. A failure of Bifrost isn't one of the session.
        expectEqual(
            LogDetail(failed[0], names: names, under: .activity, now: 5).lines.first?.text,
            "The agent's turn ended with an error.")
        let own = LogRecord(
            LogTask(.sessions, "Showing a session's chat", about: .session("s1")),
            fault: .bifrost, "It didn't show.")
        #expect(LogView.activity(log.record(own, at: 6)) == nil)
    }

    @Test func aCopiedLineHasItsTimeItsSessionAndItsText() {
        let time = TimeText.clockMs(7)
        expectEqual(
            LogView.copied(entry(7, name: .postToolUse, tool: "Bash"), names: ["s1": "alpha"]),
            "\(time)  alpha  PostToolUse (Bash)")
        expectEqual(LogView.copied(notice(7, "Hello."), names: [:]), "\(time)  Hello.")
    }

    @Test func theTextOfAnEventIsItsNameThenItsToolInBrackets() {
        expectEqual(
            LogView.text(entry(1, name: .preToolUse, tool: "AskUserQuestion")),
            "PreToolUse (AskUserQuestion)")
        expectEqual(LogView.text(entry(1)), "Stop")
    }

    @Test func theTextOfANoticeIsItsPlainText() {
        expectEqual(LogView.text(notice(1, "Allow it.")), "Allow it.")
    }

    @Test func aRowHasItsSessionAndItsText() {
        let names = ["aaaaaaaa-1111": "zeta"]
        expectEqual(
            LogView.row(entry(1, "aaaaaaaa-1111", name: .postToolUse, tool: "Bash"), names: names),
            LogRow(session: "zeta", text: "PostToolUse (Bash)"))
        expectEqual(
            LogView.row(notice(1, "Merged."), names: names),
            LogRow(session: nil, text: "Merged."))
    }

    @Test func theSessionLabelIsTheRowNameElseTheFirst8CharactersOfTheID() {
        let names = ["aaaaaaaa-1111": "zeta", "bbbbbbbb-2222": ""]
        expectEqual(LogView.sessionLabel("aaaaaaaa-1111", names: names), "zeta")
        expectEqual(LogView.sessionLabel("gone1234-5678", names: names), "gone1234")
        expectEqual(LogView.sessionLabel("bbbbbbbb-2222", names: names), "bbbbbbbb")
        expectEqual(LogView.sessionLabel("short", names: names), "short")
    }

    // A name gets the clean, the mask and the cut of the texts of the log, so a label never
    // shows a hidden character or a token.
    @Test func theNamesAreSafeToShow() {
        let token = "ghp_" + String(repeating: "A", count: 24)
        let rows = [
            SessionRow.test(sessionId: "s1", name: "ze\u{202E}ta\u{2060}"),
            SessionRow.test(sessionId: "s2", name: "\u{200B}\u{2066}\u{AD}"),
            SessionRow.test(sessionId: "s3", name: "bot \(token)"),
            SessionRow.test(sessionId: "s4", name: "a\nb"),
            SessionRow.test(sessionId: "s5", name: String(repeating: "n", count: 600)),
        ]
        var known: [String: String] = [:]
        let names = LogView.names(rows, known: &known)
        expectEqual(names["s1"], "zeta")
        expectEqual(names["s3"], "bot ***")
        expectEqual(names["s4"], "a b")
        expectEqual(names["s5"]?.count, SafeLogText.max)
        expectEqual(LogView.sessionLabel("s1", names: names), "zeta")
        // A name of hidden characters only is no name.
        expectEqual(LogView.sessionLabel("s2", names: names), "s2")
        // The short ID is 8 Characters that show.
        expectEqual(LogView.sessionLabel("ab\u{202E}cdefghij", names: [:]), "abcdefgh")
    }

    // The names come from the rows in their one place. The first row of an ID wins.
    @Test func theNamesAreTheNamesOfTheRowsByRowID() {
        let rows = [
            SessionRow.test(sessionId: "s1", name: "alpha"),
            SessionRow.test(sessionId: "s2", name: "beta"),
            SessionRow.test(sessionId: "s1", name: "other"),
        ]
        var known: [String: String] = [:]
        expectEqual(LogView.names(rows, known: &known), ["s1": "alpha", "s2": "beta"])
    }

    // known keeps the safe form of each name of the last rows, and only of those.
    @Test func knownHoldsTheSafeFormOfEachNameOfTheLastRows() {
        let token = "ghp_" + String(repeating: "A", count: 24)
        var known: [String: String] = [:]
        _ = LogView.names(
            [SessionRow.test(sessionId: "s1", name: "x \(token)"), .test(sessionId: "s2")],
            known: &known)
        expectEqual(known, ["x \(token)": "x ***", "alpha": "alpha"])
        // A value in known is the safe form that the next call uses.
        known["alpha"] = "kept"
        let names = LogView.names([.test(sessionId: "s2"), .test(sessionId: "s3")], known: &known)
        expectEqual(names, ["s2": "kept", "s3": "kept"])
        expectEqual(known, ["alpha": "kept"])
    }

    @Test func theOptionsAreTheSessionsThenThePullRequests() {
        let names = ["aaaaaaaa-1111": "zeta"]
        let options = LogView.options(
            [
                LogEntry(seq: 1, at: 1, notice: "Merged.", from: .github, about: .pr("a/b#7")),
                entry(2, "aaaaaaaa-1111"), entry(3, "gone1234-5678"), entry(4, "aaaaaaaa-1111"),
                notice(5, "A notice."),
            ], names: names)
        expectEqual(
            options,
            [
                LogOption(.session("gone1234-5678"), label: "gone1234"),
                LogOption(.session("aaaaaaaa-1111"), label: "zeta"),
                LogOption(.pr("a/b#7"), label: "a/b#7"),
            ])
    }

    // The order is the English order of the labels: case and accents count less than letters.
    @Test func theOptionsAreInTheOrderOfTheirLabels() {
        let names = [
            "1": "beta", "2": "Alpha", "3": "émile", "4": "Gamma", "5": "beta", "6": "zeta",
        ]
        let options = LogView.options(
            ["5", "4", "3", "2", "1", "6"].enumerated().map { entry($0.offset, $0.element) },
            names: names)
        expectEqual(options.map(\.label), ["Alpha", "beta", "beta", "émile", "Gamma", "zeta"])
        // Two equal labels keep the order of their first entry.
        expectEqual(
            options.map(\.about), ["2", "5", "1", "3", "4", "6"].map { LogSubject.session($0) })
    }
}
