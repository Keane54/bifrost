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

    // The four answers, and unclear when nothing can tell. The record counts for more than the
    // session's word.
    @Test func theRecordCountsForMore() {
        let runs: [ChecksProof] = [.passed, .failed, .notTried, .unclear]
        for run in runs {
            let record = RoundRecord(checks: run)
            #expect(Self.proof(.passed, record) == run)
            #expect(Self.proof(.failed, record) == (run == .notTried ? .notTried : .failed))
            #expect(Self.proof(.blocked, record) == .couldNotRun)
            #expect(Self.proof(ChecksState.none, record) == .notTried)
        }
        #expect(Self.proof(.passed, nil) == .unclear)
        #expect(Self.proof(nil, RoundRecord(checks: .passed)) == .unclear)
    }

    // A closed folder or tool makes a pass, and a failure that doesn't name it, one that couldn't
    // run. A failure next to a check that's listed stays a failure.
    @Test func aRefusalIsNeverAPassOrAFailure() {
        let foo = RefusedPlace("/Users/me/.foo", .closed)
        let missed = [ChecksClaim.Missed("make test", path: "/Users/me/.foo/a")]
        let refused = RoundRecord(places: [foo], checks: .failed)
        #expect(Self.proof(.passed, RoundRecord(places: [foo], checks: .passed)) == .couldNotRun)
        #expect(Self.proof(.passed, RoundRecord(checks: .passed), missed: missed) == .couldNotRun)
        #expect(Self.proof(.failed, refused) == .couldNotRun)
        #expect(Self.proof(.failed, refused, missed: missed) == .failed)
        let access = RoundAccess(closedTools: [ClosedTool(name: "npm", folder: "/Users/me/tools")])
        #expect(
            Self.proof(.passed, RoundRecord(others: ["npm"], checks: .passed), access: access)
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

    // A good exit code says something only when nothing after the check can hide it.
    @Test(arguments: [
        ("npm test", true, true), ("cd a && CI=1 npm test 2>&1", true, true),
        ("npm run lint && npm test", true, false), ("npm test && git status", true, false),
        ("npm test > out.txt", true, true), ("(cd a && make test)", true, true),
        ("npm test\n", true, true), ("set -o pipefail; npm test | tail -5", true, false),
        ("npm test; echo \"exit=$?\"", false, false), ("npm test | tail -5", false, false),
        ("npm test || true", false, false), ("npm test &", false, false),
        ("npm test\nls", false, false), ("bash -c 'npm test; ls'", false, false),
        ("if npm test; then ls; fi", false, false), ("cat > a <<'X'\nX", false, false),
    ])
    func whatAnExitCodeShows(text: String, pass: Bool, failure: Bool) {
        let command = CheckCommand(text)
        #expect(command.isCheck)
        #expect(command.showsPass == pass && command.showsFailure == failure)
    }

    static func use(_ name: String, _ input: JSONValue, id: String = "1") -> JSONValue {
        [
            "type": "assistant",
            "message": [
                "content": [
                    ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
                ]
            ],
        ]
    }

    static func result(_ text: String, isError: Bool = false, id: String = "1") -> JSONValue {
        [
            "type": "user",
            "message": [
                "content": [
                    [
                        "type": "tool_result", "tool_use_id": .string(id),
                        "is_error": .bool(isError), "content": .string(text),
                    ]
                ]
            ],
        ]
    }

    static func checks(_ lines: [JSONValue]) -> ChecksProof? {
        let prompt: JSONValue = ["type": "user", "message": ["content": .string(marker)]]
        let text = ([prompt] + lines).map {
            String(decoding: (try? JSONEncoder().encode($0)) ?? Data(), as: UTF8.self)
        }.joined(separator: "\n")
        return RoundRecord(
            text, marker: marker, access: RoundAccess(), home: home, exists: { _ in false }
        )?.checks
    }

    static func run(_ command: String, _ output: String, isError: Bool = false) -> [JSONValue] {
        [
            use("Bash", ["command": .string(command)], id: command),
            result(output, isError: isError, id: command),
        ]
    }

    @Test func howTheLastRunEnded() {
        #expect(Self.checks([]) == .notTried)
        #expect(Self.checks(Self.run("git status", "ok")) == .notTried)
        #expect(Self.checks(Self.run("npm test", "ok")) == .passed)
        let failed = Self.run("npm test", "Exit code 1\nno", isError: true)
        #expect(Self.checks(failed) == .failed)
        #expect(Self.checks(failed + Self.run("npm test", "ok")) == .passed)
        #expect(Self.checks(failed + Self.run("npm run lint", "ok")) == .unclear)
        #expect(Self.checks(Self.run("npm test; echo $?", "1")) == .unclear)
        // It never started, or its end isn't in the record.
        #expect(Self.checks(Self.run("npm test", "has been denied.", isError: true)) == .notTried)
        #expect(Self.checks([Self.use("Bash", ["command": "npm test"])]) == .unclear)
        #expect(
            Self.checks(Self.run("npm test", "Command running in background with ID: a"))
                == .unclear)
    }

    // A check from before the last change of a file says nothing of the final files. The round's
    // own result file isn't one of those.
    @Test func aChangeAfterTheCheckCounts() {
        let passed = Self.run("npm test", "ok")
        let edit = Self.use("Edit", ["file_path": "/x/src/a.swift"], id: "2")
        let own = Self.use("Write", ["file_path": "/x/io/7/result-abc.json"], id: "2")
        #expect(Self.checks(passed + [edit]) == .notTried)
        #expect(Self.checks([edit] + passed) == .passed)
        #expect(Self.checks(passed + [own]) == .passed)
    }
}
