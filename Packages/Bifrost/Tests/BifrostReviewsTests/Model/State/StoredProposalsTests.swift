import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The kinds of a stored question (docs/behaviour/reviews.md, "The state"): a plain question, or a
// proposal with a held change, a ticket edit, a held reply or choices. An entry from before
// proposals has only its text, and it still reads as a plain question.

private let asked = Date(timeIntervalSince1970: 1_794_000_000)
private let seen = Date(timeIntervalSince1970: 1_794_000_060)

private func read(_ value: JSONValue) -> Question? {
    var dropped = DroppedFields()
    return Question(stored: value, dropped: &dropped)
}

private func change(_ paths: [String] = ["src/a.swift"]) throws -> HeldChange {
    HeldChange(
        owner: try Rows.node("PRRT_1"), commit: try Rows.commit("1"), base: try Rows.commit("2"),
        message: "Default every job to read-only", paths: paths,
        stat: DiffStat(files: paths.count, added: 3, removed: 1))
}

private func ticket(texts: TicketTexts? = nil, prepareFailed: Bool = false) -> TicketEdit {
    TicketEdit(
        key: "PTF-0808", field: .criteria, change: "add 'except draft PRs' to the first criterion",
        reply: "I've added that to the ticket.", texts: texts, prepareFailed: prepareFailed)
}

private let picks = [
    Choice(label: "Keep the old name", suggested: true),
    Choice(label: "Reply that it isn't worth it", suggested: false),
]

// One ask of each case, so a test that walks them covers every kind.
private func everyAsk() throws -> [Ask] {
    [
        .question(.asked), .question(.offLimits), .question(.unrelatedTicket),
        .change(try change()), .ticket(ticket()), .reply("It's accurate, the job never writes."),
        .choices(picks),
    ]
}

private func question(_ ask: Ask, line: String? = nil, outOfDate: Bool = false) -> Question {
    Question(
        text: "The reviewer wants every job to default to read-only.", ask: ask, line: line,
        place: "src/a.swift line 3", at: asked, seenUntil: seen, outOfDate: outOfDate)
}

@Suite("the stored question kinds", .testTimeLimit)
struct StoredProposalsTests {
    // A held change keeps room for the trailer of "Add an AI co-author line to commits", so the
    // longest message a session can write still reads back with it (docs/behaviour/reviews.md,
    // "AI credit").
    @Test func theLongestMessageWithItsCoAuthorReadsBack() throws {
        let long = String(repeating: "m", count: RequestResult.maxMessage)
        for model in ModelChoice.allCases {
            var held = try change()
            held.message = Attribution.commitMessage(long, coAuthor: CoAuthor(model))
            let original = question(.change(held))
            var dropped = DroppedFields()
            #expect(Question(stored: original.stored, dropped: &dropped) == original)
        }
    }

    // An entry of state.json from before proposals has only the old keys, and it reads as a plain
    // question that the card shows with its own text as the summary.
    @Test func anOldFlatQuestionReadsAsAPlainQuestion() throws {
        let file = """
            {"question": "Keep the old name?", "where": "src/a.swift line 3",
             "at": 1794000000000, "seenUntil": 1794000060000}
            """
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(file.utf8))
        var dropped = DroppedFields()
        let old = try #require(Question(stored: value, dropped: &dropped))
        #expect(old.ask == .question(.asked))
        #expect(old.line == nil)
        #expect(old.outOfDate == false)
        #expect(old.text == "Keep the old name?")
        #expect(old.place == "src/a.swift line 3" && old.at == asked && old.seenUntil == seen)
        #expect(dropped.names.isEmpty)
    }

    @Test func eachKindKeepsItsFieldsThroughASave() throws {
        var kept = try everyAsk().map { question($0) }
        let texts = TicketTexts(
            current: String(repeating: "c", count: TicketTexts.maxText), new: "The new criterion.")
        kept += [
            question(.ticket(ticket(texts: texts, prepareFailed: true)), line: "It's a small fix."),
            question(.change(try change()), line: "It's accurate.", outOfDate: true),
            question(.ticket(ticket(texts: TicketTexts(current: "", new: "")))),
            question(.reply(String(repeating: "r", count: RequestResult.maxReply))),
            question(.question(.offLimits), line: String(repeating: "l", count: Question.maxLine)),
        ]
        var longest = ticket()
        longest.key = String(repeating: "K", count: TicketEdit.maxKey)
        longest.change = String(repeating: "x", count: TicketEdit.maxChange)
        kept.append(question(.ticket(longest)))
        kept.append(
            question(
                .choices([
                    Choice(label: String(repeating: "a", count: Choice.maxLabel), suggested: false),
                    Choice(label: "Two", suggested: false), Choice(label: "Three", suggested: true),
                    Choice(label: "Four", suggested: false),
                ])))
        for original in kept {
            var dropped = DroppedFields()
            #expect(Question(stored: original.stored, dropped: &dropped) == original)
            #expect(dropped.names.isEmpty)
        }
    }

    // A choice from before details reads as it did, and one without a detail is saved the same way.
    // A detail that can't be read goes by itself, as it's only there to read.
    @Test func aChoiceKeepsItsDetail() throws {
        let bare: JSONValue = ["label": "Drop it"]
        let plain = Choice(label: "Drop it", suggested: false)
        #expect(Choice(stored: bare) == plain && plain.stored == bare)
        var full = plain
        full.detail = String(repeating: "d", count: Choice.maxDetail)
        #expect(Choice(stored: full.stored) == full)
        #expect(Choice(stored: ["label": "Drop it", "detail": 7]) == plain)
        full.detail? += "d"
        #expect(Choice(stored: full.stored) == plain)
    }

    // The two marks are only in the file when they're true, so an older Bifrost reads the rest as
    // before.
    @Test func aTicketKeepsItsDoubtAndItsLength() throws {
        let ask = try #require(question(.ticket(ticket())).stored.object?["ask"]?.object)
        #expect(ask["doubtful"] == nil && ask["tooLong"] == nil)
        var long = ticket(prepareFailed: true)
        long.tooLong = true
        var doubtful = ticket(texts: TicketTexts(current: "Old.", new: "New."))
        doubtful.doubtful = true
        for edit in [long, doubtful] {
            #expect(read(question(.ticket(edit)).stored) == question(.ticket(edit)))
        }
    }

    // A bad ask refuses the whole question, as a bad text does: Bifrost never shows a card, or
    // applies a change, from a damaged entry.
    @Test func aDamagedAskDropsTheQuestion() throws {
        let good = question(.change(try change())).stored
        #expect(read(good) != nil)
        func with(_ field: String, _ value: JSONValue) throws -> JSONValue {
            var fields = try #require(good.object)
            fields[field] = value
            return .object(fields)
        }
        func ask(_ ask: Ask, _ field: String, _ value: JSONValue) throws -> JSONValue {
            var fields = try #require(ask.stored.object)
            fields[field] = value
            return try with("ask", .object(fields))
        }
        func choices(_ list: [JSONValue]) throws -> JSONValue {
            try ask(.choices(picks), "choices", .array(list))
        }
        let one: JSONValue = ["label": "One", "suggested": true]
        let other: JSONValue = ["label": "Other"]
        let longLabel: JSONValue = ["label": .string(String(repeating: "a", count: 101))]
        let damaged: [JSONValue] = [
            try ask(.question(.asked), "kind", "status"),
            try ask(.question(.asked), "reason", "curious"),
            try ask(.change(try change()), "sha", "xyz"),
            try ask(.change(try change()), "base", "xyz"),
            try ask(.change(try change()), "owner", ""),
            try ask(.change(try change()), "paths", []),
            try ask(.change(try change()), "stat", ["files": 1, "added": -1, "removed": 0]),
            try choices([one]),
            try choices([one, other, other, other, other]),
            try choices([one, one]),
            try choices([other, other]),
            try choices([one, longLabel]),
            try ask(.ticket(ticket()), "key", .string(String(repeating: "K", count: 41))),
            try ask(.ticket(ticket()), "field", "status"),
            try ask(.ticket(ticket()), "change", .string(String(repeating: "x", count: 301))),
            try ask(.ticket(ticket()), "texts", ["current": "", "new": 3]),
            try ask(.ticket(ticket()), "prepareFailed", "yes"),
            try ask(.ticket(ticket()), "tooLong", "yes"),
            try ask(.ticket(ticket()), "doubtful", "yes"),
            try ask(.reply("Fine."), "text", .string(String(repeating: "r", count: 4_001))),
            try with("ask", "change"),
            try with("proposal", .string(String(repeating: "l", count: 301))),
        ]
        for value in damaged {
            #expect(read(value) == nil, "\(value)")
        }
    }

    @Test func outOfDateIsSavedOnlyWhenTrue() throws {
        let current = question(.change(try change()))
        #expect(current.stored.object?["outOfDate"] == nil)
        let stale = question(.change(try change()), outOfDate: true)
        #expect(stale.stored.object?["outOfDate"] == .bool(true))
        #expect(read(stale.stored)?.outOfDate == true)
        // A flag of the wrong form costs only that flag.
        var fields = try #require(stale.stored.object)
        fields["outOfDate"] = "yes"
        var dropped = DroppedFields()
        #expect(Question(stored: .object(fields), dropped: &dropped)?.outOfDate == false)
        #expect(dropped.names == ["prs.questions.outOfDate"])
    }

    // Only a workflow or action at the root of the repository counts, with any case.
    @Test func aHeldChangeKnowsWhenItTouchesAWorkflow() throws {
        #expect(try !change(["src/a.swift", "docs/.github/workflows/ci.yml"]).touchesWorkflow)
        #expect(try change(["src/a.swift", ".github/workflows/ci.yml"]).touchesWorkflow)
        #expect(try change([".github/actions/setup/action.yml"]).touchesWorkflow)
        #expect(try change([".GitHub/Workflows/ci.yml"]).touchesWorkflow)
    }

    // Every kind but a plain question is a proposal. A held change, a ticket edit and a held reply
    // are ready to apply as they are, while choices still wait for a pick, so only those three
    // count as ready for the panel's intro.
    @Test func eachAskKnowsWhetherItIsAProposalAndWhetherItIsReady() throws {
        for ask in try everyAsk() {
            switch ask {
            case .question:
                #expect(!ask.isProposal && !ask.allReady, "\(ask)")
            case .change, .ticket, .reply:
                #expect(ask.isProposal && ask.allReady, "\(ask)")
            case .choices:
                #expect(ask.isProposal && !ask.allReady, "\(ask)")
            }
        }
    }

    // A round stores the session's plain question as off-limits, because since proposals the
    // session asks one only for a comment that wants it to break its rules. Only an entry from
    // before proposals reads as asked.
    @MainActor @Test func aNewNeedsYouQuestionIsOffLimits() throws {
        let member = Rows.person("user-b")
        let full = FullPR(
            key: try ReviewData.pr(), author: Rows.viewer, headSHA: try ReviewData.commit(),
            threads: [
                FullThread(
                    thread: try Rows.thread("PRRT_1", by: member), isOutdated: false, diffHunk: "",
                    viewerCanReply: true)
            ])
        for item in try ["PRRT_1", "PRRT_9"].map(Rows.node) {
            let made = RequestRound.question(
                "Can I read the other repo?", item: item, full: full, at: asked, seenUntil: seen)
            #expect(made.ask == .question(.offLimits) && made.line == nil && !made.outOfDate)
        }
    }
}
