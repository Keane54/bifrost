import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The check of what an apply job really wrote (docs/behaviour/reviews.md, "Checking the write"),
// on made-up runs in the form claude -p prints with stream-json. No board and no model runs here.

// One tool call of a made-up run and what came back. answer nil: the run ended first.
struct TestCall {
    var tool: String
    var input: JSONValue
    var answer: String?
    var failed: Bool
    // The answer comes as a plain text rather than as a list of blocks.
    var isPlain: Bool

    init(
        _ tool: String, _ input: JSONValue, answer: String? = "Updated", failed: Bool = false,
        isPlain: Bool = false
    ) {
        (self.tool, self.input, self.answer) = (tool, input, answer)
        (self.failed, self.isPlain) = (failed, isPlain)
    }
}

// The lines of a run with these calls, then the line of its reply, if it got that far.
func ticketRun(_ calls: [TestCall], reply: Data? = nil) -> Data {
    var lines: [JSONValue] = [["type": "system", "subtype": "init", "tools": ["tool_a"]]]
    for (place, call) in calls.enumerated() {
        let id = JSONValue.string("toolu_\(place)")
        lines.append([
            "type": "assistant",
            "message": [
                "role": "assistant",
                "content": [
                    ["type": "text", "text": "On it."],
                    ["type": "tool_use", "id": id, "name": .string(call.tool), "input": call.input],
                ],
            ],
        ])
        guard let answer = call.answer else { continue }
        let content: JSONValue =
            call.isPlain ? .string(answer) : [["type": "text", "text": .string(answer)]]
        lines.append([
            "type": "user",
            "message": [
                "role": "user",
                "content": [
                    [
                        "type": "tool_result", "tool_use_id": id, "content": content,
                        "is_error": .bool(call.failed),
                    ]
                ],
            ],
        ])
    }
    let encoder = JSONEncoder()
    var all = lines.map { (try? encoder.encode($0)) ?? Data() }
    if let reply { all.append(reply) }
    return Data(all.joined(separator: Data("\n".utf8)) + Data("\n".utf8))
}

// A run that wrote the text to PTF-0808 with the tests' write tool and says so.
func writtenRun(_ text: String) -> Data {
    ticketRun(
        [TestCall("mcp__board__update_item", ["id": "PTF-0808", "criteria": .string(text)])],
        reply: ticketOutput(#"{"outcome":"written"}"#))
}

private let old = "Given a PR from this repository\n- it runs the checks\n\nAnd nothing else runs"
private let new = "Given a PR from this repository\n- it runs all checks\n\nAnd nothing else runs"
private let write = "mcp__board__update"
private let read = "mcp__board__get"

private func json(_ value: JSONValue) -> String {
    String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self)
}

// The board's answer to a read of PTF-0808, with an ID of the board's own.
private func ticket(_ fields: [String: JSONValue]) -> TestCall {
    let base: [String: JSONValue] = ["key": "PTF-0808", "id": "8f3a-11", "title": "Run the checks"]
    return TestCall(
        read, ["query": "PTF-0808"], answer: json(.object(base.merging(fields) { _, new in new })))
}

private func update(_ text: String, id: JSONValue = "PTF-0808") -> TestCall {
    TestCall(write, ["id": id, "criteria": .string(text)])
}

private func outcome(
    _ calls: [TestCall], field: BoardField = .criteria,
    said: Result<BoardWrite, TicketJobFailure> = .success(.written)
) async -> Result<BoardWrite, TicketJobFailure> {
    let record = TicketRecord(String(decoding: ticketRun(calls), as: UTF8.self))
    let check = TicketWriteCheck(
        key: "PTF-0808", field: field, tool: write, expected: old, new: new)
    return await check.outcome(of: record, said: said)
}

@Suite("the check of what an apply job wrote", .testTimeLimit)
struct TicketRecordTests {
    @Test func theApprovedTextCountsAsWritten() async {
        let before = ticket(["criteria": .string(old)])
        let good: [[TestCall]] = [
            [before, update(new)],
            // Another kind of line break and blank space at the ends are no difference.
            [before, update(new.replacing("\n", with: "\r\n") + "\n")],
            // The key can be a part of an address, and in another case.
            [before, update(new, id: "https://board.example.com/browse/ptf-0808")],
            // A tool can take the board's own ID, which came back with the key, as a text or a
            // number, and have the fields further in.
            [before, update(new, id: "8f3a-11")],
            [
                ticket(["number": 4711, "criteria": .string(old)]),
                TestCall(write, ["number": 4711, "fields": ["criteria": .string(new)]]),
            ],
            // A list of changes, one of them the field's.
            [
                before,
                TestCall(
                    write,
                    ["id": "PTF-0808", "changes": [["set": "criteria", "to": .string(new)]]]),
            ],
            // A board whose answer is a page rather than JSON.
            [
                TestCall(read, ["id": "PTF-0808"], answer: "# PTF-0808\n\n\(old)\n\nOwner: a"),
                update(new),
            ],
            // A try the board refused, then one that went.
            [before, TestCall(write, ["criteria": .string("x")], failed: true), update(new)],
        ]
        for calls in good { await expectEqual(outcome(calls), .success(.written), "\(calls)") }
    }

    // Another text is never taken for the approved one, and a good write doesn't make up for one.
    @Test func anotherTextIsUnchecked() async {
        let before = ticket(["criteria": .string(old)])
        let bad = [
            new.replacing("all checks", with: "some checks"),
            new.replacing("\n\nAnd nothing else runs", with: ""), old, "Given a pull request",
        ]
        for text in bad {
            await expectEqual(outcome([before, update(text)]), .success(.unchecked), "\(text)")
        }
        await expectEqual(outcome([before, update(bad[0]), update(new)]), .success(.unchecked))
    }

    // A text in another form may well be right, but Bifrost can't confirm it.
    @Test func anotherFormIsUnchecked() async {
        let before = ticket(["criteria": .string(old)])
        let html = "<p>Given a PR from this repository</p><ul><li>it runs all checks</li></ul>"
        let lines: [JSONValue] = [
            "Given a PR from this repository", "it runs all checks", "And nothing else runs",
        ]
        let blocks = lines.map { JSONValue.object(["type": "text", "text": $0]) }
        let forms: [TestCall] = [
            update(html), update(new.replacing("- it", with: "* it")),
            TestCall(write, ["id": "PTF-0808", "criteria": .array(lines)]),
            TestCall(write, ["id": "PTF-0808", "criteria": ["content": .array(blocks)]]),
            // The run ended before the board answered.
            TestCall(write, ["id": "PTF-0808", "criteria": .string(new)], answer: nil),
        ]
        for call in forms {
            await expectEqual(outcome([before, call]), .success(.unchecked), "\(call)")
        }
    }

    // The right text on another ticket, or on one that can't be told, is never taken for written.
    @Test func theTicketHasToBeKnown() async {
        let before = ticket(["criteria": .string(old), "blocks": "PTF-0809"])
        for id: JSONValue in ["PTF-0809", "PTF-080", "77aa-02", 12] {
            await expectEqual(
                outcome([before, update(new, id: id)]), .success(.unchecked), "\(id)")
        }
        let bare = TestCall(write, ["criteria": .string(new)])
        await expectEqual(outcome([before, bare]), .success(.unchecked))
    }

    // On a board that keeps the criteria in the description, the whole description goes. It's only
    // right when the rest of it is as the board returned it, and the criteria alone would've
    // replaced everything else.
    @Test func theRestOfALongerTextHasToStay() async {
        func body(_ criteria: String, _ rest: String = "Some background.") -> String {
            "## Why\n\(rest)\n\n## Criteria\n\(criteria)\n\n## Notes\nNone"
        }
        let before = ticket(["description": .string(body(old))])
        await expectEqual(outcome([before, update(body(new))]), .success(.written))
        await expectEqual(outcome([before, update(body(new, "Less."))]), .success(.unchecked))
        await expectEqual(outcome([before, update(new)]), .success(.unchecked))
        // The same on a board that answers with a page, where Bifrost can't see what's around the
        // criteria. A description is a field of its own, so there it's fine.
        let page = TestCall(read, ["id": "PTF-0808"], answer: "# PTF-0808\n\n\(body(old))")
        let alone = TestCall(write, ["id": "PTF-0808", "description": .string(new)])
        await expectEqual(outcome([page, alone]), .success(.unchecked))
        await expectEqual(outcome([page, alone], field: .description), .success(.written))
    }

    // Many tools refuse an edit in plain words, with no error flag. The job reads that and leaves
    // its result out, so the write that matches doesn't make it written.
    @Test func aRefusalInPlainWordsIsNeverWritten() async {
        let before = ticket(["criteria": .string(old)])
        let refused = TestCall(
            write, ["id": "PTF-0808", "criteria": .string(new)],
            answer: "Error: you can't edit this ticket")
        await expectEqual(
            outcome([before, refused], said: .failure(.badResult)), .success(.unchecked))
    }

    // A write only counts when the job says so as well, however good it looks. With no write, the
    // job's word stands, unless it says written: then the board has to have shown the text.
    @Test func theJobAndTheRecordHaveToAgree() async {
        let before = ticket(["criteria": .string(old)])
        let ends: [Result<BoardWrite, TicketJobFailure>] = [
            .success(.changed), .failure(.badResult), .failure(.timeout), .failure(.stopped),
        ]
        let refused = TestCall(write, ["criteria": .string(new)], answer: "No", failed: true)
        for end in ends {
            await expectEqual(outcome([before, update(new)], said: end), .success(.unchecked))
            await expectEqual(outcome([before], said: end), end)
            await expectEqual(outcome([before, refused], said: end), end)
        }
        await expectEqual(outcome([before]), .success(.unchecked))
        await expectEqual(outcome([before, refused]), .success(.unchecked))
        await expectEqual(outcome([]), .success(.unchecked))
        // The field had the new text already.
        await expectEqual(outcome([ticket(["criteria": .string(new)])]), .success(.written))
    }

    @Test func theRecordReadsTheStepsAndTheReply() throws {
        let reply = ticketOutput(#"{"outcome":"written"}"#)
        let calls = [
            TestCall(read, ["id": "A-1"], answer: "a page", isPlain: true),
            TestCall(write, ["id": "A-1"], answer: "No", failed: true),
            TestCall(write, ["id": "A-1"], answer: nil),
        ]
        let output = String(decoding: ticketRun(calls, reply: reply), as: UTF8.self)
        // A last line that was cut off doesn't count.
        let cut = #"{"type":"assistant","message":{"content":[{"type":"tool_"#
        let record = TicketRecord(output + cut)
        expectEqual(record.calls.map(\.tool), [read, write, write])
        expectEqual(record.calls.map(\.answer), ["a page", "No", nil])
        expectEqual(record.calls.map(\.failed), [false, true, false])
        #expect(record.calls.allSatisfy { $0.input == ["id": "A-1"] })
        expectEqual(TicketJobResult.applied(record.reply), .success(.written))
        #expect(TicketRecord("not JSON").calls.isEmpty && TicketRecord("").reply.isEmpty)
    }
}
