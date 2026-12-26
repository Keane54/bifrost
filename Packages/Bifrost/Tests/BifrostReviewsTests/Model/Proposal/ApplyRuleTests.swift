// What an Apply may do, on plain values (docs/behaviour/reviews.md, "The push and the writes"): why
// it can't start, what a click on a card does, and what counts as new to the user.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("what an Apply may do", .testTimeLimit)
struct ApplyRuleTests {
    private static let one = "PRRT_1", two = "PRRT_2"

    private static func outbox(
        _ items: [String], applying: Bool = true
    ) throws -> Outbox {
        let head = try ReviewData.commit()
        return Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.now,
            seen: Dictionary(uniqueKeysWithValues: try items.map { (try Rows.node($0), Rows.now) }),
            posts: [], applying: applying)
    }

    private static func held(_ owner: String = one) throws -> HeldChange {
        HeldChange(
            owner: try Rows.node(owner), commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: a", paths: ["a.txt"],
            stat: DiffStat(files: 1, added: 1, removed: 0))
    }

    private static func state(_ asks: [String: Ask]) throws -> PRState {
        var state = PRState()
        for (id, ask) in asks {
            state.questions[try Rows.node(id)] = Question(
                text: "Why?", ask: ask, place: "a.txt", at: Rows.at(-30), seenUntil: Rows.at(-120))
        }
        return state
    }

    // The first row that's true gives the reason, so each row has everything after it as well.
    @Test func whatStopsAnApplyComesInItsOrder() throws {
        let items: Set = [try Rows.node(Self.one), try Rows.node(Self.two)]
        var state = try Self.state([Self.one: .reply("No.")])
        state.round = ActiveRound(
            phase: .posting, startedAt: Rows.now, at: Rows.now, kind: .request)
        state.outbox = try Self.outbox([Self.one], applying: false)
        var now = ApplyRule.Now(
            isReady: false, otherRuns: true, jobRuns: true, inSubmission: [try Rows.node(Self.two)])
        func why(_ state: PRState?) -> NotNowReason? { ApplyRule.refusal(items, in: state, now) }

        expectEqual(why(state), .inSubmission)
        now.inSubmission = [try Rows.node("PRRT_9")]
        expectEqual(why(state), .notReady)
        now.isReady = true
        expectEqual(why(state), .otherRuns)
        now.otherRuns = false
        expectEqual(why(state), .roundRuns)
        now.jobRuns = false
        expectEqual(why(nil), .changed)
        expectEqual(why(state), .roundRuns)
        state.round = nil
        expectEqual(why(state), .unsentWrites)
        state.outbox = nil
        #expect(why(state) == nil)
    }

    // Only a kept Apply of these cards goes on, and never one that would take another card along.
    @Test func aKeptApplyGoesOnOnlyWithAllOfItsCards() throws {
        func why(_ outbox: [String], _ items: [String], applying: Bool = true) throws
            -> NotNowReason?
        {
            var state = PRState()
            state.outbox = try Self.outbox(outbox, applying: applying)
            return ApplyRule.refusal(Set(try items.map(Rows.node)), in: state, ApplyRule.Now())
        }
        try #expect(why([Self.one], [Self.one]) == nil)
        try #expect(why([Self.one], [Self.one, Self.two]) == nil)
        try expectEqual(why([Self.one, Self.two], [Self.one]), .unsentWrites)
        try expectEqual(why([Self.one], [Self.two]), .unsentWrites)
        try expectEqual(why([Self.one], [Self.one], applying: false), .unsentWrites)
        try expectEqual(why([], [Self.one]), .unsentWrites)
        try expectEqual(why([Self.one], []), .unsentWrites)
    }

    @Test func aClickDoesWhatTheCardSays() throws {
        let held = try Self.held()
        var edit = TicketEdit(
            key: "OPS-1", field: .criteria, change: "Add it.", reply: "Added.",
            texts: TicketTexts(current: "Old.", new: "New."))
        func click(_ ask: Ask, _ change: (inout Question) -> Void = { _ in }) throws
            -> ApplyRule.Click
        {
            var state = try Self.state([Self.one: ask])
            let item = try Rows.node(Self.one)
            if var question = state.questions[item] {
                change(&question)
                state.questions[item] = question
            }
            return ApplyRule.click(item, in: state)
        }
        let changed = ApplyRule.Click.end(.notNow(.changed))
        try expectEqual(click(.change(held)), .change(held))
        try expectEqual(click(.reply("No.")), .reply("No."))
        try expectEqual(click(.ticket(edit)), .ticket(edit))
        // The board may have it already, so it's never asked again.
        edit.doubtful = true
        try expectEqual(click(.ticket(edit)), .reply("Added."))
        try expectEqual(click(.question(.asked)), changed)
        try expectEqual(click(.choices([])), changed)
        try expectEqual(click(.change(held)) { $0.outOfDate = true }, .end(.outOfDate))
        try expectEqual(click(.reply("No.")) { $0.answer = "Shorter." }, changed)
        expectEqual(ApplyRule.click(try Rows.node(Self.one), in: PRState()), changed)
        expectEqual(ApplyRule.click(try Rows.node(Self.one), in: nil), changed)
    }

    // The writes that wait come before anything that the card says by now.
    @Test func aClickGoesOnWithTheKeptWrites() throws {
        let (one, two) = (try Rows.node(Self.one), try Rows.node(Self.two))
        var state = try Self.state([Self.one: .reply("No."), Self.two: .reply("No.")])
        let kept = try Self.outbox([Self.one])
        state.outbox = kept
        expectEqual(ApplyRule.click(one, in: state), .goOn(kept))
        expectEqual(ApplyRule.click(two, in: state), .end(.notNow(.unsentWrites)))
        state.outbox?.applying = false
        expectEqual(ApplyRule.click(one, in: state), .end(.notNow(.unsentWrites)))
    }

    // One card sent the change back to the agent, so no other card sends it to GitHub.
    @Test func aChangeSentBackFromOneCardGoesFromNone() throws {
        let held = try Self.held()
        var state = try Self.state([Self.one: .change(held), Self.two: .change(held)])
        expectEqual(ApplyRule.click(try Rows.node(Self.two), in: state), .change(held))
        state.questions[try Rows.node(Self.one)]?.answer = "Not like this."
        expectEqual(ApplyRule.click(try Rows.node(Self.two), in: state), .end(.notNow(.changed)))
    }

    @Test func anApplyCoversEveryCardOfItsChange() throws {
        let (one, two) = (try Rows.node(Self.one), try Rows.node(Self.two))
        let held = try Self.held()
        var state = try Self.state([
            Self.one: .change(held), Self.two: .change(held), "PRRT_3": .reply("No."),
        ])
        let three = try Rows.node("PRRT_3")
        expectEqual(Set(ApplyRule.covered(two, in: state)), [one, two])
        expectEqual(ApplyRule.covered(three, in: state), [three])
        expectEqual(ApplyRule.covered(three, in: nil), [three])
        state.questions[one]?.outOfDate = true
        #expect(ApplyRule.covered(one, in: state).contains(one))
        // The kept writes know best which cards they were for.
        state.outbox = try Self.outbox([Self.one, "PRRT_3"])
        expectEqual(Set(ApplyRule.covered(three, in: state)), [one, three])
    }

    private static func full(_ change: (inout FullPR) -> Void = { _ in }) throws -> FullPR {
        let mine = try Rows.comment("PRRC_MINE", by: Rows.person(Rows.viewer), at: Rows.at(-40))
        let theirs = try Rows.comment("PRRC_THEIRS", by: Rows.person("user-c"), at: Rows.at(-30))
        var full = FullPR(
            key: try ReviewData.pr(), author: Rows.viewer, headSHA: try ReviewData.commit(),
            threads: try [Self.one, Self.two].map { id in
                var replies = [mine, theirs]
                for index in replies.indices {
                    replies[index].id = try Rows.node("\(replies[index].id.text)_\(id)")
                }
                return FullThread(
                    thread: try Rows.thread(id, by: Rows.person("user-b"), replies: replies),
                    isOutdated: false, diffHunk: "", viewerCanReply: true)
            }, comments: [])
        change(&full)
        return full
    }

    @Test func nothingGoesToAPRThatCantTakeTheReply() throws {
        func why(_ change: (inout FullPR) -> Void) throws -> RoundFailure? {
            let full = try Self.full(change)
            return ApplyRule.isShut(full) ?? ApplyRule.cantFollow(full, viewer: "VIEWER-A")
        }
        try #expect(why { _ in } == nil)
        try expectEqual(why { $0.state = .merged }, .prClosed)
        try expectEqual(why { $0.state = .closed }, .prClosed)
        try expectEqual(why { $0.isCrossRepository = true }, .fork)
        try expectEqual(why { $0.author = "user-b" }, .notYours)
        try expectEqual(why { $0.truncated = true }, .tooManyComments)
        try expectEqual(why { $0.viewerPending = true }, .ownPending)
    }

    // A card that says you've replied says it once, so your own answer there is known, and with it
    // nobody else's and none in another conversation.
    @Test func onlyWhatACardSaysAlreadyIsTold() throws {
        let (one, two) = (try Rows.node(Self.one), try Rows.node(Self.two))
        func told(_ items: [NodeID], _ answered: Set<NodeID>) throws -> [String: Date] {
            let times = ApplyRule.told(
                items, answered: answered, in: try Self.full(), viewer: "VIEWER-A")
            return Dictionary(uniqueKeysWithValues: times.map { ($0.key.text, $0.value) })
        }
        try expectEqual(told([one], [one, two]), ["PRRC_MINE_PRRT_1": Rows.at(-40)])
        try expectEqual(told([one, two], [two]), ["PRRC_MINE_PRRT_2": Rows.at(-40)])
        try expectEqual(told([one], []), [:])
    }

    // Where an earlier Apply may have posted, a comment of the user's own can be that reply, and
    // RoundWrites looks for it.
    @Test func whatBifrostMayHavePostedIsNeverNew() throws {
        let (one, two) = (try Rows.node(Self.one), try Rows.node(Self.two))
        var questions = try Self.state([Self.one: .reply("No."), Self.two: .reply("No.")]).questions
        questions[one]?.sentFrom = Rows.at(-50)
        let (posted, shown) = (try Rows.node("PRRC_POSTED"), try Rows.node("PRRC_SHOWN"))
        let known = ApplyRule.known(
            [one, two], questions: questions, posted: [posted],
            shown: [shown: Rows.at(-5), posted: Rows.at(-5)], in: try Self.full(),
            viewer: Rows.viewer)
        expectEqual(
            known,
            [
                shown: Rows.at(-5), posted: .distantFuture,
                try Rows.node("PRRC_MINE_PRRT_1"): .distantFuture,
            ])
    }
}
