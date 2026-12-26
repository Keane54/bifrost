// Whether an Apply is still wanted, what's left once it went and whom it asks for a new review
// (docs/behaviour/reviews.md, "The push and the writes"), on plain values.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the writes of an Apply", .testTimeLimit)
struct ApplyOutboxTests {
    private static let member = Rows.person("user-b")

    private static func full(
        _ threads: [PRThread], comments: [PRComment] = [], decisions: [FullPR.Decision] = []
    ) throws -> FullPR {
        var full = FullPR(
            key: try ReviewData.pr(), author: Rows.viewer, headSHA: try ReviewData.commit(),
            threads: threads.map {
                FullThread(thread: $0, isOutdated: false, diffHunk: "", viewerCanReply: true)
            }, comments: comments)
        full.decisions = decisions
        return full
    }

    private static func held(_ owner: String = "PRRT_1") throws -> HeldChange {
        HeldChange(
            owner: try Rows.node(owner), commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: a", paths: ["a.txt"],
            stat: DiffStat(files: 1, added: 1, removed: 0))
    }

    private static func question(_ ask: Ask, _ mark: ThreadMark? = nil) -> Question {
        Question(
            text: "Why?", ask: ask, place: "a.txt", at: Rows.at(-30), seenUntil: Rows.at(-120),
            thread: mark)
    }

    // MARK: - Whether it may still go

    private static func why(
        _ items: [String], _ full: FullPR, marks: [String: ThreadMark] = [:], ask: Ask? = nil,
        known: [String: Date] = [:], isNeeded: Bool = false
    ) throws -> RoundFailure? {
        let ask = try ask ?? .change(held())
        let ids = try items.map(Rows.node)
        return ApplyNeed.refusal(
            ids, full: full,
            questions: Dictionary(
                uniqueKeysWithValues: ids.map { ($0, question(ask, marks[$0.text])) }),
            seen: Dictionary(uniqueKeysWithValues: ids.map { ($0, Rows.at(-120)) }),
            known: Dictionary(
                uniqueKeysWithValues: try known.map { (try Rows.node($0.key), $0.value) }),
            viewer: "VIEWER-A", isNeeded: isNeeded)
    }

    // An open conversation that nobody added to is what lets it go, and one of them is enough.
    @Test func itGoesWhileOneOfItsConversationsIsOpen() throws {
        func thread(_ id: String, _ resolved: Bool?) throws -> PRThread {
            try Rows.thread(id, by: Self.member, resolved: resolved)
        }
        let open = try thread("PRRT_1", false), over = try thread("PRRT_2", true)
        let both = try Self.full([open, over])
        try #expect(Self.why(["PRRT_1"], both) == nil)
        try expectEqual(Self.why(["PRRT_2"], both), .alreadyResolved)
        try #expect(Self.why(["PRRT_2", "PRRT_1"], both) == nil)
        try expectEqual(Self.why(["PRRT_9"], both), .commentGone)
        try #expect(Self.why(["PRRT_9", "PRRT_1"], both) == nil)
        try expectEqual(Self.why(["PRRT_9", "PRRT_2"], both), .alreadyResolved)
        // Another conversation of a submission waits for it.
        try #expect(Self.why(["PRRT_2"], both, isNeeded: true) == nil)
        try #expect(Self.why([], both) == nil)
        // One that GitHub says nothing about holds up all of them.
        let unsaid = try Self.full([open, try thread("PRRT_2", nil)])
        try expectEqual(Self.why(["PRRT_1", "PRRT_2"], unsaid), .notChecked)
        var cut = open
        cut.commentsCut = true
        try expectEqual(Self.why(["PRRT_1"], Self.full([cut])), .notChecked)
    }

    // What the user brought back goes, but a reply has nowhere to go without its comment.
    @Test func whatTheUserBroughtBackGoes() throws {
        let over = try Self.full([
            try Rows.thread("PRRT_1", by: Self.member, resolved: true)
        ])
        let back = ["PRRT_1": ThreadMark.broughtBack]
        try #expect(Self.why(["PRRT_1"], over, marks: back) == nil)
        try expectEqual(Self.why(["PRRT_1"], over, marks: ["PRRT_1": .reopened]), .alreadyResolved)
        try #expect(Self.why(["PRRT_1"], Self.full([]), marks: back) == nil)
        try expectEqual(
            Self.why(["PRRT_1"], Self.full([]), marks: back, ask: .reply("No.")), .commentGone)
    }

    // The click after the one that showed it goes, until it's edited again.
    @Test func aNewCommentIsShownBeforeAnythingGoes() throws {
        let viewer = Rows.person(Rows.viewer)
        let theirs = try Rows.comment("C_1", by: Rows.person("user-c"), at: Rows.at(-20))
        let mine = try Rows.comment("C_2", by: viewer, at: Rows.at(-10))
        func full(_ replies: [PRComment]) throws -> FullPR {
            try Self.full([try Rows.thread("PRRT_1", by: Self.member, replies: replies)])
        }
        try expectEqual(
            Self.why(["PRRT_1"], full([theirs])),
            .newComment(theirs, isYours: false, isEdit: false))
        try expectEqual(
            Self.why(["PRRT_1"], full([mine])), .newComment(mine, isYours: true, isEdit: false))
        try #expect(Self.why(["PRRT_1"], full([theirs]), known: ["C_1": Rows.at(-20)]) == nil)
        var edited = theirs
        edited.editedAt = Rows.at(-5)
        try expectEqual(
            Self.why(["PRRT_1"], full([edited]), known: ["C_1": Rows.at(-20)]),
            .newComment(edited, isYours: false, isEdit: true))
        // It comes before a conversation that's over, as somebody may want something else now.
        let two = try Self.full([
            try Rows.thread("PRRT_1", by: Self.member, resolved: true),
            try Rows.thread("PRRT_2", by: Self.member, replies: [theirs]),
        ])
        try expectEqual(
            Self.why(["PRRT_1", "PRRT_2"], two), .newComment(theirs, isYours: false, isEdit: false))
    }

    // Outside of a conversation only an edit of the comment itself can be new.
    @Test func anEditedCommentOnThePRIsShownToo() throws {
        var comment = try Rows.comment("IC_1", by: Self.member)
        try #expect(Self.why(["IC_1"], Self.full([], comments: [comment])) == nil)
        comment.editedAt = Rows.at(-5)
        let full = try Self.full([], comments: [comment])
        try expectEqual(
            Self.why(["IC_1"], full), .newComment(comment, isYours: false, isEdit: true))
        try #expect(Self.why(["IC_1"], full, known: ["IC_1": Rows.at(-5)]) == nil)
    }

    // MARK: - What's left once it went

    private static func outbox(_ posts: [OutboxPost], _ items: [String]) throws -> Outbox {
        let head = try ReviewData.commit()
        return Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-10),
            seen: Dictionary(
                uniqueKeysWithValues: try items.map { (try Rows.node($0), Rows.at(-120)) }),
            posts: posts, applying: true)
    }
    private static func answered(_ item: String, _ state: PostState = .done, id: String? = "R")
        throws -> OutboxPost
    {
        OutboxPost(
            id: "reply:\(item)", state: state,
            write: .reply(
                item: try Rows.node(item), text: nil, by: nil, comment: try id.map(Rows.node)))
    }

    // Done with no ID means that the conversation was over by then, and nothing was posted.
    @Test func theUserHearsWhichConversationsGotNoReplyOrStayOpen() throws {
        let outbox = try Self.outbox(
            [
                try Self.answered("PRRT_1"), try Posts.resolve("PRRT_1", .done),
                try Self.answered("PRRT_2", id: nil), try Posts.resolve("PRRT_2", .done),
                try Self.answered("PRRT_3"), try Posts.resolve("PRRT_3", .dropped),
                try Self.answered("PRRT_4", .dropped, id: nil),
                try Posts.resolve("PRRT_4", .dropped),
            ], ["PRRT_1", "PRRT_2", "PRRT_3", "PRRT_4", "PRRT_9"])
        expectEqual(
            OutboxRules.unanswered(outbox), Set(try ["PRRT_2", "PRRT_4", "PRRT_9"].map(Rows.node)))
        expectEqual(OutboxRules.leftOpen(outbox), [try Rows.node("PRRT_3")])
    }

    // An answer that may be on GitHub already is looked for from when it was first sent.
    @Test func anAnswerThatMayHaveGoneStartsAsSent() throws {
        let (one, two) = (try Rows.node("PRRT_1"), try Rows.node("PRRT_2"))
        let full = try Self.full([
            try Rows.thread("PRRT_1", by: Self.member), try Rows.thread("PRRT_2", by: Self.member),
        ])
        func plan(_ sent: [NodeID: Date]) -> Outbox {
            OutboxRules.planApply(
                items: [one, two], change: nil, reply: "No.", full: full, seen: [:],
                startedAt: Rows.now, signed: false, sent: sent)
        }
        let outbox = plan([one: Rows.at(-40), try Rows.node("PRRT_9"): Rows.at(-90)])
        expectEqual(outbox.posts.map(\.state), [.sending, .todo, .todo, .todo, .todo])
        expectEqual(outbox.startedAt, Rows.at(-40))
        expectEqual(plan([:]).startedAt, Rows.now)
    }

    // MARK: - Whom it asks again

    // Everybody who asked for changes and has nothing open once the Apply went, which is what the
    // question before it names. One row for each reason to leave somebody out.
    @Test func whoeverHasNothingOpenIsAskedAgain() throws {
        let pr = try ReviewData.pr(), one = try Rows.node("PRRT_1")
        func decision(_ login: String, _ state: ReviewState = .changesRequested, bot: Bool = false)
            -> FullPR.Decision
        {
            .init(login: login, userID: NodeID("U_\(login)"), isBot: bot, state: state)
        }
        let threads = [
            try Rows.thread("PRRT_1", by: Self.member),
            try Rows.thread("PRRT_2", by: Rows.person("user-c")),
            try Rows.thread("PRRT_3", by: Rows.person("user-d"), resolved: true),
        ]
        let full = try Self.full(
            threads,
            decisions: [
                decision("user-b"), decision("user-c"), decision("user-d"),
                decision("user-e", .approved), decision("user-f", bot: true),
                decision(Rows.viewer), decision("user-g"),
            ])
        var state = Rows.turnedOn()
        state.prs[pr] = PRState()
        state.prs[pr]?.questions[one] = Self.question(.change(try Self.held()))
        func asked(_ full: FullPR) throws -> [String] {
            ReviewerRules.reviewersToAsk(
                after: try Self.held(), full, of: pr, viewer: Rows.viewer, in: state
            ).map(\.login)
        }
        func afterReply(_ full: FullPR) -> [String] {
            ReviewerRules.reviewersToAsk(
                afterReplyTo: one, full, of: pr, viewer: Rows.viewer, in: state
            ).map(\.login)
        }
        try expectEqual(asked(full), ["user-b", "user-d", "user-g"])
        expectEqual(afterReply(full), ["user-b", "user-d", "user-g"])

        var requested = full
        requested.requested = ["USER-D"]
        try expectEqual(asked(requested), ["user-b", "user-g"])
        // Asked for this commit already: a push makes another one, and a reply doesn't.
        let old = try ReviewData.commit(ReviewData.oldHex)
        state.prs[pr]?.askedReviewers = ["user-g": full.headSHA, "user-d": old]
        try expectEqual(asked(full), ["user-b", "user-d", "user-g"])
        expectEqual(afterReply(full), ["user-b", "user-d"])
        // Several in one go. One that pushes asks again.
        func afterAll(_ items: [NodeID]) -> [String] {
            ReviewerRules.reviewersToAsk(
                afterAll: items, full, of: pr, viewer: Rows.viewer, in: state
            ).map(\.login)
        }
        let two = try ReviewData.node("PRRT_2")
        expectEqual(afterAll([one]), ["user-b", "user-d", "user-g"])
        expectEqual(afterAll([one, two]), ["user-b", "user-c", "user-d", "user-g"])
        expectEqual(afterAll([two]), ["user-c", "user-d"])
        // A list that was cut short can hide something open.
        var cut = full
        cut.truncated = true
        try expectEqual(asked(cut), [])
        expectEqual(afterReply(cut), [])
    }

    // MARK: - The other cards

    // What the board said before is old for every other edit of that field, on any PR. One that
    // waits for its own click or may have been written keeps what the user saw.
    @Test func aWrittenFieldMakesTheOtherEditsReadItAgain() throws {
        let (pr, other) = (try ReviewData.pr(), try ReviewData.pr("Owner-A/Repo-B#8"))
        let edit = TicketEdit(
            key: "OPS-1", field: .criteria, change: "Add it.", reply: "Added.",
            texts: TicketTexts(current: "Old.", new: "New."))
        func with(_ change: (inout TicketEdit) -> Void) -> Question {
            var edit = edit
            change(&edit)
            return Self.question(.ticket(edit))
        }
        var late = with { _ in }, answered = with { _ in }
        late.outOfDate = true
        answered.answer = "Shorter."
        var state = ReviewsState()
        state.prs[pr] = PRState()
        state.prs[other] = PRState()
        state.prs[pr]?.questions = [
            try Rows.node("T_1"): with { _ in }, try Rows.node("T_2"): with { $0.change = "Two." },
            try Rows.node("T_3"): with { $0.field = .description },
            try Rows.node("T_4"): with { $0.key = "OPS-2" },
            try Rows.node("T_5"): with { $0.doubtful = true }, try Rows.node("T_6"): late,
            try Rows.node("T_7"): answered, try Rows.node("T_8"): Self.question(.reply("No.")),
        ]
        state.prs[other]?.questions = [try Rows.node("T_9"): with { $0.change = "Nine." }]
        let before = state
        let forgotten = state.forgetTexts(of: edit, but: try Rows.node("T_1"))
        expectEqual(forgotten, [try Rows.node("T_2"), try Rows.node("T_9")])
        for (key, prState) in before.prs {
            for (id, question) in prState.questions {
                let now = state.prs[key]?.questions[id]
                guard forgotten.contains(id), case .ticket(let edit)? = now?.ask else {
                    expectEqual(now, question)
                    continue
                }
                #expect(edit.texts == nil)
            }
        }
    }

    // The row says that the login can't push workflows for as long as a card waits for that.
    @Test func theScopeReasonGoesWithTheLastCardThatNeedsIt() throws {
        var workflow = try Self.held()
        workflow.paths = [".github/workflows/ci.yml"]
        let item = try Rows.node("PRRT_1")
        func reason(_ change: (inout PRState) -> Void) -> String? {
            var state = PRState()
            state.lastError = ProposalTexts.noWorkflowScope
            state.questions[item] = Self.question(.change(workflow))
            change(&state)
            state.dropStaleScopeReason()
            return state.lastError
        }
        expectEqual(reason { _ in }, ProposalTexts.noWorkflowScope)
        #expect(reason { $0.questions = [:] } == nil)
        #expect(reason { $0.questions[item]?.outOfDate = true } == nil)
        #expect(reason { $0.questions[item]?.thread = .resolved } == nil)
        #expect(reason { $0.questions[item]?.answer = "No." } == nil)
        expectEqual(reason { $0.lastError = "Something else." }, "Something else.")
    }

    // A submission put these on the branch, so every card of them is answered for, once.
    @Test func theCardsOfALandedFixGo() throws {
        let held = try Self.held(), made = try Rows.commit("c")
        var other = held
        other.commit = try Rows.commit("d")
        var state = PRState()
        let (one, two, three) = (
            try Rows.node("PRRT_1"), try Rows.node("PRRT_2"), try Rows.node("PRRT_3")
        )
        state.questions = [
            one: Self.question(.change(held)), two: Self.question(.change(held)),
            three: Self.question(.change(other)),
        ]
        state.landed([held.commit], as: made, at: Rows.now)
        expectEqual(Set(state.questions.keys), [three])
        for item in [one, two] {
            expectEqual(state.handled[item], Handled(at: Rows.now, lastReplyAt: Rows.at(-120)))
        }
        #expect(state.handled[three] == nil)
        let after = state
        state.landed([held.commit], as: made, at: Rows.at(5))
        expectEqual(state, after)
    }
}
