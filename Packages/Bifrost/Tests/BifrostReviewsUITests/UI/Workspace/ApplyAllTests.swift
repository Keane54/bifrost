import AppKit
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostReviewsUI

// The sheet of Apply all (docs/behaviour/review-window.md, "Apply all"). That each one is only
// ever posted once, and what a stop leaves, is in the tests of the flow and of the real rounds.
@Suite("the sheet of Apply all", .testTimeLimit)
@MainActor
final class ApplyAllTests: AgentCardsFixture {
    static let patch = """
        diff --git a/a.txt b/a.txt
        --- a/a.txt
        +++ b/a.txt
        @@ -1,2 +1,2 @@
        -one
        +two
         end

        """

    // Your own pull request, with a reply in each of these conversations and the sheet over it.
    private func open(_ ids: [String]) async throws -> (ReviewWindow, ApplyAllModel) {
        workspace.links.sendsFixes = true
        workspace.source.list.account = "user-a"
        try talk(ids)
        for id in ids { try await ask(id, .reply("The reply to \(id).")) }
        return try await openSheet()
    }

    private func openSheet() async throws -> (ReviewWindow, ApplyAllModel) {
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(.mine(.comments, .proposals(proposals: 2, questions: 0))) {
                $0.replies = 2
            })
        let review = workspace.window()
        await load()
        page.run(.applyAll)
        return (review, try #require(review.applyAll))
    }

    private func held(_ letter: String, for owner: String) throws -> HeldChange {
        HeldChange(
            owner: try node(owner),
            commit: try #require(CommitID(String(repeating: letter, count: 40))),
            base: try #require(CommitID(String(repeating: "a", count: 40))),
            message: "fix: two", paths: ["a.txt"], stat: DiffStat(files: 1, added: 1, removed: 1))
    }

    private func row(_ id: String, _ model: ApplyAllModel) throws -> ApplyAllModel.Row {
        let id = CardID.item(try node(id))
        return try #require(model.rows.first { $0.id == id })
    }

    // MARK: - The button

    @Test func theCardHasItFromTwoOn() async throws {
        workspace.links.sendsFixes = true
        try talk(["T1", "T2"])
        try await ask("T1", .reply("One."))
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(.mine(.comments, .proposals(proposals: 1, questions: 0))) {
                $0.replies = 1
            })
        let review = workspace.window()
        defer { review.window.close() }
        await load()
        #expect(page.agentWork?.needsYou?.buttons.contains(.applyAll) == false)
        try await ask("T2", .reply("Two."))
        let work = try #require(page.agentWork)
        let buttons = try #require(work.needsYou?.buttons)
        #expect(buttons.contains(.applyAll) && buttons.first != .applyAll)
        expectEqual(AgentText.button(.applyAll, work.naming), "Apply all (2)")
        // Not where nothing can be sent, and never by itself.
        workspace.links.sendsFixes = false
        #expect(page.agentWork?.needsYou?.buttons.contains(.applyAll) == false)
        #expect(applied.isEmpty && review.applyAll == nil)
        await end()
    }

    // A fix only counts once its patch is there, so that's read without opening the fix.
    @Test func aFixCountsWithoutBeingOpened() async throws {
        workspace.links.sendsFixes = true
        let change = try held("1", for: "T1")
        patches[change.commit] = .text(Self.patch)
        try talk(["T1", "T2"])
        try await ask("T1", .change(change))
        try await ask("T2", .reply("Two."))
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(.mine(.comments, .proposals(proposals: 2, questions: 0))))
        let review = workspace.window()
        defer { review.window.close() }
        await load()
        await waitUntil { self.page.proposals.flow?.applyAllCount == 2 }
        page.run(.applyAll)
        let model = try #require(review.applyAll)
        await model.draw(change.commit)
        let shown = try #require(model.patches[change.commit] ?? nil)
        expectEqual(shown.files.map(\.path), ["a.txt"])
        expectEqual(shown.files[0].hunks[0].map(\.number), [1, 1, 2])
        #expect(shown.files[0].added == 1 && shown.files[0].removed == 1)
        await end()
    }

    // MARK: - What goes

    @Test func onlyTheTickedOnesGoAndOnlyOnce() async throws {
        let (review, model) = try await open(["T1", "T2", "T3"])
        defer { review.window.close() }
        #expect(model.rows.allSatisfy { $0.isTicked && $0.state == .ready })
        model.toggle(try row("T2", model))
        #expect(try !row("T2", model).isTicked && model.rows.count(where: \.isTicked) == 2)
        ends = [try node("T1"): .done(pushed: nil), try node("T3"): .done(pushed: nil)]
        holdsApply = true
        model.apply(click: UserClick())
        // A double click, and Cmd+Return once more.
        model.apply(click: UserClick())
        #expect(!model.canApply && model.rows.allSatisfy(\.group.isEmpty))
        model.toggle(try row("T2", model))
        try #require(await gate.waitUntilHolding(1))
        expectEqual(try row("T3", model).state, .applying)
        gate.open()
        await waitUntil { (try? self.row("T1", model).state.isApplied) == true }
        expectEqual(try row("T3", model).state, .applying)
        gate.open()
        await model.applying?.value
        try expectEqual(applied, [[node("T1"), node("T3")]])
        // All of it went, so the sheet has nothing more to say.
        #expect(review.applyAll == nil)
        #expect(try store.state.prs[pr]?.questions[node("T2")] != nil)
        model.apply(click: UserClick())
        expectEqual(applied.count, 1)
        await end()
    }

    @Test func nothingTickedSendsNothing() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        for row in model.rows { model.toggle(row) }
        model.apply(click: UserClick())
        #expect(!model.isApplying && model.applying == nil && applied.isEmpty)
        await end()
    }

    // It says who'd be asked for another review, for what's ticked, and only they are.
    @Test func itNamesWhoIsAskedAgain() async throws {
        workspace.talk.decisions = [
            .init(login: "user-b", userID: try node("U1"), isBot: false, state: .changesRequested)
        ]
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        expectEqual(model.asked(model.rows), ["user-b"])
        model.apply(click: UserClick())
        await model.applying?.value
        expectEqual(asked, [["user-b"]])
        await end()
    }

    // MARK: - What changes under it

    @Test func whatChangedIsntSent() async throws {
        let (review, model) = try await open(["T1", "T2", "T3"])
        defer { review.window.close() }
        try await change("T1") { $0.ask = .reply("Something else.") }
        await store.update { [pr, gone = try node("T2")] in $0.prs[pr]?.questions[gone] = nil }
        try await ask("T4", .reply("A new one."))
        expectEqual(model.rows.map(\.state), [.changed, .removed, .ready, .ready])
        expectEqual(model.rows.map(\.isTicked), [false, false, true, false])
        model.apply(click: UserClick())
        await model.applying?.value
        try expectEqual(applied, [[node("T3")]])
        // You've seen it now, so a tick is for the new one.
        model.toggle(try row("T1", model))
        #expect(try row("T1", model).isTicked && row("T1", model).state == .ready)
        #expect(try model.selected == .item(node("T1")))
        await end()
    }

    // A tick is for what was drawn. When something else came in the meantime it isn't ticked.
    @Test func aTickIsForWhatWasOnTheScreen() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        let drawn = try row("T1", model)
        model.toggle(drawn)
        try await change("T1") { $0.ask = .reply("Something else.") }
        var old = drawn
        old = ApplyAllModel.Row(
            card: old.card, question: old.question, state: old.state, isTicked: false,
            group: old.group)
        model.toggle(old)
        #expect(try !row("T1", model).isTicked)
        await end()
    }

    // MARK: - How it went

    // One that didn't go says why beside the ones that did, and can be tried again.
    @Test func aFailureDoesntHideWhatWent() async throws {
        let (review, model) = try await open(["T1", "T2", "T3"])
        defer { review.window.close() }
        ends = [
            try node("T1"): .done(pushed: nil), try node("T2"): .failed("GitHub didn't answer."),
            try node("T3"): .done(pushed: nil),
        ]
        model.apply(click: UserClick())
        await model.applying?.value
        #expect(review.applyAll === model)
        expectEqual(
            model.rows.map(\.state),
            [
                .applied(ProposalTexts.replied), .failed("GitHub didn't answer."),
                .applied(ProposalTexts.replied),
            ])
        #expect(model.rows.allSatisfy { !$0.isTicked })
        ends = [try node("T2"): .done(pushed: nil)]
        model.toggle(try row("T2", model))
        model.apply(click: UserClick())
        await model.applying?.value
        try expectEqual(applied, [[node("T1"), node("T2"), node("T3")], [node("T2")]])
        #expect(review.applyAll == nil)
        await end()
    }

    // It was cut off after the first one.
    @Test func aStopHalfwaySaysWhatWent() async throws {
        let (review, model) = try await open(["T1", "T2", "T3"])
        defer { review.window.close() }
        ends = [try node("T1"): .done(pushed: nil)]
        model.apply(click: UserClick())
        await model.applying?.value
        let why = ProposalTexts.notNow(.notReady)
        expectEqual(
            model.rows.map(\.state),
            [.applied(ProposalTexts.replied), .failed(why), .failed(why)])
        // Reviews is off, and what went still says so.
        await store.close().value
        #expect(!model.canApply)
        expectEqual(
            model.rows.map(\.state),
            [.applied(ProposalTexts.replied), .failed(why), .failed(why)])
        page.stop()
        folder.remove()
    }

    // The rest goes on when you close the sheet, and nothing of it comes back up.
    @Test func closingTheSheetStopsNothing() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        ends = [try node("T1"): .done(pushed: nil), try node("T2"): .done(pushed: nil)]
        holdsApply = true
        model.apply(click: UserClick())
        try #require(await gate.waitUntilHolding(1))
        review.endSheet()
        gate.openAll()
        await model.applying?.value
        #expect(applied.count == 1 && review.applyAll == nil)
        #expect(store.state.prs[pr]?.questions.isEmpty == true)
        await end()
    }

    // MARK: - What can't go

    @Test func whatCantGoSaysWhy() async throws {
        let choices = [
            Choice(label: "One", suggested: true), Choice(label: "Two", suggested: false),
        ]
        try await ask("T5", .choices(choices))
        try await ask("T6", .reply("Old."))
        try await change("T6") { $0.outOfDate = true }
        try await ask("T7", .reply("Check it."))
        try await change("T7") { $0.thread = .reopened }
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        let states = Dictionary(
            uniqueKeysWithValues: model.rows.map { ($0.id.place, $0.state) })
        expectEqual(states["T5"], .waits("Requires an answer"))
        expectEqual(states["T6"], .waits("Out of date"))
        expectEqual(states["T7"], .waits("Requires a check"))
        // They come after what goes, and Space does nothing on them.
        expectEqual(model.rows.prefix(2).map(\.state), [.ready, .ready])
        model.select(.item(try node("T5")))
        model.toggleSelected()
        expectEqual(model.rows.count(where: \.isTicked), 2)
        await end()
    }

    // MARK: - The words

    @Test func eachSaysWhatItDoes() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        var card = try row("T1", model).card
        expectEqual(ApplyAllText.title(card), "Reply to user-b")
        expectEqual(
            ApplyAllText.does([card]), "Posts the reply and resolves the conversation")
        card.isComment = true
        expectEqual(ApplyAllText.does([card]), "Posts the reply")
        card.isComment = false
        card.ask = .change(try held("1", for: "T1"))
        card.tag = .code
        expectEqual(
            ApplyAllText.does([card]),
            "Pushes 1 commit, posts the reply and resolves the conversation")
        expectEqual(
            ApplyAllText.does([card, card]),
            "Pushes 1 commit, posts 2 replies and resolves 2 conversations")
        await end()
    }

    // MARK: - Your own words

    // They're in the proposal itself, so the card in Overview has them and they're what's posted.
    @Test func anEditIsTheReplyEverywhere() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        model.edit(try row("T1", model).card)
        expectEqual(try row("T1", model).state, .waits("Unsaved edit"))
        model.type(reply: "In my own words.", try row("T1", model).card)
        // It doesn't go while there's something you haven't saved, and that's still there later.
        #expect(try !row("T1", model).isTicked && row("T1", model).group.isEmpty)
        review.endSheet()
        page.run(.applyAll)
        let again = try #require(review.applyAll)
        let card = try row("T1", again).card
        #expect(again.isEditing(card) && again.reply(card) == "In my own words.")
        expectEqual(card.ask, .reply("The reply to T1."))
        again.save(card)
        await again.saving?.value
        let saved = try row("T1", again)
        #expect(!again.isEditing(saved.card) && saved.card.isEdited)
        #expect(saved.state == .ready && saved.isTicked)
        expectEqual(try self.card("T1").ask, .reply("In my own words."))
        #expect(try self.card("T1").isEdited && !self.card("T2").isEdited)
        ends = [try node("T1"): .failed("GitHub didn't answer.")]
        again.apply(click: UserClick())
        await again.applying?.value
        #expect(try applied.first?.contains(node("T1")) == true)
        await end()
    }

    // The agent's words again aren't an edit, and Cancel leaves them as they were.
    @Test func anEditThatChangesNothingIsNone() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        let card = { try self.row("T1", model).card }
        model.edit(try card())
        model.type(reply: "Something else.", try card())
        model.cancelEdit(try card())
        #expect(try !model.isEditing(card()) && !card().isEdited && row("T1", model).isTicked)
        model.edit(try card())
        model.type(reply: "  ", try card())
        #expect(try !model.canSave(card()))
        for text in ["Something else.", "The reply to T1."] {
            model.edit(try card())
            model.type(reply: text, try card())
            model.save(try card())
            await model.saving?.value
            expectEqual(try card().isEdited, text == "Something else.")
        }
        await end()
    }

    // MARK: - Talking to the agent

    // The notes go the way of Revise. While the agent is at it the others can go, and what comes
    // back has no tick until you give it one.
    @Test func theAgentAnswersUnderTheItem() async throws {
        let (review, model) = try await open(["T1", "T2", "T3"])
        defer { review.window.close() }
        let card = { try self.row("T1", model).card }
        model.type(notes: "Is that so?", try card())
        expectEqual(try row("T1", model).state, .waits("Unsent message"))
        #expect(try questions.text(self.card("T1")) == "Is that so?")
        #expect(try !model.canSend(row("T2", model).card))
        model.send(try card())
        await model.saving?.value
        try expectEqual(reworked, [node("T1"): "Is that so?"])
        #expect(try row("T1", model).state == .working && !row("T1", model).isTicked)
        #expect(try model.notes(card()).isEmpty && !model.canType(card()))
        expectEqual(try model.said(about: card()).map(\.text), ["Is that so?"])
        model.apply(click: UserClick())
        await model.applying?.value
        try expectEqual(applied, [[node("T2"), node("T3")]])
        try await answer("T1", line: "Yes, the account keeps it.", reply: "It is.", minutes: 1)
        #expect(try row("T1", model).state == .changed && !row("T1", model).isTicked)
        model.type(notes: "Shorter, please.", try card())
        model.send(try card())
        await model.saving?.value
        try await answer("T1", line: "It's shorter now.", reply: "Yes.", minutes: 2)
        expectEqual(
            try model.said(about: card()),
            [
                .init(isAgent: false, text: "Is that so?"),
                .init(isAgent: true, text: "Yes, the account keeps it."),
                .init(isAgent: false, text: "Shorter, please."),
                .init(isAgent: true, text: "It's shorter now."),
            ])
        model.toggle(try row("T1", model))
        model.apply(click: UserClick())
        await model.applying?.value
        try expectEqual(applied.last, [node("T1")])
        await end()
    }

    // Notes that couldn't be sent stay, with nothing said that nobody heard.
    @Test func notesThatCouldntGoStay() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        refuses = true
        let card = { try self.row("T1", model).card }
        model.type(notes: "Shorter.", try card())
        model.send(try card())
        await model.saving?.value
        #expect(try model.notes(card()) == "Shorter." && model.said(about: card()).isEmpty)
        model.type(notes: "", try card())
        #expect(try !questions.hasBox(self.card("T1")))
        await end()
    }

    // The round is done and has made a new one of it.
    private func answer(
        _ id: String, line: String, reply: String, minutes: Double
    ) async throws {
        let new = Question(
            text: "What should \(id) show?", ask: .reply(reply), line: line,
            place: "a.txt line 1", author: "user-b", body: "Two?", kind: .thread,
            at: Workspace.now.addingTimeInterval(minutes * 60), seenUntil: Workspace.now)
        await store.update { [pr, item = try node(id)] in
            $0.prs[pr]?.questions[item] = new
            $0.queue = []
        }
    }

    // MARK: - The keys and the ways out

    @Test func theKeysMoveAndTick() async throws {
        let (review, model) = try await open(["T1", "T2", "T3"])
        defer { review.window.close() }
        let view = NSHostingView(rootView: ApplyAllSheet(model: model, page: page) { _ in })
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        let window = SnapshotWindow(
            contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        window.layoutIfNeeded()
        // The list has the keyboard from the start.
        let keys = { window.firstResponder as? ApplyAllKeysView }
        await waitUntil { keys() != nil }
        func event(
            _ id: String, _ mods: Set<USKeyboard.Mod> = [], isRepeat: Bool = false
        ) throws -> NSEvent {
            try #require(
                USKeyboard.keyEvent(
                    down: true, id: id, mods: mods, isRepeat: isRepeat, window: window))
        }
        func press(_ id: String) throws { UITestApp.send(try event(id), to: window) }
        try press("ArrowDown")
        #expect(try model.selected == .item(node("T2")))
        try press("Space")
        #expect(try !row("T2", model).isTicked)
        try press("ArrowUp")
        try press("ArrowUp")
        #expect(try model.selected == .item(node("T1")))
        // A box takes the keyboard, and gives it back when it closes. ⌘↩ in there only saves.
        model.edit(try row("T1", model).card)
        await waitUntil {
            window.layoutIfNeeded()
            return window.firstResponder is WritingTextView
        }
        let save = try event("Enter", [.meta])
        #expect(window.performKeyEquivalent(with: save))
        #expect(!model.isApplying && applied.isEmpty)
        await waitUntil {
            window.layoutIfNeeded()
            return keys() != nil
        }
        try press("ArrowDown")
        #expect(try model.selected == .item(node("T2")))
        try press("ArrowUp")
        // A Return on its own sends nothing.
        try press("Enter")
        #expect(!model.isApplying && applied.isEmpty)
        // With Cmd it does, and holding it down doesn't send anything twice.
        for isRepeat in [false, true, false] {
            let key = try event("Enter", [.meta], isRepeat: isRepeat)
            #expect(window.performKeyEquivalent(with: key))
        }
        await model.applying?.value
        try expectEqual(applied, [[node("T1"), node("T3")]])
        await end()
    }

    @Test func viewGoesToItOnThePage() async throws {
        let (review, model) = try await open(["T1", "T2"])
        defer { review.window.close() }
        review.endSheet()
        #expect(review.applyAll == nil && !model.isApplying)
        page.section = .files
        page.show(card: .item(try node("T2")))
        #expect(try page.section == .feedback && page.marked == .item(node("T2")))
        await review.settle { self.page.wanted == nil }
        #expect(page.marked != nil && applied.isEmpty)
        page.section = .files
        #expect(page.marked == nil)
        await end()
    }

    // The sheet belongs to the pull request it was opened on.
    @Test func anotherPullRequestClosesIt() async throws {
        let (review, _) = try await open(["T1", "T2"])
        defer { review.window.close() }
        review.show(try Workspace.key(2))
        #expect(review.applyAll == nil && applied.isEmpty)
        await end()
    }
}
