// The failed checks that a merge doesn't need, on their way into the input of a review
// (docs/behaviour/reviews.md, "Review rounds").
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the failed checks a merge doesn't need", .testTimeLimit)
struct OptionalFailureTests {
    private static let secret = "npm_" + String(repeating: "a", count: 36)

    private let head = String(repeating: "c", count: 40)

    // One failed check: a job of GitHub Actions with the number, or a status of another service.
    private struct Check {
        var name: String
        var job: Int?
        var end = "FAILURE"
        var isRequired = false

        var node: JSONValue {
            guard let job else {
                return [
                    "__typename": "StatusContext", "context": .string(name), "state": .string(end),
                ]
            }
            return [
                "__typename": "CheckRun", "databaseId": .int(job), "name": .string(name),
                "status": "COMPLETED", "conclusion": .string(end),
                "checkSuite": [
                    "app": ["slug": "github-actions"], "workflowRun": ["databaseId": 9],
                ],
            ]
        }

        var need: JSONValue {
            guard let job else {
                return [
                    "__typename": "StatusContext", "context": .string(name),
                    "isRequired": .bool(isRequired),
                ]
            }
            return [
                "__typename": "CheckRun", "databaseId": .int(job), "isRequired": .bool(isRequired),
            ]
        }
    }

    private func answer(_ checks: [Check]) -> Result<Data, GitHubError> {
        func list(_ nodes: [JSONValue]) -> JSONValue {
            [
                "nodes": [
                    [
                        "commit": [
                            "oid": .string(head),
                            "statusCheckRollup": [
                                "state": "FAILURE",
                                "contexts": [
                                    "nodes": .array(nodes), "pageInfo": ["hasNextPage": false],
                                ],
                            ],
                        ]
                    ]
                ]
            ]
        }
        return .success(
            ReviewData.json([
                "data": [
                    "repository": [
                        "pullRequest": [
                            "state": "OPEN", "headRefOid": .string(head),
                            "isCrossRepository": false, "commits": list(checks.map(\.node)),
                            "required": list(checks.map(\.need)),
                        ]
                    ]
                ]
            ]))
    }

    private func job(_ id: Int) -> Result<Data, GitHubError> {
        .success(
            ReviewData.json([
                "id": .int(id), "workflow_name": "test", "head_sha": .string(head),
                "steps": [["name": "unit tests", "number": 4, "conclusion": "failure"]],
            ]))
    }

    private func read(
        _ answers: [String: Result<Data, GitHubError>], on commit: String? = nil
    ) async throws -> [OptionalFailure]? {
        let w = try await CIWorld(try await .fresh())
        let reader = OpenPRReader(
            github: GitHubClient(access: FakeGitHub(answers: answers)), repos: w.repos,
            files: w.store.files)
        let read = await reader.optionalFailures(
            w.pr, in: try? await reader.head(w.pr).read,
            on: try #require(CommitID(commit ?? head)))
        await w.end()
        return read
    }

    // The reason in the log with what came before it, and every secret hidden. A failed read of a
    // log leaves the name, and so does another service.
    @Test func aJobHasItsStepAndTheReason() async throws {
        let lines =
            (0..<60).map { "line \($0)" } + [
                "using \(Self.secret)",
                "/home/runner/work/x/x/src/app.ts(3,14): error TS2304: No name 'rate'.",
                "##[error]Process completed with exit code 2.",
            ]
        let read = try await read([
            OpenPRReader.headName: answer([
                Check(name: "deploy/preview"), Check(name: "types", job: 101),
                Check(name: "lint", job: 102),
            ]),
            "job 101": job(101), "job 102": .failure(.notLoggedIn),
            "step-log 101 4": .success(Data(lines.joined(separator: "\n").utf8)),
        ])
        let found = try #require(read)
        expectEqual(found.map(\.name), ["types", "lint", "deploy/preview"])
        expectEqual(
            found.dropFirst(),
            [OptionalFailure(name: "lint"), OptionalFailure(name: "deploy/preview")])
        let types = found[0]
        #expect(types.step == "unit tests" && types.reason?.contains("No name 'rate'") == true)
        let log = try #require(types.log?.split(separator: "\n"))
        #expect(log.count <= 40 && log.contains("using ***"))
        #expect(log.contains { $0.contains("TS2304") } && log.contains("line 59"))
        #expect(types.json.object?["log"] == .text(types.log))
    }

    // Only what failed and isn't required, and three at most.
    @Test func onlyWhatTheMergeDoesntNeedGoesAlong() async throws {
        let some = try await read([
            OpenPRReader.headName: answer([
                Check(name: "build", job: 1, isRequired: true), Check(name: "a"),
                Check(name: "b", end: "SUCCESS"), Check(name: "c", end: "ERROR"),
                Check(name: "stopped", job: 2, end: "CANCELLED"), Check(name: "d"),
                Check(name: "e"),
            ])
        ])
        expectEqual(some?.map(\.name), ["a", "c", "d"])
        let none = try await read([
            OpenPRReader.headName: answer([Check(name: "a", end: "SUCCESS")])
        ])
        expectEqual(none, [])
    }

    // It's null in the input then, and never an empty list, as that says that nothing failed.
    @Test func whatBifrostCantReadIsNotNothing() async throws {
        #expect(try await read([OpenPRReader.headName: .failure(.notLoggedIn)]) == nil)
        // Somebody pushed meanwhile, so these are the checks of another commit.
        let other = [OpenPRReader.headName: answer([Check(name: "a")])]
        #expect(try await read(other, on: String(repeating: "d", count: 40)) == nil)
    }
}
