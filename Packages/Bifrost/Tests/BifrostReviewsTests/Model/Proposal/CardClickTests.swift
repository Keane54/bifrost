// What a click on a card may do, and what it changes in the state of its PR (CardClick): an answer,
// I'll handle it, Clear, Revise and Redo. What the user typed must never get lost in a
// round or an Apply that has the card already, so most of this is about when a click is refused.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private let (one, two, three) = requestItems
private let change = requestChange()

// An Apply of PRRT_1 that stopped, or runs.
private func applying(stopped: Bool = true) -> Outbox {
    Outbox(
        headSHA: ciCommit("a"), mergeBase: ciCommit("a"), startedAt: Rows.at(-4),
        seen: [one: Rows.at(-90)],
        posts: [
            OutboxPost(
                id: OutboxRules.commitID, state: .done,
                write: .commit(paths: change.paths, message: "ci: it", commit: change.commit)),
            OutboxPost(
                id: OutboxRules.pushID, state: .todo, write: .push(commit: nil, signed: false)),
        ], applying: true, stopped: stopped)
}

private func making(
    _ questions: [NodeID: Question], _ change: (inout PRState) -> Void = { _ in }
) -> PRState {
    var state = PRState()
    state.questions = questions
    change(&state)
    return state
}

@Suite("a click on a card", .testTimeLimit)
struct CardClickTests {
    // What a click would lose when it went through: the card isn't the user's to answer just now.
    private static let taken: [(String, CardClick, @Sendable (inout PRState) -> Void)] = [
        ("an Apply runs", CardClick(applying: [one]), { _ in }),
        ("a kept Apply", CardClick(), { $0.outbox = applying() }),
        ("a round reads it", CardClick(), { $0.round = requestRound(.preparing) }),
        ("a round works on it", CardClick(), { $0.round = requestRound(.running) }),
        ("resolved on GitHub", CardClick(resolved: [one]), { _ in }),
    ]
    private static let free: [(String, CardClick, @Sendable (inout PRState) -> Void)] = [
        ("nothing goes on", CardClick(), { _ in }),
        ("an Apply of another card", CardClick(applying: [two], resolved: [two]), { _ in }),
        ("a round works on others", CardClick(), {
            $0.round = requestRound(.running, items: [two])
        }),
        ("a round that saved its result", CardClick(), { $0.round = requestRound(.posting) }),
        ("a round of another kind", CardClick(), {
            $0.round = requestRound(.running)
            $0.round?.kind = .conflict
        }),
    ]

    // MARK: - Answers

    @Test func anAnswerGoesOnlyWhereARoundWillReadIt() {
        for (name, click, change) in Self.free {
            let state = making([one: requestQuestion()], change)
            expectEqual(state.texts(of: [one: .text(" Yes. ")], click), [one: "Yes."], "\(name)")
        }
        for (name, click, change) in Self.taken {
            let state = making([one: requestQuestion()], change)
            #expect(state.texts(of: [one: .text("Yes.")], click) == nil, "\(name)")
        }
    }

    @Test func oneAnswerThatCantGoStopsThemAll() {
        let long = String(repeating: "a", count: Question.maxAnswer)
        let open = making([one: requestQuestion(), two: requestQuestion()])
        expectEqual(open.texts(of: [one: .text(long)], CardClick()), [one: long])
        for text in ["", " \n ", long + "a"] {
            #expect(open.texts(of: [one: .text(text), two: .text("Yes.")], CardClick()) == nil)
        }
        #expect(open.texts(of: [one: .text("Yes."), three: .text("Yes.")], CardClick()) == nil)
        #expect(open.texts(of: [three: .handleMyself], CardClick()) == nil)
        #expect(open.texts(of: [:], CardClick()) == nil)
        let answered = making([one: requestQuestion(answer: "No.")])
        #expect(answered.texts(of: [one: .text("Yes.")], CardClick()) == nil)
        #expect(answered.texts(of: [one: .handleMyself], CardClick()) == nil)
        let ci = making([CIHold.item: requestQuestion(.change(change))])
        #expect(ci.texts(of: [CIHold.item: .text("Yes.")], CardClick()) == nil)
    }

    @Test func anAnswerTakesTheItemOutOfHeld() {
        var state = making([one: requestQuestion(thread: .reopened), two: requestQuestion()]) {
            $0.held = [one, two]
        }
        let gone = state.take(
            [one: .text("Yes.")], texts: [one: "Yes."], CardClick(), at: Rows.now)
        expectEqual(gone, [])
        expectEqual(state.questions[one]?.answer, "Yes.")
        #expect(state.questions[one]?.thread == nil)
        #expect(state.questions[two]?.answer == nil)
        expectEqual(state.held, [two])
        #expect(state.handled.isEmpty)
    }

    // The round took the card between the click and the save.
    @Test func aCardThatWentMeanwhileKeepsItsClick() throws {
        var state = making([one: requestQuestion(.change(change), outOfDate: true)])
        let rework = try #require(state.rework(one, notes: "Less.", CardClick()))
        state.round = requestRound(.preparing)
        let before = state
        let gone = state.take([one: .text("Y")], texts: [one: "Y"], CardClick(), at: Rows.now)
        #expect(gone == nil)
        expectEqual(state, before)
        let took = state.take(rework, CardClick(), at: Rows.now)
        #expect(!took)
        expectEqual(state, before)
    }

    // MARK: - I'll handle it

    @Test func illHandleItEndsTheItemFromWhenTheRoundReadIt() {
        var state = making([
            one: requestQuestion(.change(change), sentFrom: Rows.at(-40)),
            two: requestQuestion(.change(change)),
        ]) {
            $0.held = [one, three]
            $0.lastError = ProposalTexts.noWorkflowScope
        }
        // Somebody else still needs the commit.
        expectEqual(state.take([one: .handleMyself], texts: [:], CardClick(), at: Rows.now), [])
        #expect(state.questions[one] == nil)
        expectEqual(state.handled, [one: Handled(at: Rows.now, lastReplyAt: Rows.at(-90))])
        expectEqual(state.keptSentFrom, [one: KeptSentFrom(from: Rows.at(-40), at: Rows.now)])
        expectEqual(state.held, [three])
        #expect(state.lastError != nil)
        expectEqual(
            state.take([two: .handleMyself], texts: [:], CardClick(), at: Rows.now),
            [change.commit])
        // Nothing's left that needs the scope.
        #expect(state.lastError == nil)
    }

    // Clear is I'll handle it on a card whose conversation is over, answered or not. A kept Apply
    // of it goes too, but never while something may be sending that.
    @Test func clearEndsAKeptApply() {
        func quiet(_ round: ActiveRound? = nil) -> PRState {
            making([
                one: requestQuestion(.change(change), answer: "Less.", thread: .resolved),
                two: requestQuestion(.change(change)),
            ]) {
                ($0.outbox, $0.round, $0.lastError) = (applying(), round, "It stopped.")
            }
        }
        var state = quiet()
        expectEqual(state.texts(of: [one: .handleMyself], CardClick()), [:])
        expectEqual(state.take([one: .handleMyself], texts: [:], CardClick(), at: Rows.now), [])
        #expect(state.outbox == nil)
        #expect(state.lastError == nil)
        expectEqual(Array(state.questions.keys), [two])
        #expect(state.held.isEmpty)
        #expect(quiet().texts(of: [one: .handleMyself], CardClick(isWriting: true)) == nil)
        #expect(quiet().texts(of: [one: .handleMyself], CardClick(applying: [one])) == nil)
        #expect(
            quiet(requestRound(.running, items: [])).texts(of: [one: .handleMyself], CardClick())
                == nil)
    }

    // MARK: - Revise and Redo

    @Test func aReworkIsRefusedWhereItsNotesWouldGetLost() {
        for (name, click, more) in Self.free {
            let state = making([one: requestQuestion(.change(change))], more)
            #expect(state.rework(one, notes: "Less.", click) != nil, "\(name)")
        }
        for (name, click, more) in Self.taken {
            let state = making([one: requestQuestion(.change(change))], more)
            #expect(state.rework(one, notes: "Less.", click) == nil, "\(name)")
            // Nor can the card that shares the change get the notes for the two of them.
            let both = making(
                [one: requestQuestion(.change(change)), two: requestQuestion(.change(change))],
                more)
            if click.resolved.isEmpty, both.round == nil {
                #expect(both.rework(two, notes: "Less.", click) == nil, "\(name)")
            }
        }
        let long = String(repeating: "a", count: Question.maxAnswer + 1)
        let open = making([
            one: requestQuestion(.reply("No.")), two: requestQuestion(),
            three: requestQuestion(.reply("No."), answer: "Less."),
        ])
        for notes in ["", " ", long] { #expect(open.rework(one, notes: notes, CardClick()) == nil) }
        #expect(open.rework(two, notes: "Less.", CardClick()) == nil)
        #expect(open.rework(three, notes: "Less.", CardClick()) == nil)
        // Redo is for a proposal that's out of date.
        #expect(open.rework(one, notes: nil, CardClick()) == nil)
        let old = making([one: requestQuestion(.reply("No."), outOfDate: true)])
        expectEqual(old.rework(one, notes: nil, CardClick())?.answer, ProposalRules.redoAnswer)
    }

    // One that kept its card could still push the change that the user sent back.
    @Test func aReworkTakesEachCardOfTheChange() throws {
        let shared = requestQuestion(.change(change), outOfDate: true)
        var state = making([
            one: shared, two: shared,
            three: requestQuestion(.change(change), sentFrom: Rows.at(-40)),
            CIHold.item: requestQuestion(.reply("No.")),
        ]) { $0.held = [two, three] }
        let click = CardClick(resolved: [three])
        let rework = try #require(state.rework(one, notes: " Less. ", click))
        expectEqual(Set(rework.items), [one, two])
        expectEqual(rework.left, [three])
        let took = state.take(rework, click, at: Rows.now)
        #expect(took)
        for item in [one, two] {
            expectEqual(state.questions[item]?.answer, "Less.")
            expectEqual(state.questions[item]?.outOfDate, false)
            // The round reads the change to make it again, so its commit stays for now.
            expectEqual(state.questions[item]?.ask, .change(change))
        }
        #expect(ProposalRules.sentBack(change.commit, in: state))
        // The resolved one goes, and comes back as new work if somebody opens it again.
        #expect(state.questions[three] == nil)
        #expect(state.handled.isEmpty)
        expectEqual(state.keptSentFrom[three]?.from, Rows.at(-40))
        #expect(state.questions[CIHold.item]?.answer == nil)
        expectEqual(state.held, [three])
        #expect(state.reworkOnly)
    }

    @Test func aReworkEndsAWorkflowScopeReason() throws {
        var state = making([one: requestQuestion(.change(change))]) {
            $0.lastError = ProposalTexts.noWorkflowScope
        }
        let rework = try #require(state.rework(one, notes: "Less.", CardClick()))
        let took = state.take(rework, CardClick(), at: Rows.now)
        #expect(took)
        #expect(state.lastError == nil)
    }
}
