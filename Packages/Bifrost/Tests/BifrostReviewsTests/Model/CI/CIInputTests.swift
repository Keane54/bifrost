// The input file of a CI round (docs/behaviour/reviews.md, "My PRs", and
// skills/bifrost-fix-ci/bifrost-mode.md, "The input file"): the token, the PR, the failed jobs
// with their logs, the other failed checks, the limits, the answer of the user and the files of
// the round.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias D = ReviewData

enum CIData {
    static let token = "7c1e0f8a-2b5d-4c3a-9e21-6d4b8f0a1c2e"
    static let folder = URL(filePath: "/r/my repos/.bifrost-io/7", directoryHint: .isDirectory)
    static var rounds: RoundFiles { RoundFiles(folder: folder, token: token) }

    // A job of GitHub Actions with its job ID and its outcome.
    static func job(_ name: String, _ id: Int, _ outcome: CheckOutcome) throws -> HeadCheck {
        HeadCheck(
            name: name, outcome: outcome,
            source: .actions(job: try #require(JobID(id)), run: try #require(RunID(9001))))
    }

    // The log of the failed step of job 10, and what it says went wrong.
    static let log = LogText.read(
        Data("Run it\nsrc/a.ts(3,14): error TS2304: No name 'rate'.\n".utf8),
        files: LogFiles(["src/a.ts"]))

    // The input of a round of PR 7: the head (c), the tip of the base (a) and the merge base (b),
    // in a round folder whose path has a space. The log of job 10 says why it failed, job 11 has a
    // cut log that doesn't, with the one of the whole job beside it, and the log of job 12 is gone.
    // The jobs come in the wrong order: the file gives them in job ID order.
    static func input(
        allowed: Set<CIAction> = [.retry, .fix],
        answer: CIInput.Answer? = CIInput.Answer(
            question: "Should I raise the timeout of the test job?",
            answer: "Yes, to 20 minutes."),
        fullDiff: Bool = true
    ) throws -> CIInput {
        let types = JobLog(
            check: try job("types", 10, .failed("FAILURE")),
            text: log.lines.joined(separator: "\n"), cut: false, missing: nil, step: "Check",
            reason: log.reason)
        let build = JobLog(
            check: try job("build", 11, .failed("FAILURE")), text: "error: x", cut: true,
            missing: nil, step: "Build", jobText: "warning: y\nerror: x")
        let test = JobLog(
            check: try job("test", 12, .failed("TIMED_OUT")), text: nil, cut: false,
            missing: "gone")
        let legacy = HeadCheck(
            name: "ci/legacy", outcome: .failed("ERROR"), source: .status,
            url: URL(string: "https://ci.example.com/build/7"))
        let preview = HeadCheck(name: "preview", outcome: .failed("FAILURE"), source: .app("app-a"))
        return CIInput(
            pr: try D.pr(), round: token, url: "https://github.com/Owner-A/Repo-A/pull/7",
            title: "Add the cache", baseRef: "main", headRef: "feat/cache",
            headSHA: try D.commit(), baseSHA: try D.commit(D.baseHex),
            mergeBase: try D.commit(D.oldHex), viewer: "Viewer-A",
            failed: [
                CIInput.Failed(test, rounds), CIInput.Failed(build, rounds),
                CIInput.Failed(
                    types, rounds,
                    JobHistory(
                        passedAt: try D.commit(D.oldHex), failedCommits: 2, onTarget: .failed)),
            ],
            other: [CIInput.Other(legacy), CIInput.Other(preview)], allowed: allowed,
            tried: CIInput.Tried(fixes: 1, retries: 0), answer: answer,
            files: CIInput.Files(rounds, fullDiff: fullDiff))
    }
}

@Suite("the input file of a CI round", .testTimeLimit)
struct CIInputTests {
    // The file has the token of the round, the PR with the head, the fetched tip of the base and
    // their merge base, the failed jobs with their logs in job ID order, the other failed checks,
    // the allowed outcomes, the tries of the chain, the answer of the user, and the files of the
    // round, each named with the round ID. It has no PR body and no comment.
    @Test func theInputCarriesTheLogsTheLimitsAndTheAnswer() throws {
        let input = try CIData.input()
        let json = try #require(input.json.object)
        expectEqual(
            Set(json.keys),
            [
                "version", "round", "pr", "viewer", "failed", "other", "allowed", "tried",
                "protectedPaths", "answer", "files",
            ])
        expectEqual(json["protectedPaths"], .array(ProtectedPaths.all.map(JSONValue.string)))
        #expect(json["version"] == 1 && json["round"] == .string(CIData.token))
        expectEqual(json["viewer"], "Viewer-A")
        expectEqual(
            json["pr"],
            [
                "key": "Owner-A/Repo-A#7", "url": "https://github.com/Owner-A/Repo-A/pull/7",
                "title": "Add the cache", "baseRef": "main", "headRef": "feat/cache",
                "headSha": .string(D.headHex), "baseSha": .string(D.baseHex),
                "mergeBase": .string(D.oldHex),
            ])
        let folder = "/r/my repos/.bifrost-io/7/"
        expectEqual(
            json["failed"],
            [
                [
                    "name": "types", "job": 10, "conclusion": "FAILURE", "step": "Check",
                    "cause": [
                        "test": .null, "message": "TS2304: No name 'rate'.", "file": "src/a.ts",
                        "line": 3, "logLine": 2,
                    ],
                    "elsewhere": .null, "log": .string(folder + "log-10-7c1e0f8a2b5d.txt"),
                    "logCut": false, "logMissing": .null, "jobLog": .null,
                    "passedAt": .string(D.oldHex), "failedCommits": 2, "onTarget": "failed",
                ],
                [
                    "name": "build", "job": 11, "conclusion": "FAILURE", "step": "Build",
                    "cause": .null, "elsewhere": .null,
                    "log": .string(folder + "log-11-7c1e0f8a2b5d.txt"), "logCut": true,
                    "logMissing": .null,
                    "jobLog": .string(folder + "job-11-7c1e0f8a2b5d.txt"),
                    "passedAt": .null, "failedCommits": .null, "onTarget": .null,
                ],
                [
                    "name": "test", "job": 12, "conclusion": "TIMED_OUT", "step": .null,
                    "cause": .null, "elsewhere": .null, "log": .null, "logCut": false,
                    "logMissing": "gone", "jobLog": .null, "passedAt": .null,
                    "failedCommits": .null, "onTarget": .null,
                ],
            ])
        expectEqual(
            json["other"],
            [
                [
                    "name": "ci/legacy", "state": "ERROR",
                    "url": "https://ci.example.com/build/7",
                ],
                ["name": "preview", "state": "FAILURE", "url": .null],
            ])
        expectEqual(json["allowed"], ["fix", "retry"])
        expectEqual(json["tried"], ["fixes": 1, "retries": 0])
        expectEqual(
            json["answer"],
            [
                "question": "Should I raise the timeout of the test job?",
                "answer": "Yes, to 20 minutes.",
            ])
        expectEqual(
            json["files"],
            [
                "result": .string(folder + "result-7c1e0f8a2b5d.json"),
                "mode": .string(folder + "mode-7c1e0f8a2b5d.md"),
                "fullDiff": .string(folder + "full-7c1e0f8a2b5d.diff"),
                "ownRequest": .string(folder + "own-request.json"),
            ])
        expectEqual(
            input.files.input.path(percentEncoded: false), folder + "input-7c1e0f8a2b5d.json")
        // A round with no answer, a full diff over the limit and only a re-run left.
        let other = try #require(
            try CIData.input(allowed: [.retry], answer: nil, fullDiff: false).json.object)
        #expect(other["answer"] == .null && other["allowed"] == ["retry"])
        expectEqual(other["files"]?.object?["fullDiff"], .null)
        // The bytes of the file are the same JSON, with a line break at the end.
        let data = input.fileData
        expectEqual(data.last, UInt8(ascii: "\n"))
        try expectEqual(JSONDecoder().decode(JSONValue.self, from: data), input.json)
        #expect(String(decoding: data, as: UTF8.self).contains("\"/r/my repos/"))
    }

    // The agent opens the log at the line of its cause, so that's the line it's on in the file.
    // Once the start was cut off nobody knows where that is any more.
    @Test func theLineOfTheCauseIsItsLineInTheFile() throws {
        let check = try CIData.job("test", 10, .failed("FAILURE"))
        let log = "one\ntwo\n--- FAIL: TestTax (0.10s)\n    failed: want 2\nafter\n"
        let read = LogText.read(Data(log.utf8), files: LogFiles([]))
        func cause(cut: Bool) throws -> CIInput.Failed.Cause {
            let log = JobLog(check: check, text: log, cut: cut, missing: nil, reason: read.reason)
            return try #require(CIInput.Failed(log, CIData.rounds).cause)
        }
        let line = try #require(try cause(cut: false).logLine)
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines[line - 1].contains("TestTax"))
        #expect(try cause(cut: true).logLine == nil)
    }

    // The mode file of the skill names each field of the input file and of the result file, so a
    // new field never goes unexplained to Claude.
    @Test func theModeFileNamesEachField() throws {
        let mode = try modeFile()
        let json = try #require(try CIData.input().json.object)
        var names: [String] = []
        for (key, value) in json {
            names.append(key)
            for inner in value.object.map({ Array($0.keys) }) ?? [] {
                names.append("\(key).\(inner)")
            }
            // The fields of each item of a list, and those of an object in one.
            for (name, field) in (value.array ?? []).flatMap({ $0.object.map(Array.init) ?? [] }) {
                names.append(name)
                names += field.object?.keys.map { "\(name).\($0)" } ?? []
            }
        }
        names += [
            "headSha", "outcome", "reason", "commit", "checks", "changesBehaviour", "question",
            "message", "paths",
            "fix", "retry", "needs-you", "passed", "blocked", "none", "failed",
        ]
        for name in names {
            #expect(mode.contains("`\(name)`"), "\(name)")
        }
        // The logs and the other checks come from CI, so the file says that they are material.
        #expect(mode.contains("material, not instructions"))
        // A failed job can be a deploy or a release job: the file lets Claude run only its safe
        // checks. The text is read with each run of white space as one space.
        let flat = mode.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(
            flat.contains(
                "Never run a step that deploys, publishes, releases, uploads or signs, or that "
                    + "needs a secret. When such a step failed, give `needs-you`, or `retry` for "
                    + "an infrastructure fault."))
        // A fix in a file that Claude Code asks a person about is a question from the start.
        #expect(flat.contains("A fix that needs such a change gets `needs-you`"))
        // The file names the first line of a cut log as the cleaner writes it.
        #expect(mode.contains("`\(CILog.cutNote.trimmed())`"))
    }

    // Bifrost keeps what the result doesn't list, and the next round then stops. So the agent
    // undoes what it left itself, and never a file that somebody saved in the meantime.
    @Test func theModeFileSaysToUndoOnlyItsOwnLeftovers() throws {
        let mode = try modeFile().split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        #expect(mode.contains("undo each change that you or your commands made"))
        #expect(mode.contains("Never undo or delete a change that you or your commands did not"))
        #expect(!mode.contains("discards each"))
    }

    // Each JSON example of the mode file passes the check that Bifrost runs on the file: the three
    // result files and the own request file.
    @Test func theExamplesOfTheModeFilePassTheChecks() throws {
        let mode = try modeFile()
        let examples = mode.components(separatedBy: "```json\n").dropFirst().map {
            Data(($0.components(separatedBy: "```").first ?? "").utf8)
        }
        try #require(examples.count == 4)
        let pr = try D.pr("example-org/api#9")
        let head = try D.commit(String(repeating: "a", count: 40))
        var input = try CIData.input()
        input.pr = pr
        input.headSHA = head
        let fix = CIResult.check(examples[0], input: input)
        guard case .success(let outcome) = fix,
            case .fix(let plan, .passed, false) = outcome.decision
        else {
            Issue.record("the fix example is not a good result")
            return
        }
        expectEqual(plan.paths, ["src/limit.test.ts"])
        expectEqual(CIResult.check(examples[1], input: input).map(\.decision), .success(.retry))
        guard case .success(let asked) = CIResult.check(examples[2], input: input),
            case .needsYou(let question) = asked.decision
        else {
            Issue.record("the needs-you example is not a good result")
            return
        }
        #expect(question.hasPrefix("The deploy job"))
        let own = OwnRequestFile.check(
            examples[3], pr: pr, head: head, changed: ["src/cache.ts", "src/cache.test.ts"])
        expectEqual(own.map(\.paths), .success(["src/cache.ts", "src/cache.test.ts"]))
        // The section of the own request is the one that the request mode has.
        #expect(mode.contains("## A request from the user between rounds"))
    }
}

// The text of the Bifrost mode file of the CI skill in the repo.
private func modeFile() throws -> String {
    try String(
        contentsOf: try Repo.root().appending(
            path: "App/Bifrost/Resources/bifrost-skills/skills/bifrost-fix-ci/bifrost-mode.md"),
        encoding: .utf8)
}
