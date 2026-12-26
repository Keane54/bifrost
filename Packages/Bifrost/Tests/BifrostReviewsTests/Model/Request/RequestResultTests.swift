// The strict check of the result file of a request round (docs/behaviour/reviews.md, "Request
// rounds"): one good file and one bad file per rule. A refusal names a field or a limit only.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

enum RequestData {
    static let token = "0f8a2c1e-5b7d-4c3a-9e21-6d4b8f0a1c2e"
    static let ids = ["PRRT_1", "IC_2", "PRR_3", "PRRT_4"]

    // The input of a round with four items at the head of ReviewData.
    static func input() throws -> RequestInput {
        RequestInput(
            resumed: try ReviewData.pr(), round: token, headSHA: try ReviewData.commit(),
            mergeBase: try ReviewData.commit(ReviewData.baseHex),
            itemIDs: try ids.map(ReviewData.node),
            files: RequestInput.Files(
                folder: URL(filePath: "/tmp/io/7", directoryHint: .isDirectory), fullDiff: true))
    }

    // A good result: a fix, a reply, no action and a question, with the commit of the fix.
    static func result(_ change: (inout [String: JSONValue]) -> Void = { _ in }) -> Data {
        var fields: [String: JSONValue] = [
            "version": 1, "pr": "Owner-A/Repo-A#7", "headSha": .string(ReviewData.headHex),
            "round": .string(token),
            "items": [
                ["id": "PRRT_1", "outcome": "fixed"],
                [
                    "id": "IC_2", "outcome": "no-fix",
                    "reply": "The README covers this.\n\tSee it.",
                ],
                ["id": "PRR_3", "outcome": "no-action"],
                ["id": "PRRT_4", "outcome": "needs-you", "question": "Keep the old name?"],
            ],
            "commit": [
                "message": "fix: check the upper limit\n\nThe body.", "paths": ["src/a.swift"],
            ],
            "checks": "passed",
        ]
        change(&fields)
        return ReviewData.json(.object(fields))
    }

    // A change of the item at the index.
    static func item(
        _ fields: inout [String: JSONValue], _ index: Int,
        _ change: (inout [String: JSONValue]) -> Void
    ) {
        var items = fields["items"]?.array ?? []
        var item = items[index].object ?? [:]
        change(&item)
        items[index] = .object(item)
        fields["items"] = .array(items)
    }

    // A change of the commit object.
    static func commit(
        _ fields: inout [String: JSONValue], _ change: (inout [String: JSONValue]) -> Void
    ) {
        var commit = fields["commit"]?.object ?? [:]
        change(&commit)
        fields["commit"] = .object(commit)
    }

    static let summary = "Copilot wants the plan job to be read-only, so it can't push."
    static let line = "It's accurate, the plan job never writes."

    // The item at the index turned into a proposal: the summary, the line and the one kind.
    static func propose(
        _ fields: inout [String: JSONValue], _ index: Int, _ kind: String, _ value: JSONValue
    ) {
        item(&fields, index) { item in
            item["outcome"] = "needs-you"
            item["question"] = nil
            item["reply"] = nil
            item["summary"] = .string(summary)
            item["proposal"] = .string(line)
            item[kind] = value
        }
    }

    // A held change of the paths.
    static func change(_ paths: [String], message: String = "ci: read-only jobs") -> JSONValue {
        ["message": .string(message), "paths": .array(paths.map(JSONValue.string))]
    }

    static let ticket: JSONValue = [
        "key": "PTF-0808", "field": "criteria",
        "change": "add 'except Dependabot PRs' to the first criterion",
        "reply": "I've added that to the ticket.",
    ]

    static let choices: JSONValue = [
        ["label": "Keep the cache", "suggested": true],
        ["label": "Drop it", "detail": "A run takes a minute longer."],
    ]

    // count choices with numbers for labels, the one at suggested marked.
    static func numbered(_ count: Int, suggested: Int) -> JSONValue {
        .array((1...count).map { ["label": .string("\($0)"), "suggested": .bool($0 == suggested)] })
    }
}

// One bad file and the refusal that it gets.
struct BadResult: Sendable, CustomTestStringConvertible {
    let refusal: String
    let data: Data
    var changed: Set<String>? = nil
    var testDescription: String { refusal }

    init(
        _ refusal: String, changed: Set<String>? = nil,
        _ change: (inout [String: JSONValue]) -> Void
    ) {
        self.refusal = refusal
        self.changed = changed
        data = RequestData.result(change)
    }

    init(_ refusal: String, data: Data) {
        self.refusal = refusal
        self.data = data
    }

    static let all: [BadResult] = [
        BadResult(
            "the result is larger than 1,048,576 bytes",
            data: Data(repeating: 0x20, count: 1_048_577)),
        BadResult("the result is not valid JSON", data: Data("{\"version\": 1".utf8)),
        BadResult("the result is not a JSON object", data: Data("[1]".utf8)),
        BadResult("an unknown field") { $0["note"] = "hi" },
        BadResult("the checks field is missing") { $0["checks"] = nil },
        BadResult("the round field is missing") { $0["round"] = nil },
        BadResult("the version field is not 1") { $0["version"] = 2 },
        BadResult("the pr field is not this pull request") { $0["pr"] = "Owner-A/Repo-A#8" },
        BadResult("the headSha field is not the head commit of the round") {
            $0["headSha"] = .string(ReviewData.oldHex)
        },
        BadResult("the round field is not this request round") { $0["round"] = "other" },
        BadResult("the items field is not a list") { $0["items"] = "all" },
        BadResult("item 1 is not a JSON object") { $0["items"] = ["x"] },
        BadResult("an unknown field") { RequestData.item(&$0, 0) { $0["note"] = "x" } },
        BadResult("item 1 has no id field") { RequestData.item(&$0, 0) { $0["id"] = nil } },
        BadResult("item 1 has no outcome field") {
            RequestData.item(&$0, 0) { $0["outcome"] = nil }
        },
        BadResult("an item that is not in the input") {
            RequestData.item(&$0, 0) { $0["id"] = "PRRT_9" }
        },
        BadResult("a second result for one item") {
            RequestData.item(&$0, 2) { $0["id"] = "PRRT_1" }
        },
        BadResult("the outcome of item 1 is not fixed, no-fix, no-action or needs-you") {
            RequestData.item(&$0, 0) { $0["outcome"] = "done" }
        },
        BadResult("item 1 has a reply field, which a fixed item does not have") {
            RequestData.item(&$0, 0) { $0["reply"] = "Done." }
        },
        BadResult("item 3 has a by field, which a no-action item does not have") {
            RequestData.item(&$0, 2) { $0["by"] = .string(ReviewData.oldHex) }
        },
        BadResult("the by field of item 1 is not a full commit ID") {
            RequestData.item(&$0, 0) { $0["by"] = "abc1234" }
        },
        BadResult("item 2 has no reply field") { RequestData.item(&$0, 1) { $0["reply"] = nil } },
        BadResult("the reply of item 2 is not text") {
            RequestData.item(&$0, 1) { $0["reply"] = 5 }
        },
        BadResult("the reply of item 2 is empty") {
            RequestData.item(&$0, 1) { $0["reply"] = " \n " }
        },
        BadResult("the reply of item 2 is longer than 4,000 characters") {
            RequestData.item(&$0, 1) {
                $0["reply"] = .string(String(repeating: "a", count: 4_001))
            }
        },
        BadResult("the reply of item 2 has a control character") {
            RequestData.item(&$0, 1) { $0["reply"] = "A bell \u{7} here." }
        },
        BadResult("the reply of item 2 has a control character") {
            RequestData.item(&$0, 1) { $0["reply"] = "Turn \u{202E}this." }
        },
        BadResult("item 4 has no question field") {
            RequestData.item(&$0, 3) { $0["question"] = nil }
        },
        BadResult("the question of item 4 is longer than 500 characters") {
            RequestData.item(&$0, 3) {
                $0["question"] = .string(String(repeating: "q", count: 501))
            }
        },
        BadResult("a missing item") {
            $0["items"] = .array(Array(($0["items"]?.array ?? []).prefix(3)))
        },
        BadResult("the commit field is not null or a JSON object") { $0["commit"] = "fix" },
        BadResult("an unknown field") { RequestData.commit(&$0) { $0["author"] = "me" } },
        BadResult("the commit has no paths field") {
            RequestData.commit(&$0) { $0["paths"] = nil }
        },
        BadResult("the commit message is not text") {
            RequestData.commit(&$0) { $0["message"] = 1 }
        },
        BadResult("the first line of the commit message is empty") {
            RequestData.commit(&$0) { $0["message"] = "  \nThe body." }
        },
        BadResult("the first line of the commit message is longer than 100 characters") {
            RequestData.commit(&$0) {
                $0["message"] = .string(String(repeating: "s", count: 101))
            }
        },
        BadResult("the commit message is longer than 4,000 characters") {
            RequestData.commit(&$0) {
                $0["message"] = .string("fix: it\n\n" + String(repeating: "b", count: 4_000))
            }
        },
        BadResult("the commit message has a control character") {
            RequestData.commit(&$0) { $0["message"] = "fix: it\n\n\tIndented." }
        },
        BadResult("the paths field of the commit is not a list") {
            RequestData.commit(&$0) { $0["paths"] = "src/a.swift" }
        },
        BadResult("the commit has no paths") { RequestData.commit(&$0) { $0["paths"] = [] } },
        BadResult("the commit has more than 200 paths") {
            RequestData.commit(&$0) {
                $0["paths"] = .array((0...200).map { .string("f\($0)") })
            }
        },
        BadResult("path 1 of the commit is not text") {
            RequestData.commit(&$0) { $0["paths"] = [3] }
        },
        BadResult("path 1 of the commit is not a clean relative path") {
            RequestData.commit(&$0) { $0["paths"] = ["../outside.txt"] }
        },
        BadResult("path 1 of the commit is not a clean relative path") {
            RequestData.commit(&$0) { $0["paths"] = ["/etc/hosts"] }
        },
        BadResult("path 1 of the commit is not a clean relative path") {
            RequestData.commit(&$0) { $0["paths"] = ["src\\a.swift"] }
        },
        BadResult("path 2 of the commit is in a .git folder") {
            RequestData.commit(&$0) { $0["paths"] = ["src/a.swift", "sub/.GIT/config"] }
        },
        BadResult("path 1 of the commit did not change", changed: ["src/b.swift"]) { _ in },
        BadResult("path 2 of the commit shows more than one time") {
            RequestData.commit(&$0) { $0["paths"] = ["src/a.swift", "src/a.swift"] }
        },
        BadResult("the checks field is not passed, failed, blocked or none") {
            $0["checks"] = "green"
        },
        BadResult("a Fixed item has no commit") { $0["commit"] = .null },
        BadResult("a commit with no Fixed item") {
            RequestData.item(&$0, 0) { $0["by"] = .string(ReviewData.oldHex) }
        },
    ]
}

@Suite("the result file of a request round")
struct RequestResultTests {
    // A good file gives each outcome in the order of the file, the commit and the checks. A
    // reply can hold a line break and a tab.
    @Test func aGoodFileGivesTheOutcome() throws {
        let input = try RequestData.input()
        let outcome = try RequestResult.check(
            RequestData.result(), input: input, changed: ["src/a.swift", "notes.txt"]
        ).get()
        expectEqual(
            outcome.items,
            [
                ItemResult(id: try ReviewData.node("PRRT_1"), outcome: .fixed(by: nil)),
                ItemResult(
                    id: try ReviewData.node("IC_2"),
                    outcome: .noFix(reply: "The README covers this.\n\tSee it.")),
                ItemResult(id: try ReviewData.node("PRR_3"), outcome: .noAction),
                ItemResult(
                    id: try ReviewData.node("PRRT_4"),
                    outcome: .needsYou(question: "Keep the old name?")),
            ])
        expectEqual(
            outcome.commit,
            CommitPlan(
                message: "fix: check the upper limit\n\nThe body.", paths: ["src/a.swift"]))
        expectEqual(outcome.checks, .passed)
        expectEqual(outcome.fixedByRound, [try ReviewData.node("PRRT_1")])
    }

    // An item that an earlier commit of the PR fixed names it, and needs no commit of the round.
    @Test func aFixByAnEarlierCommitNeedsNoCommit() throws {
        let data = RequestData.result {
            RequestData.item(&$0, 0) { $0["by"] = .string(ReviewData.oldHex) }
            $0["commit"] = .null
            $0["checks"] = "none"
        }
        let outcome = try RequestResult.check(data, input: try RequestData.input()).get()
        let earlier = try ReviewData.commit(ReviewData.oldHex)
        expectEqual(outcome.items.first?.outcome, .fixed(by: earlier))
        #expect(outcome.commit == nil && outcome.fixedByRound.isEmpty)
    }

    // Each bad file is refused with its reason, which names a field or a limit only.
    @Test(arguments: BadResult.all) func aBadFileIsRefused(_ bad: BadResult) throws {
        let result = RequestResult.check(
            bad.data, input: try RequestData.input(), changed: bad.changed)
        expectEqual(result.failure, ResultRefusal(bad.refusal))
    }

    // A commit message that asks GitHub to skip CI is refused, in each form and case.
    @Test func aSkipCIMessageIsRefused() throws {
        let input = try RequestData.input()
        for message in [
            "fix: it [skip ci]", "fix: it\n\n[CI SKIP]", "fix: [ no  ci ]", "[skip actions] fix",
            "fix: it [Actions   Skip]", "fix: it\n\nskip-checks: true",
            "fix: it\n\nSKIP-CHECKS:TRUE",
        ] {
            let data = RequestData.result {
                RequestData.commit(&$0) { $0["message"] = .string(message) }
            }
            expectEqual(
                RequestResult.check(data, input: input).failure,
                ResultRefusal("the commit message asks to skip CI"), "\(message)")
        }
        let plain = RequestData.result {
            RequestData.commit(&$0) { $0["message"] = "fix: skip the CI cache [ci]" }
        }
        #expect(RequestResult.check(plain, input: input).failure == nil)
    }

    // Failed checks can't have a commit; blocked checks can, because CI runs on GitHub after the
    // push.
    @Test func failedChecksCannotHaveACommit() throws {
        let input = try RequestData.input()
        let failed = RequestData.result { $0["checks"] = "failed" }
        expectEqual(
            RequestResult.check(failed, input: input).failure,
            ResultRefusal("a commit with failed checks", isFinal: true))
        // The same when the file breaks another rule first, and a slip alone can be corrected.
        let both = RequestData.result { ($0["checks"], $0["round"]) = ("failed", "t0") }
        expectEqual(RequestResult.check(both, input: input).failure?.isFinal, true)
        let slip = RequestData.result { $0["checks"] = "green" }
        expectEqual(RequestResult.check(slip, input: input).failure?.isFinal, false)
        let blocked = RequestData.result { $0["checks"] = "blocked" }
        try expectEqual(RequestResult.check(blocked, input: input).get().checks, .blocked)
    }
}

// The proposals of a needs-you item: a summary, one line and exactly one kind.
extension RequestResultTests {
    // Each kind gives its plan. Only a change with its own message and paths is a plan for a held
    // change, and a sameAs points at one.
    @Test func aProposalOfEachKindGivesItsPlan() throws {
        let input = try RequestData.input()
        let workflow = ".github/workflows/ci.yml"
        let changed: Set = ["src/a.swift", workflow]
        let data = RequestData.result {
            RequestData.propose(&$0, 3, "change", RequestData.change([workflow]))
            RequestData.propose(&$0, 2, "change", ["sameAs": "PRRT_4"])
        }
        let outcome = try RequestResult.check(data, input: input, changed: changed).get()
        let four = try ReviewData.node("PRRT_4")
        let plan = CommitPlan(message: "ci: read-only jobs", paths: [workflow])
        expectEqual(outcome.items[2].outcome, .proposal(Self.plan(.sameChange(as: four))))
        expectEqual(outcome.items[3].outcome, .proposal(Self.plan(.change(plan))))
        expectEqual(
            outcome.heldPlans, [HeldPlan(owner: four, message: plan.message, paths: plan.paths)])
        let ticket = TicketPlan(
            key: "PTF-0808", field: .criteria,
            change: "add 'except Dependabot PRs' to the first criterion",
            reply: "I've added that to the ticket.")
        let reply = "Not worth it, the cache is tiny.\n\tIt's fine."
        let choices = [
            Choice(label: "Keep the cache", suggested: true),
            Choice(label: "Drop it", detail: "A run takes a minute longer.", suggested: false),
        ]
        let kinds: [(String, JSONValue, ProposalKind)] = [
            ("ticket", RequestData.ticket, .ticket(ticket)),
            ("reply", .string(reply), .reply(reply)),
            ("choices", RequestData.choices, .choices(choices)),
        ]
        for (name, value, kind) in kinds {
            let data = RequestData.result { RequestData.propose(&$0, 3, name, value) }
            let outcome = try RequestResult.check(data, input: input, changed: changed).get()
            expectEqual(outcome.items[3].outcome, .proposal(Self.plan(kind)), "\(name)")
            #expect(outcome.heldPlans.isEmpty, "\(name)")
        }
    }

    // The plain question still reads on its own, and nothing of a proposal can sit next to it.
    @Test func aQuestionAloneStillReads() throws {
        let input = try RequestData.input()
        let outcome = try RequestResult.check(RequestData.result(), input: input).get()
        expectEqual(outcome.items[3].outcome, .needsYou(question: "Keep the old name?"))
        #expect(outcome.heldPlans.isEmpty)
        for field in ["summary", "proposal", "change", "ticket", "reply", "choices"] {
            let data = RequestData.result { RequestData.item(&$0, 3) { $0[field] = "x" } }
            expectEqual(
                RequestResult.check(data, input: input).failure,
                ResultRefusal("item 4 has a \(field) field next to its question"))
        }
    }

    // A proposal needs its summary, its line and exactly one kind, and a refusal names the field.
    @Test func aProposalNeedsTheSummaryTheLineAndOneKind() throws {
        let input = try RequestData.input()
        func reply(_ change: (inout [String: JSONValue]) -> Void) -> Data {
            RequestData.result {
                RequestData.propose(&$0, 3, "reply", "No.")
                RequestData.item(&$0, 3, change)
            }
        }
        let cases: [(String, Data)] = [
            (
                "item 4 has a reply field and a choices field",
                reply { $0["choices"] = RequestData.choices }
            ),
            ("item 4 has no change, ticket, reply or choices field", reply { $0["reply"] = nil }),
            ("item 4 has no summary field", reply { $0["summary"] = nil }),
            ("item 4 has no proposal field", reply { $0["proposal"] = nil }),
            ("the summary of item 4 is empty", reply { $0["summary"] = " " }),
            ("the summary of item 4 is not text", reply { $0["summary"] = 5 }),
            (
                "the summary of item 4 is longer than 500 characters",
                reply { $0["summary"] = .string(String(repeating: "s", count: 501)) }
            ),
            (
                "the proposal of item 4 is longer than 300 characters",
                reply { $0["proposal"] = .string(String(repeating: "p", count: 301)) }
            ),
            ("the reply of item 4 is empty", reply { $0["reply"] = "" }),
            (
                "item 3 has a summary field, which a no-action item does not have",
                RequestData.result { RequestData.item(&$0, 2) { $0["summary"] = "x" } }
            ),
        ]
        for (refusal, data) in cases {
            expectEqual(RequestResult.check(data, input: input).failure, ResultRefusal(refusal))
        }
    }

    // Bifrost commits each change and the round's fix apart, so no two of them share a path.
    @Test func theChangesOfARoundMustNotShareAPath() throws {
        let input = try RequestData.input()
        let shared = ResultRefusal(
            "path 2 of the change of item 4 is in the commit or another change")
        let inCommit = RequestData.result {
            RequestData.propose(&$0, 3, "change", RequestData.change(["b.txt", "src/a.swift"]))
        }
        expectEqual(RequestResult.check(inCommit, input: input).failure, shared)
        let twoChanges = RequestData.result {
            RequestData.propose(&$0, 2, "change", RequestData.change(["b.txt"]))
            RequestData.propose(&$0, 3, "change", RequestData.change(["c.txt", "b.txt"]))
        }
        expectEqual(RequestResult.check(twoChanges, input: input).failure, shared)
        let apart = RequestData.result {
            RequestData.propose(&$0, 2, "change", RequestData.change(["b.txt"]))
            RequestData.propose(&$0, 3, "change", RequestData.change(["c.txt"]))
        }
        try expectEqual(RequestResult.check(apart, input: input).get().heldPlans.count, 2)
    }

    // A change follows the rules of the commit, its paths included: each one changed in the
    // worktree.
    @Test func aChangePathMustHaveChanged() throws {
        let input = try RequestData.input()
        let data = RequestData.result {
            RequestData.propose(&$0, 3, "change", RequestData.change(["b.txt"]))
        }
        expectEqual(
            RequestResult.check(data, input: input, changed: ["src/a.swift"]).failure,
            ResultRefusal("path 1 of the change of item 4 did not change"))
        #expect(
            RequestResult.check(data, input: input, changed: ["src/a.swift", "b.txt"]).failure
                == nil)
        let cases: [(String, JSONValue)] = [
            ("the change of item 4 is not a JSON object", "b.txt"),
            ("the change of item 4 has no paths", RequestData.change([])),
            ("the change of item 4 has no message field", ["paths": ["b.txt"]]),
            ("an unknown field", ["message": "m", "paths": ["b.txt"], "sameAs": "PRR_3"]),
            (
                "the message of the change of item 4 asks to skip CI",
                RequestData.change(["b.txt"], message: "ci: it [skip ci]")
            ),
            ("path 1 of the change of item 4 is in a .git folder", RequestData.change([".git/x"])),
        ]
        for (refusal, value) in cases {
            let data = RequestData.result { RequestData.propose(&$0, 3, "change", value) }
            expectEqual(RequestResult.check(data, input: input).failure, ResultRefusal(refusal))
        }
    }

    // sameAs names another item of this result whose change has its own message and paths: not
    // the item itself, not an item with no change, and not a second sameAs.
    @Test func sameAsMustNameAnotherChange() throws {
        let input = try RequestData.input()
        let noOther = "the sameAs field of item 4 names no other change"
        let cases: [(String, (inout [String: JSONValue]) -> Void)] = [
            (
                "the sameAs field of item 4 names its own item",
                { RequestData.propose(&$0, 3, "change", ["sameAs": "PRRT_4"]) }
            ),
            (noOther, { RequestData.propose(&$0, 3, "change", ["sameAs": "PRRT_9"]) }),
            (noOther, { RequestData.propose(&$0, 3, "change", ["sameAs": "IC_2"]) }),
            (
                noOther,
                {
                    RequestData.propose(&$0, 1, "change", RequestData.change(["b.txt"]))
                    RequestData.propose(&$0, 2, "change", ["sameAs": "IC_2"])
                    RequestData.propose(&$0, 3, "change", ["sameAs": "PRR_3"])
                }
            ),
            (
                "the sameAs field of item 4 is not an item ID",
                { RequestData.propose(&$0, 3, "change", ["sameAs": 4]) }
            ),
            (
                "an unknown field",
                { RequestData.propose(&$0, 3, "change", ["sameAs": "PRR_3", "note": "x"]) }
            ),
        ]
        for (refusal, change) in cases {
            expectEqual(
                RequestResult.check(RequestData.result(change), input: input).failure,
                ResultRefusal(refusal))
        }
    }

    // A ticket names a field Bifrost can edit and a key of the usual shape. Whether it's this
    // PR's ticket is checked later, and that never refuses the file.
    @Test func aTicketNeedsAKnownFieldAndTheKeyShape() throws {
        let input = try RequestData.input()
        func ticket(_ change: (inout [String: JSONValue]) -> Void) -> Data {
            var fields = RequestData.ticket.object ?? [:]
            change(&fields)
            return RequestData.result { RequestData.propose(&$0, 3, "ticket", .object(fields)) }
        }
        let field = "the field of the ticket of item 4 is not criteria, description or title"
        let key = "the key of the ticket of item 4 is not a ticket key"
        let cases: [(String, (inout [String: JSONValue]) -> Void)] = [
            (field, { $0["field"] = "status" }),
            (key, { $0["key"] = "ptf-1" }),
            (key, { $0["key"] = "A-1" }),
            (key, { $0["key"] = "PTF-1 " }),
            (key, { $0["key"] = .string("P" + String(repeating: "T", count: 36) + "-123") }),
            ("the ticket of item 4 has no reply field", { $0["reply"] = nil }),
            ("an unknown field", { $0["status"] = "Done" }),
            ("the change of the ticket of item 4 has a line break", { $0["change"] = "a\nb" }),
            (
                "the change of the ticket of item 4 is longer than 300 characters",
                { $0["change"] = .string(String(repeating: "c", count: 301)) }
            ),
            ("the reply of the ticket of item 4 is empty", { $0["reply"] = "" }),
        ]
        for (refusal, change) in cases {
            expectEqual(
                RequestResult.check(ticket(change), input: input).failure,
                ResultRefusal(refusal))
        }
        let notObject = RequestData.result { RequestData.propose(&$0, 3, "ticket", "PTF-1") }
        expectEqual(
            RequestResult.check(notObject, input: input).failure,
            ResultRefusal("the ticket of item 4 is not a JSON object"))
        let short = try RequestResult.check(ticket { $0["key"] = "X1-2" }, input: input).get()
        guard case .proposal(let plan) = short.items[3].outcome, case .ticket(let edit) = plan.kind
        else {
            Issue.record("item 4 is not a ticket")
            return
        }
        expectEqual(edit.key, "X1-2")
        let longest = "P" + String(repeating: "T", count: 35) + "-123"
        #expect(
            RequestResult.check(ticket { $0["key"] = .string(longest) }, input: input).failure
                == nil)
    }

    // Choices are two to four short labels with exactly one suggested.
    @Test func choicesNeedTwoToFourAndOneSuggested() throws {
        let input = try RequestData.input()
        let counts = "item 4 does not have 2 to 4 choices"
        let suggested = "item 4 does not have exactly one suggested choice"
        let one: JSONValue = ["label": "One", "suggested": true]
        let cases: [(String, JSONValue)] = [
            (counts, [one]),
            (counts, RequestData.numbered(5, suggested: 1)),
            (suggested, RequestData.numbered(3, suggested: 0)),
            (suggested, [one, one]),
            ("the choices field of item 4 is not a list", "Keep it"),
            ("choice 2 of item 4 is not a JSON object", [one, "Two"]),
            ("the label of choice 2 of item 4 has a line break", [one, ["label": "Two\nlines"]]),
            (
                "the label of choice 2 of item 4 is longer than 100 characters",
                [one, ["label": .string(String(repeating: "l", count: 101))]]
            ),
            (
                "the suggested field of choice 1 of item 4 is not true or false",
                [["label": "One", "suggested": "yes"], ["label": "Two"]]
            ),
            ("choice 1 of item 4 has no label field", [["suggested": true], ["label": "Two"]]),
            ("an unknown field", [["label": "One", "suggested": true, "note": "x"], one]),
            (
                "the detail of choice 2 of item 4 has a line break",
                [one, ["label": "Two", "detail": "Two\nlines"]]
            ),
            (
                "the detail of choice 2 of item 4 is longer than 160 characters",
                [one, ["label": "Two", "detail": .string(String(repeating: "d", count: 161))]]
            ),
        ]
        for (refusal, value) in cases {
            let data = RequestData.result { RequestData.propose(&$0, 3, "choices", value) }
            expectEqual(RequestResult.check(data, input: input).failure, ResultRefusal(refusal))
        }
        let four = RequestData.result {
            RequestData.propose(&$0, 3, "choices", RequestData.numbered(4, suggested: 2))
        }
        #expect(RequestResult.check(four, input: input).failure == nil)
    }

    // The card shows the summary and the line on one line each, so a line break is refused in
    // either, in any of its forms.
    @Test func aLineBreakIsRefusedInTheSummary() throws {
        let input = try RequestData.input()
        func reply(_ field: String, _ text: String) -> Data {
            RequestData.result {
                RequestData.propose(&$0, 3, "reply", "No.")
                RequestData.item(&$0, 3) { $0[field] = .string(text) }
            }
        }
        for text in ["Two\nlines", "Two\r\nlines", "Two\rlines", "Two\u{2028}lines"] {
            expectEqual(
                RequestResult.check(reply("summary", text), input: input).failure,
                ResultRefusal("the summary of item 4 has a line break"))
            expectEqual(
                RequestResult.check(reply("proposal", text), input: input).failure,
                ResultRefusal("the proposal of item 4 has a line break"))
        }
        expectEqual(
            RequestResult.check(reply("summary", "A\ttab"), input: input).failure,
            ResultRefusal("the summary of item 4 has a control character"))
    }

    // An item whose proposal the user answered comes back as needs-you, since the user still
    // applies what the round makes of the answer: fixed, no-fix and no-action are refused, and a
    // new proposal or a plain question passes. The other items keep every outcome.
    @Test func anAnsweredProposalMustStayAProposal() throws {
        var input = try RequestData.input()
        input.mustPropose = [try ReviewData.node("PRRT_4")]
        let changed: Set = ["src/a.swift"]
        #expect((try? RequestResult.check(RequestData.result(), input: input).get()) != nil)
        let reply = RequestData.result { RequestData.propose(&$0, 3, "reply", "No.") }
        #expect((try? RequestResult.check(reply, input: input, changed: changed).get()) != nil)
        let others: [[String: JSONValue]] = [
            ["outcome": "fixed"], ["outcome": "no-fix", "reply": "No."], ["outcome": "no-action"],
        ]
        for other in others {
            let data = RequestData.result {
                RequestData.item(&$0, 3) { $0 = other.merging(["id": "PRRT_4"]) { old, _ in old } }
            }
            expectEqual(
                RequestResult.check(data, input: input, changed: changed).failure,
                ResultRefusal("item 4 answers a proposal, so its outcome is needs-you"),
                "\(other)")
        }
    }

    private static func plan(_ kind: ProposalKind) -> ProposalPlan {
        ProposalPlan(summary: RequestData.summary, line: RequestData.line, kind: kind)
    }
}

extension Result {
    // The error of a failure, or nil.
    fileprivate var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
