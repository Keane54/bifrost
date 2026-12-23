// Whether a fix was really tested (docs/behaviour/reviews.md, "Was the fix tested").
import BifrostFoundation
import Foundation
import Testing

@testable import BifrostReviews

@Suite("whether a fix was tested")
struct ChecksProofTests {
    static let home = "/Users/me"
    static let marker = "input-abc.json"

    static func proof(
        _ state: ChecksState?, _ record: RoundRecord?, missed: [ChecksClaim.Missed] = [],
        access: RoundAccess = RoundAccess()
    ) -> ChecksProof {
        ChecksClaim(state: state, missed: missed).proof(record, access: access, home: home)
    }

    // The record decides. The session's own word only ever makes the answer weaker, and "blocked"
    // doesn't hide a check that failed.
    @Test func theRecordCountsForMore() {
        let passed = ChecksProof.passed(["npm test"])
        let failed = ChecksProof.failed(["npm test"])
        let states: [ChecksState?] = [.passed, .failed, .blocked, ChecksState.none, nil]
        for state in states {
            func proof(_ checks: ChecksProof) -> ChecksProof {
                Self.proof(state, RoundRecord(checks: checks))
            }
            let isBlocked = state == .blocked
            #expect(proof(failed) == failed)
            let weaker: ChecksProof = isBlocked ? .couldNotRun : .unclear
            #expect(proof(passed) == (state == .passed ? passed : weaker))
            #expect(proof(.notTried) == (isBlocked ? .couldNotRun : .notTried))
            #expect(proof(.unclear) == weaker)
            #expect(Self.proof(state, nil) == weaker)
        }
    }

    // A closed folder or tool that the session doesn't name makes any result doubtful. A failure
    // next to a check that's listed stays a failure.
    @Test func aRefusalIsNeverAPassOrAFailure() {
        let foo = RefusedPlace("/Users/me/.foo", .closed)
        let missed = [ChecksClaim.Missed("make test", path: "/Users/me/.foo/a")]
        let failed = RoundRecord(places: [foo], checks: .failed(["npm test"]))
        let passed = ChecksProof.passed(["npm test"])
        #expect(Self.proof(.passed, RoundRecord(places: [foo], checks: passed)) == .couldNotRun)
        #expect(Self.proof(.passed, RoundRecord(checks: passed), missed: missed) == .couldNotRun)
        #expect(Self.proof(.failed, failed) == .couldNotRun)
        #expect(Self.proof(.blocked, failed, missed: missed) == .failed(["npm test"]))
        let access = RoundAccess(closedTools: [ClosedTool(name: "npm", folder: "/Users/me/tools")])
        #expect(
            Self.proof(.passed, RoundRecord(others: ["npm"], checks: passed), access: access)
                == .couldNotRun)
    }

    // Only a command that runs something of the project is a check.
    @Test(arguments: [
        "git status && git diff", "node --version", "ls -la; cat package.json", "npm ls",
        "cd /x && grep -r \"npm test\" .", "node -e 'console.log(1)'", "npm install", "(cd a; ls)",
        "FOO=1 git log", "/usr/bin/which node", "echo \"a && npm test\"",
    ])
    func aLookIsNoCheck(text: String) {
        #expect(!CheckCommand(text).isCheck)
    }

    // An exit code says something only when nothing else can have given it.
    @Test(arguments: [
        ("npm test", true, true), ("cd a && CI=1 npm test 2>&1", true, true),
        ("npm run lint && npm test", true, false), ("npm test && git status", false, false),
        ("npm test > out.txt", true, true), ("(cd a && make test)", true, true),
        ("npm test\n", true, true), ("# Don't stop\nnpm test", true, true),
        ("cd a 2>/dev/null && npm test", true, false), ("ls && npm test", true, false),
        ("set -o pipefail; npm test | tail -5", false, false),
        ("npm test && grep x a.txt", false, false), ("cd a; npm test", false, false),
        ("npm test; echo \"exit=$?\"", false, false), ("npm test | tail -5", false, false),
        ("npm test || true", false, false), ("npm test &", false, false),
        ("npm test\nls", false, false), ("bash -c 'npm test; ls'", false, false),
        ("if npm test; then ls; fi", false, false), ("cat > a <<'X'\nX", false, false),
        ("npm test 'a", false, false),
    ])
    func whatAnExitCodeShows(text: String, pass: Bool, failure: Bool) {
        let command = CheckCommand(text)
        #expect(command.isCheck)
        #expect(command.showsPass == pass && command.showsFailure == failure)
    }

    // The lines of a record as Claude Code writes them. The worktree is /w, and its last change was
    // at 10:00:00.
    static let secret = "ghp_" + String(repeating: "a", count: 36)

    static func use(
        _ name: String, _ input: JSONValue, id: String = "1", in folder: JSONValue = "/w"
    ) -> JSONValue {
        [
            "type": "assistant", "cwd": folder,
            "message": [
                "content": [
                    ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
                ]
            ],
        ]
    }

    static func result(
        _ text: String, isError: JSONValue? = false, id: String = "1", at time: String = "10:00:05"
    ) -> JSONValue {
        var block: [String: JSONValue] = [
            "type": "tool_result", "tool_use_id": .string(id), "content": .string(text),
        ]
        if let isError { block["is_error"] = isError }
        return [
            "type": "user", "timestamp": .string("2026-12-22T\(time).000Z"),
            "message": ["content": [.object(block)]],
        ]
    }

    static func run(
        _ command: String, _ output: String = "ok", isError: JSONValue? = false,
        in folder: JSONValue = "/w", at time: String = "10:00:05", background: Bool = false
    ) -> [JSONValue] {
        var input: [String: JSONValue] = ["command": .string(command)]
        if background { input["run_in_background"] = true }
        let id = "\(command) \(folder)"
        return [
            use("Bash", .object(input), id: id, in: folder),
            result(output, isError: isError, id: id, at: time),
        ]
    }

    static func failure(_ command: String, _ text: String = "Exit code 1\nno") -> [JSONValue] {
        run(command, text, isError: true)
    }

    static let ownResult = [use("Write", ["file_path": "/x/io/7/result-abc.json"], id: "own")]

    static func checks(
        _ lines: [JSONValue], wrote: [JSONValue] = ownResult, extra: String = "",
        changed: Date? = try? Date("2026-12-22T10:00:00Z", strategy: .iso8601)
    ) -> ChecksProof? {
        let prompt: JSONValue = ["type": "user", "message": ["content": .string(marker)]]
        let text = ([prompt] + lines + wrote).map {
            String(decoding: (try? JSONEncoder().encode($0)) ?? Data(), as: UTF8.self)
        }.joined(separator: "\n")
        return RoundRecord(
            text + extra, marker: marker, access: RoundAccess(), home: home,
            fix: CheckedFix(
                worktree: "/w", changed: changed,
                outgoing: OutgoingCheck(environment: [:], homes: [home])),
            exists: { _ in false }
        )?.checks
    }

    @Test func howTheLastRunEnded() {
        #expect(Self.checks([]) == .notTried)
        #expect(Self.checks(Self.run("git status")) == .notTried)
        #expect(Self.checks(Self.run("npm test")) == .passed(["npm test"]))
        let failed = Self.failure("npm test")
        #expect(Self.checks(failed) == .failed(["npm test"]))
        #expect(Self.checks(failed + Self.run("npm test")) == .passed(["npm test"]))
        #expect(Self.checks(failed + Self.run("npm run lint")) == .failed(["npm test"]))
        #expect(
            Self.checks(Self.run("npm test") + Self.run("npm run lint"))
                == .passed(["npm test", "npm run lint"]))
        #expect(Self.checks(Self.run("npm test") + Self.run("make; ls")) == .unclear)
        #expect(Self.checks([Self.use("Bash", ["command": "npm test"])]) == .unclear)
        #expect(Self.checks(Self.run("npm test", background: true)) == .unclear)
        let moved = "Command running in background with ID: a"
        #expect(Self.checks(Self.run("npm test", moved)) == .unclear)
    }

    // A program that isn't there or can't start, a folder that isn't there, a refusal by name and
    // one by the sandbox: the check didn't get to say anything about the code.
    @Test(arguments: [
        "Exit code 127\nzsh: command not found: jest", "Exit code 126\npermission denied",
        "Exit code 1\n(eval):cd:1: no such file or directory: b",
        "Exit code 1\ncat: /Users/me/.foo/a: Operation not permitted",
        "Permission to use Bash with command npm test has been denied.",
    ])
    func aCheckThatDidNotStart(output: String) {
        #expect(Self.checks(Self.failure("cd b && npm test", output)) == .couldNotRun)
    }

    // mise complains about its own state at each start, and the failure is still one of the code.
    @Test func aHarmlessRefusalHidesNoFailure() {
        let output =
            "Exit code 1\nfailed to ln -sf /Users/me/.local/state/mise/a: Operation not permitted"
        #expect(Self.checks(Self.failure("npm test", output)) == .failed(["npm test"]))
    }

    // Without a network or without access a check can fail for that alone, but a real failure can
    // print the same line, so nobody can tell.
    @Test(arguments: [
        "Connection blocked by network allowlist", "CONNECT tunnel failed, response 403",
        "curl: (6) Could not resolve host: example.com", "dial tcp: network is unreachable",
        "listen: Operation not permitted", "getaddrinfo ENOTFOUND example.com",
        "getaddrinfo EAI_AGAIN example.com", "Error: listen EPERM: 127.0.0.1:3000",
    ])
    func aFailureWithoutAccessIsUnclear(line: String) {
        let output = "Exit code 1\n1 test failed\n\(line)"
        #expect(Self.checks(Self.failure("npm test", output)) == .unclear)
        let real = Self.failure("npm test", output) + Self.failure("make test")
        #expect(Self.checks(real) == .failed(["make test"]))
    }

    // A change after the check ended, by whatever means, and a change by a tool.
    @Test func aChangeAfterTheCheckCounts() {
        let passed = Self.run("npm test")
        #expect(Self.checks(Self.run("npm test", at: "09:59:59")) == .unclear)
        #expect(Self.checks(passed, changed: nil) == .unclear)
        for tool in ["Edit", "Write", "NotebookEdit", "SomeNewTool"] {
            let change = Self.use(tool, ["file_path": "/w/src/a.swift"], id: "2")
            #expect(Self.checks(passed + [change]) == .unclear, "\(tool)")
            #expect(Self.checks([change] + passed) == .passed(["npm test"]), "\(tool)")
        }
        let look = Self.use("Read", ["file_path": "/w/src/a.swift"], id: "2")
        #expect(Self.checks(passed + [look]) == .passed(["npm test"]))
    }

    // Another form of the record, or one that stops too early, never gives an answer.
    @Test func aRecordThatBifrostDoesNotKnow() {
        let passed = Self.run("npm test")
        #expect(Self.checks(passed, wrote: []) == .unclear)
        #expect(Self.checks([], wrote: []) == .unclear)
        #expect(Self.checks(passed, extra: "\n{\"tool_use\": ") == .unclear)
        #expect(Self.checks([Self.use("SomeNewTool", [:])]) == .unclear)
        #expect(Self.checks(Self.run("ls | xargs npm test")) == .unclear)
        for isError in [nil, .null, "false", true] as [JSONValue?] {
            #expect(Self.checks(Self.run("npm test", isError: isError)) == .unclear)
        }
        #expect(Self.checks(Self.run("npm test", "Exit code 1\nno")) == .unclear)
        #expect(Self.checks(Self.run("npm test", at: "soon")) == .unclear)
    }

    // The card names the command, and the folder when that's another one, so a formatter or a
    // check somewhere else can be seen for what it is.
    @Test func theNameOfTheCheck() {
        #expect(
            Self.checks(Self.run("cd /w && npm test -- /w/a.js")) == .passed(["npm test -- a.js"]))
        #expect(Self.checks(Self.run("npm test", in: "/w/b")) == .passed(["npm test in b"]))
        #expect(
            Self.checks(Self.run("npm test", "Exit code 1", isError: true, in: "/w/a")
                + Self.run("npm test", in: "/w/b")) == .failed(["npm test in a"]))
        for folder in ["/other", .null] as [JSONValue] {
            #expect(Self.checks(Self.run("npm test", in: folder)) == .unclear)
        }
        let long = "npm test -- " + String(repeating: "a", count: 80)
        #expect(
            Self.checks(Self.run(long)) == .passed([String(long.prefix(57)) + "..."]))
        // A command with something private in it is never shown, also when the cut would hide it.
        let hidden = [
            "TOKEN=\(Self.secret) npm test", "npm test /Users/me/a", long + Self.secret,
        ]
        for command in hidden {
            #expect(Self.checks(Self.run(command)) == .unclear)
            #expect(Self.checks(Self.failure(command)) == .failed([]))
        }
    }
}
