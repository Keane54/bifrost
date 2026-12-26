import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import BifrostSessions

// The edge cases of the small rules of the registry. Each case is a short input with its result.
// The cases come from the real edge cases of the rules: hidden characters, the length limit,
// the forms of an ID, the shape of a worktree path, the forms of a HEAD file and of a model ID.

// MARK: - Local names

enum AliasResult: Equatable, CustomStringConvertible {
    case name(String)
    case refused(AliasRefusal)

    var description: String {
        switch self {
        case .name(let text): "name \(text.debugDescription)"
        case .refused(let reason): "refused \(reason)"
        }
    }
}

private func aliasResult(_ text: String) -> AliasResult {
    do throws(AliasRefusal) {
        return .name(try cleanAlias(text))
    } catch {
        return .refused(error)
    }
}

@Suite("the local name of a session")
struct LocalNameEdgeTests {
    @Test(
        "a name is trimmed and kept",
        arguments: [
            ("Work", "Work"),
            (" Work ", "Work"),
            ("\t Work \n", "Work"),
            ("a b", "a b"),
            ("é", "é"),
            ("😀", "😀"),
            // White space goes at the edges and stays inside. TextRuleTests checks each white
            // space Character at the edges.
            ("a\u{A0}b", "a\u{A0}b"),
            // An empty name is valid: it means no local name.
            ("", ""),
            ("   ", ""),
            ("\u{3000}\u{A0}", ""),
        ])
    func kept(text: String, expected: String) {
        expectEqual(aliasResult(text), .name(expected))
    }

    @Test(
        "a control or hidden character inside a name refuses the name",
        arguments: [
            "a\u{0}b", "a\u{1B}b", "a\tb", "a\nb", "a\rb", "a\u{1F}b",
            "a\u{7F}b", "a\u{80}b", "a\u{9F}b", "\u{1B}" + String(repeating: "x", count: 70),
            // Zero-width characters: U+200B to U+200F.
            "a\u{200B}b", "a\u{200C}b", "a\u{200D}b", "a\u{200E}b", "a\u{200F}b",
            // The bidi controls: U+202A to U+202E and U+2066 to U+2069.
            "a\u{202A}b", "a\u{202B}b", "a\u{202C}b", "a\u{202D}b", "a\u{202E}b",
            "a\u{2066}b", "a\u{2067}b", "a\u{2068}b", "a\u{2069}b",
            // The Arabic letter mark, a bidi control.
            "a\u{061C}b",
            "a\u{FEFF}b",
        ])
    func hidden(text: String) {
        expectEqual(aliasResult(text), .refused(.control))
    }

    // U+200B and U+FEFF are not white space for the trim. A trim that removes them would accept
    // the name (a bug of the port that the first checks missed).
    @Test(
        arguments: [
            "\u{200B}Work", "Work\u{200B}", "\u{200B}", "\u{FEFF}Work", "\u{202E}Work",
            "Work\u{2066}",
        ])
    func hiddenAtTheEdge(text: String) {
        expectEqual(aliasResult(text), .refused(.control))
    }

    // The limit of 64 Characters counts after the trim. TextRuleTests checks the limit with
    // emoji and combined letters.
    @Test func theLimitCountsAfterTheTrim() {
        let x64 = String(repeating: "x", count: 64)
        expectEqual(aliasResult(" \(x64) "), .name(x64))
        expectEqual(aliasResult(x64 + "x"), .refused(.tooLong))
    }

    @Test
    func hiddenBeforeLength() {
        expectEqual(
            aliasResult(String(repeating: "x", count: 70) + "\u{200B}x"), .refused(.control))
    }
}


// MARK: - Worktrees

private func root(_ worktree: String, _ repo: String) -> WorktreeRoot {
    WorktreeRoot(worktree: worktree, repo: repo)
}

@Suite("worktree paths")
struct WorktreePathEdgeTests {
    @Test(
        "a folder in the worktrees folder gives the root, also from a subfolder",
        arguments: [
            ("/r/.claude/worktrees/w1", root("/r/.claude/worktrees/w1", "/r")),
            ("/r/.claude/worktrees/w1/", root("/r/.claude/worktrees/w1", "/r")),
            ("/r/.claude/worktrees/w1/src", root("/r/.claude/worktrees/w1", "/r")),
            ("/r/.claude/worktrees/w1/src/a b", root("/r/.claude/worktrees/w1", "/r")),
            ("/a b/.claude/worktrees/n/src", root("/a b/.claude/worktrees/n", "/a b")),
            ("/é/x/.claude/worktrees/n", root("/é/x/.claude/worktrees/n", "/é/x")),
            ("/.claude/.claude/worktrees/n", root("/.claude/.claude/worktrees/n", "/.claude")),
            // The first mark gives the repo, so a worktree name can be "worktrees".
            ("//r/.claude/worktrees/worktrees", root("//r/.claude/worktrees/worktrees", "//r")),
            (
                "/r/worktrees/.claude/worktrees/n",
                root("/r/worktrees/.claude/worktrees/n", "/r/worktrees")
            ),
            ("/r//x/.claude/worktrees/n", root("/r//x/.claude/worktrees/n", "/r//x")),
        ])
    func found(cwd: String, expected: WorktreeRoot) {
        expectEqual(WorktreeRoot(cwd: cwd), expected)
    }

    @Test(
        "a path that is not in a worktree gives nothing",
        arguments: [
            "", "/", "/r", "/r/w1", "/r/src", "/.claude/worktrees/n", "/.claude/worktrees/n/",
            // No name after the mark.
            "/r/.claude/worktrees", "/r/.claude/worktrees/", "/w1//.claude/worktrees/",
            // A relative path.
            "r/.claude/worktrees/n", ".claude/worktrees/n", "worktrees", "a b",
            // A "." or ".." segment, also when the rest is a worktree.
            "/r/../.claude/worktrees/n", "/é/../.claude/worktrees/n/src",
            "/r/./.claude/worktrees/n", "/r/.claude/worktrees/n/..", "/r/.claude/worktrees/..",
            "/../r/../w2", "/.",
        ])
    func notFound(cwd: String) {
        #expect(WorktreeRoot(cwd: cwd) == nil)
    }

    @Test func theRepoPathRemovesTheTrailingSlashesAndTheWorktreeTail() {
        expectEqual(repoPath("/a/b///"), "/a/b")
        expectEqual(repoPath("/a/.claude/worktrees/x/"), "/a")
        expectEqual(repoPath("/a/.claude/worktrees/x/.claude/worktrees/y"), "/a")
        // A worktree path needs a worktree name.
        expectEqual(repoPath("/a/.claude/worktrees/"), "/a/.claude/worktrees")
        expectEqual(repoPath("/a/.claude/worktree/x"), "/a/.claude/worktree/x")
        // A line break in the part after the worktree name keeps the whole path, and a line
        // break in the worktree name does not.
        expectEqual(repoPath("/a/.claude/worktrees/x/b\nc"), "/a/.claude/worktrees/x/b\nc")
        expectEqual(repoPath("/a/.claude/worktrees/x\ny"), "/a")
        expectEqual(repoPath("/"), "")
    }

    @Test(arguments: [
            // (cwd, stored worktree, result)
            ("/r/.claude/worktrees/w1/src", nil, "/r/.claude/worktrees/w1"),
            ("/r/.claude/worktrees/w1", "/r/.claude/worktrees/w2", "/r/.claude/worktrees/w1"),
            ("/p", "/r/.claude/worktrees/w2", "/r/.claude/worktrees/w2"),
            ("", "/r/.claude/worktrees/w2/src", "/r/.claude/worktrees/w2"),
            ("/p", nil, nil),
            ("/p", "", nil),
            ("/p", "/r", nil),
            ("/p", "/r/.claude/worktrees/", nil),
            ("/p", "r/.claude/worktrees/w2", nil),
            ("/p", "/r/../.claude/worktrees/w2", nil),
        ] as [(String, String?, String?)])
    func ofARow(cwd: String, stored: String?, expected: String?) {
        expectEqual(WorktreeRoot(cwd: cwd, stored: stored)?.worktree, expected)
    }
}

// MARK: - Polls

@Suite("the poll interval")
struct PollIntervalEdgeTests {
    @Test(
        "a visible window keeps the interval",
        arguments: [0, 1000, 2000, 14_999, 15_000, 15_001, 30_000])
    func visible(ms: Int) {
        expectEqual(
            RegistryTiming.pollInterval(.milliseconds(ms), visible: true), .milliseconds(ms))
    }

    @Test(
        "a window that is not visible waits at least 15 s",
        arguments: [
            (0, 15_000), (1000, 15_000), (2000, 15_000), (14_999, 15_000), (15_000, 15_000),
            (15_001, 15_001), (30_000, 30_000),
        ])
    func hidden(ms: Int, expected: Int) {
        expectEqual(
            RegistryTiming.pollInterval(.milliseconds(ms), visible: false),
            .milliseconds(expected))
    }
}

// MARK: - Model names

@Suite("the display name of a model")
struct ModelNameEdgeTests {
    @Test(
        "a model ID of a known family shows as a name",
        arguments: [
            ("claude-opus-5-5", "Opus 5.5"), ("claude-opus-4-7", "Opus 4.7"),
            ("claude-sonnet-4", "Sonnet 4"), ("claude-haiku-5", "Haiku 5"),
            ("claude-fable-5-1", "Fable 5.1"), ("claude-opus-10", "Opus 10"),
            ("claude-opus-4-12", "Opus 4.12"),
            ("claude-opus-4-7[1m]", "Opus 4.7 (1M context)"),
            ("claude-sonnet-4[1m]", "Sonnet 4 (1M context)"),
            // A date of 8 digits at the end goes.
            ("claude-haiku-4-5-20251001", "Haiku 4.5"),
            ("claude-opus-4-20250514", "Opus 4"),
            ("claude-opus-4-20250514[1m]", "Opus 4 (1M context)"),
            ("claude-opus-4-1-20250514[1m]", "Opus 4.1 (1M context)"),
        ])
    func known(id: String, expected: String) {
        expectEqual(modelName(id), expected)
    }

    @Test(
        "an ID of another form stays as it is",
        arguments: [
            "", "gpt", "claude-gpt-4", "claude-opus", "claude-opus-", "claude-opus5",
            "Claude-opus-5-5", "claude-Opus-5-5", "x-claude-opus-5-5", "claude-opus-5-5 ",
            "claude-opus-5-5\n", "claude-opus-5-5\r",
            // A minor version has 1 or 2 digits, a date has 8.
            "claude-opus-5-123", "claude-opus-5-2025051", "claude-opus-5-202505141",
            "claude-opus-5-5-2025051", "claude-opus-5a", "claude-opus-5-5a",
            // The bracket is [1m] in lower case only.
            "claude-opus-5-5[1M]", "claude-opus-5-5[2m]", "claude-opus-5-5[1m] ",
            "claude-opus-5-5[1m]x",
            // The digits are ASCII digits only.
            "claude-opus-\u{663}", "claude-opus-4-\u{663}", "claude-opus-\u{663}-1",
            "claude-opus_5-1", "claude-opus--5",
        ])
    func other(id: String) {
        expectEqual(modelName(id), id)
    }
}

// MARK: - The terminal app

@Suite("the terminal app of a process")
struct TerminalAppEdgeTests {
    private static let warp = TerminalApp(name: "Warp", bundle: "/Applications/Warp.app")
    private static let table: ProcessTable = [
        2: ProcessEntry(ppid: 1, comm: "/Applications/Warp.app/Contents/MacOS/stable"),
        3: ProcessEntry(ppid: 2, comm: "-zsh"),
        4: ProcessEntry(ppid: 3, comm: "claude"),
        5: ProcessEntry(ppid: 9, comm: "claude"),
        6: ProcessEntry(ppid: 6, comm: "claude"),
        7: ProcessEntry(ppid: 8, comm: "a"),
        8: ProcessEntry(ppid: 7, comm: "b"),
        10: ProcessEntry(ppid: 1, comm: "a.app"),
        11: ProcessEntry(ppid: 1, comm: ".app/"),
        12: ProcessEntry(ppid: 1, comm: "/A/x.app/"),
        13: ProcessEntry(ppid: 1, comm: "/B.app/C.app/D"),
        14: ProcessEntry(ppid: 0, comm: "/Applications/Warp.app/x"),
        15: ProcessEntry(ppid: 14, comm: "claude"),
        16: ProcessEntry(ppid: -1, comm: "claude"),
    ]

    @Test(
        "the walk gives the first app of the parent chain",
        arguments: [
            (pid_t(4), TerminalApp?.some(warp)), (3, .some(warp)), (2, .some(warp)),
            (12, .some(TerminalApp(name: "x", bundle: "/A/x.app"))),
            // The first process in an app bundle gives the app, so the outer one wins.
            (13, .some(TerminalApp(name: "B", bundle: "/B.app"))),
            (11, .some(TerminalApp(name: "", bundle: ".app"))),
            (15, .some(warp)),
        ])
    func found(pid: pid_t, expected: TerminalApp?) {
        expectEqual(Self.table.terminalApp(of: pid), expected)
    }

    @Test(
        "the walk gives nothing with no app, a missing PID, PID 1 or less, or a loop",
        arguments: [
            pid_t(5),  // the parent is not in the table
            6,  // a process that is its own parent
            7,  // a loop of two processes
            10,  // ".app" with no slash after it is not a bundle
            16,  // a negative parent PID
            1, 0, -1, 99,
        ])
    func notFound(pid: pid_t) {
        #expect(Self.table.terminalApp(of: pid) == nil)
    }

    @Test("the walk stops after 64 processes")
    func steps() {
        // A chain from PID 2 to PID 200 with the app at the top. The 64th process is PID 137.
        var chain: ProcessTable = [200: ProcessEntry(ppid: 1, comm: "/Applications/Warp.app/x")]
        for pid: pid_t in 2..<200 { chain[pid] = ProcessEntry(ppid: pid + 1, comm: "sh") }
        expectEqual(chain.terminalApp(of: 137), Self.warp)
        #expect(chain.terminalApp(of: 136) == nil)
    }
}

// MARK: - The wall time

@Suite("the wall time in milliseconds")
struct WallTimeEdgeTests {
    // A part of a millisecond goes, also near the next millisecond and before 1970.
    @Test(
        arguments: [(1.0, 1000), (1.0009, 1000), (1.9999, 1999), (0, 0), (-0.0005, -1)]
            as [(Double, Int)])
    func theMillisecondsRoundDown(seconds: Double, expected: Int) {
        expectEqual(Date(timeIntervalSince1970: seconds).millisecondsSince1970, expected)
    }
}
