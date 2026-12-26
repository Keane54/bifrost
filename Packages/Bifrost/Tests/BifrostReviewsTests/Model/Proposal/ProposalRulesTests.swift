// What a round stores for a proposal (docs/behaviour/reviews.md, "The result and the outcome"):
// each kind becomes its ask, and a ticket edit only stays one when its key is one of the PR's.
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostReviews

@Suite("the rules of the proposals", .testTimeLimit)
struct ProposalRulesTests {
    private static let ticket = TicketPlan(
        key: "OPS-1", field: .criteria,
        change: "add 'except Dependabot PRs' to the first criterion",
        reply: "I've added that to the ticket.")

    // The ask of a proposal of the kind, with no held change.
    private static func ask(_ kind: ProposalKind, keys: Set<String>) -> Ask {
        let plan = ProposalPlan(
            summary: "The reviewer wants it read-only.", line: "It's fine.", kind: kind)
        return ProposalRules.ask(for: plan, held: nil, keys: keys)
    }

    // A ticket of the PR's own key is an edit to apply; another key turns the item into a plain
    // question, so a comment can never point an edit at a different ticket.
    @Test func aTicketOfAnotherKeyBecomesAQuestion() {
        let edit = TicketEdit(
            key: "OPS-1", field: .criteria, change: Self.ticket.change, reply: Self.ticket.reply)
        expectEqual(Self.ask(.ticket(Self.ticket), keys: ["OPS-1", "PTF-0808"]), .ticket(edit))
        expectEqual(Self.ask(.ticket(Self.ticket), keys: ["PTF-0808"]), .question(.unrelatedTicket))
        expectEqual(Self.ask(.ticket(Self.ticket), keys: ["ops-1"]), .question(.unrelatedTicket))
    }

    // With no key on the PR there's no ticket an edit could be for. The other kinds don't need a
    // key, and a change takes the held change the round made for it.
    @Test func aPRWithNoKeyMakesEveryTicketAQuestion() throws {
        expectEqual(Self.ask(.ticket(Self.ticket), keys: []), .question(.unrelatedTicket))
        let choices = [
            Choice(label: "Keep", suggested: true), Choice(label: "Drop", suggested: false),
        ]
        expectEqual(Self.ask(.choices(choices), keys: []), .choices(choices))
        expectEqual(Self.ask(.reply("No."), keys: []), .reply("No."))
        let owner = try ReviewData.node("PRRT_1")
        let held = HeldChange(
            owner: owner, commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "ci: read-only", paths: ["ci.yml"],
            stat: DiffStat(files: 1, added: 1, removed: 1))
        let plans: [ProposalKind] = [
            .change(CommitPlan(message: "ci: read-only", paths: ["ci.yml"])),
            .sameChange(as: owner),
        ]
        for kind in plans {
            let plan = ProposalPlan(summary: "It's read-only.", line: "It's fine.", kind: kind)
            expectEqual(ProposalRules.ask(for: plan, held: held, keys: []), .change(held))
        }
    }

    // Apply all takes what's ready as it is, in card order: a held change once for each commit,
    // a ticket edit with its texts on a field the board can edit, and a held reply. Choices, a
    // question, an out-of-date change, a ticket with no texts or on a field the board can't edit,
    // and an answered proposal all wait.
    @Test func applicableHasChangesTicketsAndRepliesButNoChoiceOrQuestion() throws {
        let held = HeldChange(
            owner: try ReviewData.node("PRRT_1"), commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: a", paths: ["a.txt"],
            stat: DiffStat(files: 1, added: 1, removed: 0))
        var other = held
        other.commit = try ReviewData.commit(ReviewData.baseHex)
        let bare = TicketEdit(
            key: "OPS-1", field: .criteria, change: Self.ticket.change, reply: Self.ticket.reply)
        var ready = bare
        ready.texts = TicketTexts(current: "Old.", new: "New.")
        var description = ready
        description.field = .description
        let choices = [
            Choice(label: "Keep", suggested: true), Choice(label: "Drop", suggested: false),
        ]
        let asks: [(id: String, ask: Ask, minutes: Double)] = [
            ("PRRT_8", .question(.offLimits), -90), ("PRRT_1", .change(held), -80),
            ("PRRT_2", .change(held), -75), ("PRRT_3", .ticket(ready), -70),
            ("PRRT_4", .choices(choices), -65), ("PRRT_5", .reply("No."), -60),
            ("PRRT_6", .change(other), -55), ("PRRT_7", .ticket(bare), -50),
            ("PRRT_9", .ticket(description), -45), ("PRRT_10", .reply("Answered."), -40),
        ]
        var state = PRState()
        for (id, ask, minutes) in asks {
            state.questions[try ReviewData.node(id)] = Question(
                text: "Why?", ask: ask, place: "a.txt", at: Rows.at(minutes),
                seenUntil: Rows.at(minutes - 10))
        }
        // A reply that may hold a token needs its own Apply.
        var look = Question(
            text: "Why?", ask: .reply("Look."), place: "a.txt", at: Rows.at(-30),
            seenUntil: Rows.at(-40))
        look.mayHold = .token
        state.questions[try ReviewData.node("PRRT_11")] = look
        state.questions[try ReviewData.node("PRRT_6")]?.outOfDate = true
        state.questions[try ReviewData.node("PRRT_10")]?.answer = "Make it shorter."
        let applicable = ProposalRules.applicable(state) { $0 == .criteria }
        expectEqual(applicable, (try ["PRRT_1", "PRRT_3", "PRRT_5"].map(ReviewData.node)))
        expectEqual(
            ProposalRules.sharing(held.commit, in: state),
            (try ["PRRT_1", "PRRT_2"].map(ReviewData.node)))
    }
}
