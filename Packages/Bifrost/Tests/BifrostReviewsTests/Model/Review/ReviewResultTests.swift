// The strict check of result.json (docs/behaviour/reviews.md, "Review rounds"): one good file
// and one bad file per rule, for version 2 and for version 1. A refusal names a field or a limit
// only.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias D = ReviewData

// One bad file and the field or limit that its refusal names.
struct BadResultFile: CustomTestStringConvertible, Sendable {
    let reason: String
    let data: Data
    var testDescription: String { reason }

    init(_ reason: String, _ change: (inout [String: JSONValue]) -> Void) {
        self.reason = reason
        data = D.result(change)
    }

    init(_ reason: String, raw: String) {
        self.reason = reason
        data = Data(raw.utf8)
    }

    init(_ reason: String, comment change: (inout [String: JSONValue]) -> Void) {
        self.reason = reason
        data = D.result { D.comment(&$0, change) }
    }

    init(_ reason: String, v2 change: (inout [String: JSONValue]) -> Void) {
        self.reason = reason
        data = D.resultV2(change)
    }

    init(_ reason: String, finding change: (inout [String: JSONValue]) -> Void) {
        self.reason = reason
        data = D.resultV2 { D.finding(&$0, change) }
    }
}

private func long(_ count: Int) -> String { String(repeating: "x", count: count) }

// The version 1 files: the rules of the old form, which a round that started before an update
// still gives.
private let badFiles: [BadResultFile] = [
    BadResultFile("the result is not valid JSON", raw: "{\"version\": 1,"),
    BadResultFile("the result is not a JSON object", raw: "[1]"),
    BadResultFile("an unknown field") { $0["extra"] = 1 },
    BadResultFile("the summary field is missing") { $0["summary"] = nil },
    BadResultFile("the version field is not 1 or 2") { $0["version"] = 3 },
    BadResultFile("the version field is missing") { $0["version"] = nil },
    BadResultFile("the pr field is not this pull request") { $0["pr"] = "Owner-A/Repo-A#8" },
    BadResultFile("the headSha field is not the reviewed commit") {
        $0["headSha"] = .string(D.oldHex)
    },
    BadResultFile("the recommendation field is not approve, comment or request-changes") {
        $0["recommendation"] = "merge"
    },
    BadResultFile("the why field is not text") { $0["why"] = 1 },
    BadResultFile("the why field is empty") { $0["why"] = " \n " },
    BadResultFile("the why field has a control character") { $0["why"] = "Bad\u{7}" },
    BadResultFile("the why field has a control character") { $0["why"] = "Bad \u{202E}txt" },
    BadResultFile("the why field is longer than 300 characters") { $0["why"] = .string(long(301)) },
    BadResultFile("the summary field is not text") { $0["summary"] = .null },
    BadResultFile("the summary field is longer than 20,000 characters") {
        $0["summary"] = .string(long(20_001))
    },
    BadResultFile("the comments field is not a list") { $0["comments"] = "none" },
    BadResultFile("the comments field has more than 50 comments") {
        let one: JSONValue = [
            "path": "src/a.swift", "line": 11, "side": "RIGHT", "body": "Nit.",
        ]
        $0["comments"] = .array(Array(repeating: one, count: 51))
    },
    BadResultFile("comment 1 is not a JSON object") { $0["comments"] = [1] },
    BadResultFile("an unknown field", comment: { $0["url"] = "https://example.invalid" }),
    BadResultFile("comment 1 has no side field", comment: { $0["side"] = nil }),
    BadResultFile(
        "comment 1 is on a file that is not in the diff", comment: { $0["path"] = "b.swift" }),
    BadResultFile("comment 1 is on a binary file", comment: { $0["path"] = "img/logo.png" }),
    BadResultFile(
        "the line of comment 1 is not a whole number of 1 or more", comment: { $0["line"] = 0 }),
    BadResultFile(
        "the line of comment 1 is not a whole number of 1 or more",
        comment: { $0["line"] = 1.5 }),
    BadResultFile("the side of comment 1 is not LEFT or RIGHT", comment: { $0["side"] = "right" }),
    BadResultFile(
        "the startLine of comment 1 is not a whole number of 1 or more",
        comment: { $0["startLine"] = .null }),
    BadResultFile(
        "the startLine of comment 1 is not below its line", comment: { $0["startLine"] = 11 }),
    BadResultFile(
        "the startSide of comment 1 is not its side",
        comment: {
            $0["startLine"] = 10
            $0["startSide"] = "LEFT"
        }),
    BadResultFile(
        "comment 1 has a startSide with no startLine", comment: { $0["startSide"] = "RIGHT" }),
    BadResultFile("the body of comment 1 is not text", comment: { $0["body"] = 1 }),
    BadResultFile("the body of comment 1 is empty", comment: { $0["body"] = " \t" }),
    BadResultFile(
        "the body of comment 1 is longer than 10,000 characters",
        comment: { $0["body"] = .string(long(10_001)) }),
    BadResultFile(
        "the body of comment 1 has a control character", comment: { $0["body"] = "Bad\u{7}" }),
    BadResultFile("the summary field has a control character") {
        $0["recommendation"] = "approve"
        $0["summary"] = "Two \u{202E}small points."
        $0["comments"] = []
    },
    BadResultFile("the summary field has a control character") {
        $0["summary"] = "One bug \u{202E}blocks this."
    },
    BadResultFile("the summary field has a control character") {
        $0["recommendation"] = "comment"
        $0["summary"] = "One point.\u{7}"
    },
    BadResultFile("an Approve recommendation has line comments") {
        $0["recommendation"] = "approve"
    },
    BadResultFile("a Comment recommendation has no text") {
        $0["recommendation"] = "comment"
        $0["summary"] = "  "
        $0["comments"] = []
    },
    BadResultFile("the summary with the moved comments is longer than 65,536 characters") {
        // 7 comments outside the diff, of 10,000 characters each, move into the summary.
        let moved: JSONValue = [
            "path": "src/a.swift", "line": 99, "side": "RIGHT", "body": .string(long(10_000)),
        ]
        $0["comments"] = .array(Array(repeating: moved, count: 7))
    },
]

// The version 2 files.
private let badV2Files: [BadResultFile] = [
    BadResultFile("the version field is missing", v2: { $0["version"] = nil }),
    BadResultFile("the version field is not 1 or 2", v2: { $0["version"] = "2" }),
    BadResultFile("an unknown field", v2: { $0["comments"] = [] }),
    BadResultFile("the note field is missing", v2: { $0["note"] = nil }),
    BadResultFile("the summary field is missing", v2: { $0["summary"] = nil }),
    BadResultFile("the findings field is missing", v2: { $0["findings"] = nil }),
    BadResultFile("the pr field is not this pull request", v2: { $0["pr"] = "Owner-A/Repo-A#8" }),
    BadResultFile("the why field has a control character", v2: { $0["why"] = "bad\u{7}" }),
    BadResultFile("the note field is not text", v2: { $0["note"] = 1 }),
    BadResultFile("the note field is empty", v2: { $0["note"] = " \n\t " }),
    BadResultFile(
        "the note field is longer than 2,000 characters",
        v2: { $0["note"] = .string(long(2_001)) }),
    BadResultFile(
        "the note field has a control character", v2: { $0["note"] = "One.\u{202E}Two." }),
    BadResultFile("the note field has a control character", v2: { $0["note"] = "One.\r\nTwo." }),
    BadResultFile("the note field has a control character", v2: { $0["note"] = "One.\u{7}" }),
    BadResultFile("the summary field is not text", v2: { $0["summary"] = .null }),
    BadResultFile(
        "the summary field is longer than 20,000 characters",
        v2: { $0["summary"] = .string(long(20_001)) }),
    BadResultFile(
        "the summary field has a control character",
        v2: { $0["summary"] = "One bug \u{202E}blocks this." }),
    BadResultFile(
        "the summary field has a control character",
        v2: {
            $0["recommendation"] = "comment"
            $0["summary"] = "One point.\r\nAnother point."
        }),
    BadResultFile(
        "an Approve recommendation of a first review has a summary",
        v2: {
            $0["recommendation"] = "approve"
            $0["summary"] = "x"
        }),
    BadResultFile("the findings field is not a list", v2: { $0["findings"] = "none" }),
    BadResultFile(
        "the findings field has more than 50 findings",
        v2: {
            $0["findings"] = .array(Array(repeating: D.item("nit", body: "Nit."), count: 51))
        }),
    BadResultFile("finding 1 is not a JSON object", v2: { $0["findings"] = [1] }),
    BadResultFile("an unknown field", finding: { $0["url"] = "https://example.invalid" }),
    BadResultFile("finding 1 has no kind field", finding: { $0["kind"] = nil }),
    BadResultFile("finding 1 has no body field", finding: { $0["body"] = nil }),
    BadResultFile(
        "the kind of finding 1 is not bug, minor or nit", finding: { $0["kind"] = "style" }),
    BadResultFile(
        "finding 1 has only a part of its place",
        finding: {
            $0["line"] = nil
            $0["side"] = nil
        }),
    BadResultFile("finding 1 has only a part of its place", finding: { $0["path"] = nil }),
    BadResultFile(
        "finding 1 has only a part of its place",
        v2: { $0["findings"] = [["kind": "minor", "startLine": 3, "body": "A range."]] }),
    BadResultFile(
        "finding 1 is on a file that is not in the diff", finding: { $0["path"] = "b.swift" }),
    BadResultFile("finding 1 is on a binary file", finding: { $0["path"] = "img/logo.png" }),
    BadResultFile(
        "the line of finding 1 is not a whole number of 1 or more", finding: { $0["line"] = 0 }),
    BadResultFile(
        "the side of finding 1 is not LEFT or RIGHT", finding: { $0["side"] = "right" }),
    BadResultFile(
        "the startLine of finding 1 is not a whole number of 1 or more",
        finding: { $0["startLine"] = 0 }),
    BadResultFile(
        "the startLine of finding 1 is not below its line", finding: { $0["startLine"] = 11 }),
    BadResultFile(
        "the startSide of finding 1 is not its side",
        finding: {
            $0["startLine"] = 10
            $0["startSide"] = "LEFT"
        }),
    BadResultFile(
        "finding 1 has a startSide with no startLine", finding: { $0["startSide"] = "RIGHT" }),
    BadResultFile("the body of finding 1 is not text", finding: { $0["body"] = 1 }),
    BadResultFile("the body of finding 1 is empty", finding: { $0["body"] = " \n" }),
    BadResultFile(
        "the body of finding 1 is longer than 10,000 characters",
        finding: { $0["body"] = .string(long(10_001)) }),
    BadResultFile(
        "the body of finding 1 has a control character", finding: { $0["body"] = "Bad\u{7}" }),
    BadResultFile(
        "the body of finding 1 has a control character",
        finding: { $0["body"] = "Bad \u{202E}txt" }),
    BadResultFile(
        "the body of finding 2 has a control character",
        v2: {
            $0["findings"] = [
                D.item("bug", line: 11, body: "Line one.\n\tLine two."),
                D.item("nit", body: "Bad\u{1B}[31m"),
            ]
        }),
    BadResultFile(
        "a Request changes recommendation has no text",
        v2: {
            $0["summary"] = " "
            $0["findings"] = [D.item("nit", line: 12, body: "`three` says it better.")]
        }),
    BadResultFile(
        "a Comment recommendation has no text",
        v2: {
            $0["recommendation"] = "comment"
            $0["summary"] = ""
            $0["findings"] = []
        }),
    BadResultFile(
        "the summary with the moved comments is longer than 65,536 characters",
        v2: {
            // 7 findings outside the diff, of 10,000 characters each, move into the summary.
            let moved = D.item("minor", line: 99, body: long(10_000))
            $0["findings"] = .array(Array(repeating: moved, count: 7))
        }),
]

// A diff of src/upload.ts with hunks that show lines 10 to 13 and 39 to 42 of the head version:
// the diff of the example of the mode file.
private let uploadDiff = """
    diff --git a/src/upload.ts b/src/upload.ts
    index 1111111..2222222 100644
    --- a/src/upload.ts
    +++ b/src/upload.ts
    @@ -10,3 +10,4 @@ export class Upload {
       const a = 1;
    -  let n = 0;
    +  let n = 3;
    +  let wait = 100;
       const b = 2;
    @@ -38,3 +39,4 @@ export class Upload {
       try {
    +    log(`retry ${n} of 3`);
         await send();
       }
    @@ -50,2 +51,12 @@ export class Upload {
       }
    +  waitBeforeRetry(count: number) {
    +    const longest = 4000;
    +    let time = 100;
    +    for (let i = 0; i < count; i++) {
    +      time = time * 2;
    +    }
    +    if (time > longest) time = longest;
    +    time += Math.random() * 50;
    +    return sleep(time);
    +  }
     }

    """

// The text of the Bifrost mode file of the review skill in the repo.
private func reviewModeFile() throws -> String {
    try String(
        contentsOf: try Repo.root().appending(
            path: "App/Bifrost/Resources/bifrost-skills/skills/bifrost-review/bifrost-mode.md"),
        encoding: .utf8)
}

// The words of the mode file with each run of white space as one space, so a phrase that wraps
// to the next line still matches.
private func reviewModeWords() throws -> String {
    try reviewModeFile().split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

@Suite("the check of the result file", .testTimeLimit)
struct ReviewResultTests {
    // A good version 1 file gives only the known fields: the reason on one line, a summary with
    // only white space as no summary, and the range of a comment as the place of a bug.
    @Test func aGoodFileGivesTheOutcome() throws {
        let data = D.result {
            $0["why"] = "  The check\n is   off by one. "
            D.comment(&$0) {
                $0["startLine"] = 10
                $0["startSide"] = "RIGHT"
            }
        }
        let outcome = try ReviewResult.check(data, input: try D.input()).get()
        expectEqual(outcome.recommendation, .requestChanges)
        expectEqual(outcome.reason, "The check is off by one.")
        expectEqual(outcome.summary, "One bug blocks this.")
        expectEqual(
            outcome.findings,
            [
                D.finding(.bug, line: 11, startLine: 10, body: "Use `<` here.", onDiff: true)
            ])
        let approve = D.result {
            $0["recommendation"] = "approve"
            $0["summary"] = "  "
            $0["comments"] = []
        }
        let nothing = try ReviewResult.check(approve, input: try D.input()).get()
        #expect(nothing.summary == "" && nothing.findings.isEmpty)
    }

    // A version 2 file gives the note as written, with its line break and its tab, and each
    // finding with its kind, its place and its body.
    @Test func aVersion2FileGivesTheNoteAndTheFindings() throws {
        let data = D.resultV2 {
            $0["why"] = " the new limit\n check is off by one "
            $0["note"] = "Line one.\n\tLine two."
            $0["findings"] = [
                D.item("bug", line: 11, body: "Use `<` here."),
                [
                    "kind": "minor", "path": "src/a.swift", "line": 11, "side": "RIGHT",
                    "startLine": 10, "startSide": "RIGHT", "body": "The two lines repeat it.",
                ],
                D.item("nit", line: 12, body: "`three` says it better."),
                D.item("minor", body: "The PR does not update the limit docs."),
            ]
        }
        let outcome = try ReviewResult.check(data, input: try D.input()).get()
        expectEqual(
            outcome,
            ReviewOutcome(
                recommendation: .requestChanges, reason: "the new limit check is off by one",
                note: "Line one.\n\tLine two.", summary: "One bug blocks this.",
                findings: [
                    D.finding(.bug, line: 11, body: "Use `<` here.", onDiff: true),
                    D.finding(
                        .minor, line: 11, startLine: 10, body: "The two lines repeat it.",
                        onDiff: true),
                    D.finding(.nit, line: 12, body: "`three` says it better.", onDiff: true),
                    D.finding(.minor, body: "The PR does not update the limit docs."),
                ]))
        expectEqual(outcome.draftFindings.map(\.kind), [.bug, .minor, .minor])
        // An Approve has no summary, and its findings can be only nits.
        let approve = D.resultV2 {
            $0["recommendation"] = "approve"
            $0["summary"] = " "
            $0["findings"] = [D.item("nit", line: 12, body: "`three` says it better.")]
        }
        let nits = try ReviewResult.check(approve, input: try D.input()).get()
        #expect(nits.summary == "" && nits.findings.map(\.kind) == [.nit])
    }

    // The agent can copy the nulls of an earlier finding, and what it says about an earlier one is
    // never worth the whole review.
    @Test func whatComesFromAnEarlierFindingRefusesNothing() throws {
        let data = D.resultV2 {
            $0["findings"] = [
                [
                    "kind": "bug", "path": "src/a.swift", "line": 11, "side": "RIGHT",
                    "startLine": .null, "earlier": "f-1", "rule": "r-1",
                    "body": "Use `<` here.",
                ],
                [
                    "kind": "minor", "path": .null, "line": .null, "side": .null,
                    "startLine": .null, "earlier": 7, "rule": [], "body": "No goal.",
                ],
            ]
        }
        let findings = try ReviewResult.check(data, input: try D.input()).get().findings
        var known = D.finding(.bug, line: 11, body: "Use `<` here.", onDiff: true)
        (known.earlier, known.rule) = ("f-1", "r-1")
        expectEqual(findings, [known, D.finding(.minor, body: "No goal.")])
    }

    // onDiff is true only when a hunk of the diff of the round shows the place of the finding, on
    // its side: a line of the head version, or a deleted line with its number in the base.
    @Test func eachFindingKnowsIfTheDiffShowsIt() throws {
        let data = D.resultV2 {
            $0["findings"] = [
                D.item("bug", line: 12, body: "In the hunk."),
                D.item("bug", line: 11, side: "LEFT", body: "A deleted line."),
                D.item("bug", line: 14, side: "LEFT", body: "Past the base lines of the hunk."),
                D.item("bug", line: 99, body: "Out of the hunk."),
                D.item("minor", body: "On the whole PR."),
            ]
        }
        let outcome = try ReviewResult.check(data, input: try D.input()).get()
        expectEqual(outcome.findings.map(\.onDiff), [true, true, false, false, false])
        expectEqual(outcome.findings.map { $0.comment != nil }, [true, true, false, false, false])
    }

    // A bug asks for changes, whether it's new, was there before or has a rule. A result that says
    // something else contradicts itself.
    @Test(arguments: ["approve", "comment"], ["", "earlier", "rule"])
    func onlyRequestChangesHasABug(_ verdict: String, _ field: String) throws {
        func result(_ verdict: String) -> Data {
            D.resultV2 {
                $0["recommendation"] = .string(verdict)
                $0["summary"] = ""
                var bug = D.item("bug", line: 11, body: "Use `<` here.").object ?? [:]
                if !field.isEmpty { bug[field] = "one" }
                $0["findings"] = [.object(bug)]
            }
        }
        let name = verdict == "approve" ? "Approve" : "Comment"
        expectEqual(
            ReviewResult.check(result(verdict), input: try D.input()).refusal?.message,
            "a finding is a bug, but the recommendation is \(name)")
        expectEqual(
            ReviewResult.check(result("request-changes"), input: try D.input()).refusal, nil)
    }

    // An approval can still tell the author of a PR you've reviewed before that a small point of
    // yours is open. It doesn't have to.
    @Test(arguments: ["The log line still counts from zero.", ""])
    func anApproveAfterAnotherReviewCanHaveAText(_ text: String) throws {
        var input = try D.input()
        input.lastReview = ViewerReview(state: .changesRequested)
        let data = D.resultV2 {
            $0["recommendation"] = "approve"
            $0["summary"] = .string(text)
            $0["findings"] = []
        }
        let outcome = try ReviewResult.check(data, input: input).get()
        #expect(outcome.recommendation == .approve && outcome.summary == text)
    }

    // One you dismissed stays dismissed whatever the agent calls it, so it decides nothing.
    @Test func aBugYouDismissedNeedsNoChanges() throws {
        let bug = D.finding(.bug, line: 11, body: "Use `<` here.", onDiff: true)
        func check(_ state: EarlierFinding.State) throws -> ResultRefusal? {
            var input = try D.input()
            input.earlierFindings = [
                EarlierFinding(id: "one", state: state, finding: bug, commit: try D.commit())
            ]
            let data = D.resultV2 {
                $0["recommendation"] = "approve"
                $0["summary"] = ""
                var again = D.item("bug", line: 11, body: "Use `<` here.").object ?? [:]
                again["earlier"] = "one"
                $0["findings"] = [.object(again)]
            }
            return ReviewResult.check(data, input: input).refusal
        }
        #expect(try check(.dismissed) == nil)
        #expect(try check(.open) != nil)
        #expect(try check(.sent) != nil)
    }

    // An old Approve held its minor points in the summary. That summary is now one minor finding
    // on the whole PR, so it shows in the Review panel and is never posted unseen.
    @Test func aVersion1ApproveSummaryReadsAsOneMinorFinding() throws {
        let approve = D.result {
            $0["recommendation"] = "approve"
            $0["summary"] = "Two small points."
            $0["comments"] = []
        }
        let outcome = try ReviewResult.check(approve, input: try D.input()).get()
        #expect(outcome.note == "" && outcome.summary == "")
        expectEqual(
            outcome.findings,
            [
                Finding(kind: .minor, place: nil, body: "Two small points.", onDiff: false)
            ])
        let blank = D.result {
            $0["recommendation"] = "approve"
            $0["summary"] = " \n"
            $0["comments"] = []
        }
        try expectEqual(ReviewResult.check(blank, input: try D.input()).get().findings, [])
    }

    // A version 1 Request changes file reads as before: its summary, and each comment as a bug
    // with the place and the body of the comment. It has no note.
    @Test func aVersion1RequestChangesFileStillReads() throws {
        let outcome = try ReviewResult.check(D.result(), input: try D.input()).get()
        expectEqual(
            outcome,
            ReviewOutcome(
                recommendation: .requestChanges, reason: "The new limit check is off by one.",
                note: "", summary: "One bug blocks this.",
                findings: [D.finding(.bug, line: 11, body: "Use `<` here.", onDiff: true)]))
        let outside = D.result { D.comment(&$0) { $0["line"] = 99 } }
        let moved = try ReviewResult.check(outside, input: try D.input()).get()
        expectEqual(moved.findings, [D.finding(.bug, line: 99, body: "Use `<` here.")])
    }

    // One failed rule refuses the whole file, with the field or the limit of the rule.
    @Test(arguments: badFiles + badV2Files)
    func eachRuleRefusesItsBadFile(_ bad: BadResultFile) throws {
        let result = ReviewResult.check(bad.data, input: try D.input())
        expectEqual(result, .failure(ResultRefusal(bad.reason)))
    }

    // The token of the round has to come back in the round field, so a result of another session
    // never counts.
    @Test func theTokenOfTheRoundMustComeBack() throws {
        let input = try D.input()
        #expect((try? ReviewResult.check(D.result(), input: input).get()) != nil)
        expectEqual(
            ReviewResult.check(D.result { $0["round"] = nil }, input: input),
            .failure(ResultRefusal("the round field is missing")))
        expectEqual(
            ReviewResult.check(D.result { $0["round"] = "t-2" }, input: input),
            .failure(ResultRefusal("the round field is not this review round")))
        #expect((try? ReviewResult.check(D.resultV2(), input: input).get()) != nil)
        expectEqual(
            ReviewResult.check(D.resultV2 { $0["round"] = nil }, input: input),
            .failure(ResultRefusal("the round field is missing")))
        expectEqual(
            ReviewResult.check(D.resultV2 { $0["round"] = "t-2" }, input: input),
            .failure(ResultRefusal("the round field is not this review round")))
    }

    // A file over 1 MiB is refused before the decode.
    @Test func aFileOverTheLimitIsRefused() throws {
        let data = Data(repeating: UInt8(ascii: " "), count: ReviewResult.maxBytes + 1)
        expectEqual(
            ReviewResult.check(data, input: try D.input()),
            .failure(ResultRefusal("the result is larger than 1,048,576 bytes")))
    }

    // The reason of a refusal never holds text from the file: a secret in a bad field, a bad
    // path and a bad key name never show.
    @Test func theReasonNeverHoldsTextFromTheFile() throws {
        let secret = "SECRET-TEXT-FROM-THE-FILE"
        let files = [
            D.result { $0["why"] = .string(secret + "\u{1}") },
            D.result { $0["pr"] = .string(secret) },
            D.result { $0[secret] = 1 },
            D.result { D.comment(&$0) { $0["path"] = .string(secret) } },
            D.result { D.comment(&$0) { $0["side"] = .string(secret) } },
            Data("{\"\(secret)\": ".utf8),
            D.resultV2 { $0["version"] = .string(secret) },
            D.resultV2 { $0["note"] = .string(secret + "\u{7}") },
            D.resultV2 { D.finding(&$0) { $0["kind"] = .string(secret) } },
            D.resultV2 { D.finding(&$0) { $0["path"] = .string(secret) } },
            D.resultV2 { D.finding(&$0) { $0[secret] = 1 } },
            D.resultV2 { D.finding(&$0) { $0["body"] = .string(secret + "\u{202E}") } },
        ]
        for data in files {
            let refusal = try #require(ReviewResult.check(data, input: try D.input()).failure)
            #expect(!refusal.message.contains(secret))
            #expect(!RoundFailure.badResult(refusal).message.contains(secret))
        }
        let note = D.resultV2 { $0["note"] = .string(secret + "\u{7}") }
        expectEqual(
            ReviewResult.check(note, input: try D.input()),
            .failure(ResultRefusal("the note field has a control character")))
    }

    // The example of the mode file is a good version 2 result, so Claude copies a form that
    // passes the check. The mode file names each field of the result.
    @Test func theModeFileExampleIsAGoodVersion2Result() throws {
        let mode = try reviewModeFile()
        let start = try #require(mode.range(of: "```json\n"))
        let end = try #require(mode.range(of: "\n```", range: start.upperBound..<mode.endIndex))
        let example = Data(mode[start.upperBound..<end.lowerBound].utf8)
        var input = try D.input(diff: DiffLines.parse(uploadDiff))
        input.pr = try D.pr("example-org/api#7")
        input.headSHA = try D.commit(String(repeating: "a", count: 40))
        input.round = "0f8a2c1e-5b7d-4c3a-9e21-6d4b8f0a1c2e"
        let link = "https://github.com/example-org/api/pull/7#discussion_r101"
        input.discussion.comments = [
            Discussion.Comment(
                url: link,
                said: Discussion.Remark(
                    author: "user-b", by: .other, isNew: false, body: "It stops at the first."))
        ]
        let outcome = try ReviewResult.check(example, input: input).get()
        #expect(outcome.recommendation == .comment && outcome.summary == "")
        #expect(!outcome.note.isEmpty)
        expectEqual(outcome.findings.map(\.kind), [.minor, .minor, .minor])
        expectEqual(outcome.findings.map(\.onDiff), [true, true, true])
        expectEqual(outcome.findings.map(\.raised?.login), [nil, nil, "user-b"])
        #expect(outcome.reason.first?.isLowercase == true && outcome.reason.last != ".")
        let names = [
            "version", "pr", "headSha", "round", "recommendation", "why", "note", "summary",
            "findings", "kind", "path", "line", "side", "startLine", "startSide", "body", "bug",
            "minor", "nit", "earlier", "rule", "thread",
        ]
        for name in names {
            #expect(mode.contains("`\(name)`"), "\(name)")
        }
    }

    // What the input holds beside the PR itself, each with its name in the mode file, and the
    // lines of the diff as Bifrost really writes them, so the agent copies a place that's there.
    @Test func theModeFileSaysWhatEachPartOfTheInputMeans() throws {
        let mode = try reviewModeFile()
        let names = [
            "review.kind", "review.note", "review.lastRound", "review.hasNewerCommits",
            "earlier.findings", "draft", "discussion", "rules", "checks", "files.fullDiff",
            "files.sinceDiff", "files.discussion",
        ]
        for name in names {
            #expect(mode.contains("- `\(name)`: "), "\(name)")
        }
        for state in ["open", "dismissed", "draft", "sent"] {
            #expect(mode.contains("- `\(state)`: "), "\(state)")
        }
        let diff = """
            diff --git a/src/upload.ts b/src/upload.ts
            --- a/src/upload.ts
            +++ b/src/upload.ts
            @@ -38,2 +40,2 @@
            -  log("retry")
            +  log(`retry ${count}`)
               return send(file)

            """
        let places = DiffLines.numbered(diff).split(separator: "\n").filter { $0.contains("| ") }
        expectEqual(places.count, 3)
        for place in places { #expect(mode.contains("\n\(place)\n"), "\(place)") }
    }

    // Bifrost shows the reason after "Claude suggests: <recommendation> - " and adds the
    // punctuation, so the mode file asks for one short clause in lower case with no full stop.
    // Every text of a review follows the writing guide, and none says that a test ran.
    @Test func theModeFileAsksForAShortLowerCaseWhy() throws {
        let mode = try reviewModeWords()
        #expect(mode.contains("as one short clause on one line"))
        #expect(
            mode.contains("Start it with a lower-case letter, and put no full stop at the end."))
        #expect(
            mode.contains(
                "Read `files.rules` before you write the reason, the note, the summary and the "
                    + "findings"))
        #expect(mode.contains("Never write that you ran the tests"))
    }

    // The writing guide gives the voice of a review. The mode file must not bring back one fixed
    // shape for each comment, and it must not pass its own controlled style on to the review.
    @Test func theModeFileLeavesTheVoiceToTheGuide() throws {
        let mode = try reviewModeWords()
        #expect(!mode.contains("what goes wrong and the fix"))
        #expect(mode.contains("Do not copy that style into the review, or into what you say"))
    }
}

extension Result {
    fileprivate var failure: Failure? {
        if case .failure(let failure) = self { failure } else { nil }
    }
}
