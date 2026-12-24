// The Proposals panel (docs/behaviour/reviews.md, "The Proposals panel"): its size and title, what
// each card shows and offers, the folds, the footer and the store changes it follows. The panel
// runs on the real ProposalsFlow over a Reviews store in a temporary folder; its links record each
// call and change the store as the rounds would (ProposalsFlowTests covers the flow), and a fake
// opener stands in for the browser. A close of a panel releases its body, as the canvas does.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing

@testable import BifrostWindows

extension ProposalsLinks {
    // Links that take no click, for a test that only opens and closes the panel.
    static var idle: ProposalsLinks {
        ProposalsLinks(
            apply: { _, _ in [:] }, rework: { _, _ in false }, redoTicket: { _ in false },
            answer: { _ in false }, answerCI: { _ in false }, ciQuestion: { nil },
            applying: { [] }, lacksWorkflowScope: { false }, board: { .none },
            patch: { _ in .missing })
    }
}

@MainActor
private final class ProposalsPanelFixture {
    static let workflow = ".github/workflows/_production.yml"
    // The held workflow change of the mockup, as git writes it.
    static let patch =
        [
            "diff --git a/\(workflow) b/\(workflow)", "index 1111111..2222222 100644",
            "--- a/\(workflow)", "+++ b/\(workflow)", "@@ -1,4 +1,4 @@", "   name: Production",
            "-  permissions:", "-    contents: write", "+  permissions:", "+    contents: read",
            "   jobs:",
        ].joined(separator: "\n") + "\n"
    static let ticketNow = "Given a PR from this repository"
    static let ticketNew = "Given a PR from this repository (except Dependabot PRs)"
    static let choices = [
        Choice(label: "Add the cache to all six", suggested: true),
        Choice(label: "Reply that it's not worth it for now", suggested: false),
    ]

    let folder: TemporaryFolder
    let store: ReviewsStore
    let links = ReviewsPanelLinks()
    let opener = FakeOpener()
    let panels: ReviewsPanels
    let opened = Recorder<PanelID>()
    let closed = Recorder<PanelID>()
    let pr: PRKey
    let commit: CommitID
    var applied: [[NodeID]] = []
    var answers: [[NodeID: QuestionAnswer]] = []
    var reworked: [NodeID] = []
    var ci: OpenCIQuestion?
    let at = Date(timeIntervalSince1970: 1_794_312_000)

    // The three asks of the mockup on PR 7 of the user: a held workflow change, a ticket edit and
    // a held reply, oldest first.
    init() async throws {
        UITestApp.prepare()
        folder = try TemporaryFolder()
        let layout = ReviewsLayout(
            folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory))
        store = try await ReviewsStore.open(layout: layout, log: Recorder<StoreEvent>())
        pr = try #require(PRKey(text: "Owner-A/Repo-A#7"))
        commit = try #require(CommitID(String(repeating: "1", count: 40)))
        panels = ReviewsPanels(
            links: links, opener: opener, look: PanelLook(), menu: { nil },
            clock: ManualClock(), now: { Date() })
        let (opened, closed, panels) = (opened, closed, panels)
        links.openPanel = { opened.record($0) }
        links.closePanel = { [weak panels] in
            closed.record($0)
            panels?.releaseBody(for: $0)
        }
        links.makeProposalsFlow = { [weak self] in self?.flow($0) }
        let held = HeldChange(
            owner: try node("PRRT_1"), commit: commit, base: commit,
            message: "ci: read-only jobs", paths: [Self.workflow],
            stat: DiffStat(files: 1, added: 2, removed: 2))
        let ticket = TicketEdit(
            key: "PTF-0808", field: .criteria,
            change: "add \"except Dependabot PRs\" to the criterion",
            reply: "I've added that to PTF-0808.",
            texts: TicketTexts(current: Self.ticketNow, new: Self.ticketNew))
        try await ask(
            "PRRT_1", .change(held), minutes: 60, author: Authors.copilotLogin,
            place: "\(Self.workflow) line 12")
        try await ask("PRRT_2", .ticket(ticket), minutes: 50)
        try await ask("PRRT_3", .reply("Thanks, I've made it shorter."), minutes: 40)
    }

    func node(_ text: String) throws -> NodeID { try #require(NodeID(text)) }

    // A question of the ask on a thread of PR 7, asked the given minutes ago.
    func ask(
        _ id: String, _ ask: Ask, minutes: Double, author: String = "user-b",
        place: String = "src/a.swift line 12"
    ) async throws {
        let item = try node(id)
        let question = Question(
            text: "The reviewer wants it read-only.", ask: ask,
            line: "It's accurate, the plan job never writes.", place: place,
            author: author, body: "Make it read-only.",
            url: URL(string: "https://github.com/Owner-A/Repo-A/pull/7#discussion_r1"),
            kind: .thread, at: at.addingTimeInterval(-minutes * 60),
            seenUntil: at.addingTimeInterval(-minutes * 60 + 10))
        await store.update { [pr] state in
            var prState = state.prs[pr] ?? PRState()
            prState.questions[item] = question
            state.prs[pr] = prState
        }
    }

    // A flow whose links record each click and change the store as the rounds would.
    func flow(_ pr: PRKey) -> ProposalsFlow {
        let (store, commit, at) = (store, commit, at)
        let links = ProposalsLinks(
            apply: { [weak self] items, _ in
                self?.applied.append(items)
                return [:]
            },
            rework: { [weak self] item, _ in
                self?.reworked.append(item)
                return true
            },
            redoTicket: { _ in true },
            answer: { [weak self] list in
                self?.answers.append(list)
                await store.update { state in
                    for (item, answer) in list {
                        switch answer {
                        case .text(let text): state.prs[pr]?.questions[item]?.answer = text
                        case .handleMyself: state.prs[pr]?.questions[item] = nil
                        }
                    }
                    state.queue = [QueueEntry(pr: pr, kind: .request, at: at)]
                }
                return true
            },
            answerCI: { _ in true }, ciQuestion: { [weak self] in self?.ci },
            applying: { [] }, lacksWorkflowScope: { false },
            board: { BoardFacts(name: "Board-A") { _ in true } },
            patch: { $0.commit == commit ? .text(ProposalsPanelFixture.patch) : .missing })
        return ProposalsFlow(pr: pr, store: store, links: links)
    }

    var proposals: ProposalsPanels { panels.proposals }

    // Open the panel and wait for the held change's patch.
    func open() async {
        proposals.open(pr)
        await waitUntil { self.proposals.flow?.diffs[self.commit] != nil }
    }

    func card(_ id: String) throws -> ProposalCard {
        try #require(proposals.cards.first { $0.id == .item(try node(id)) })
    }

    // The labels of a card's buttons, in its order.
    func labels(_ card: ProposalCard) -> [String] {
        card.actions.compactMap { ProposalsPanels.label($0, on: card) }
    }

    func end() async {
        panels.releaseBody(for: .answer)
        await store.close().value
        folder.remove()
    }
}

@MainActor
@Suite("the Proposals panel", .serialized, .testTimeLimit, .tags(.window))
struct ProposalsPanelTests {
    // The panel opens 780 wide and 560 high, room for a diff line and a card's buttons.
    @Test func thePanelIs780PointsWide() {
        expectEqual(PanelKind.answer.defaultSize.w, 780)
        expectEqual(PanelKind.answer.defaultSize.h, 560)
    }

    // The title is "Proposals" with the PR after it. A second open while it's open for the PR
    // only brings it forward, with the flow and the typed text, and after a close the next open
    // starts again.
    @Test func theTitleIsProposals() async throws {
        let f = try await ProposalsPanelFixture()
        expectEqual(PanelTitle.of(.answer, rows: []), "Proposals")
        #expect(f.panels.titleSuffix(for: .answer) == nil)
        await f.open()
        expectEqual(f.opened.values, [.answer])
        expectEqual(f.panels.titleSuffix(for: .answer), "Owner-A/Repo-A #7")
        let flow = try #require(f.proposals.flow)
        let reply = CardID.item(try f.node("PRRT_3"))
        f.proposals.askForChanges(reply)
        f.proposals.draft(reply).wrappedValue = "Keep the thanks."
        f.proposals.open(f.pr)
        #expect(f.opened.values == [.answer, .answer] && f.proposals.flow === flow)
        #expect(flow.draft(reply) == "Keep the thanks." && flow.asking == [reply])
        f.proposals.close()
        #expect(f.closed.values == [.answer] && f.proposals.flow == nil)
        f.proposals.open(f.pr)
        #expect(f.proposals.flow !== flow && f.proposals.flow?.draft(reply) == "")
        await f.end()
    }

    // A held change, a ticket edit and a held reply each offer Apply and resolve, Ask for changes
    // and I'll handle it, with the mockup's intro, Apply all and after lines. Apply goes to the
    // rounds with the card's item, and Ask for changes opens its box with Send.
    @Test func eachProposalCardHasTheThreeActions() async throws {
        let f = try await ProposalsPanelFixture()
        await f.open()
        let cards = f.proposals.cards
        expectEqual(cards.map(\.tag), [.workflow, .ticket, .reply])
        for card in cards {
            expectEqual(card.actions, [.apply, .askForChanges, .handleMyself])
            expectEqual(f.labels(card), ["Apply and resolve", "Revise\u{2026}", "Discard"])
        }
        expectEqual(
            cards.map(\.after),
            [
                "Apply pushes this change and resolves the thread.",
                "Apply updates PTF-0808 in Board-A, then replies and resolves the thread.",
                "Apply posts this reply and resolves the thread.",
            ])
        expectEqual(f.proposals.intro, "3 comments need you, and there's a proposal for each.")
        #expect(f.proposals.showsApplyAll && f.proposals.applyAllText == "Apply all 3")
        let change = try f.card("PRRT_1")
        expectEqual(change.place, ".github/workflows/_production.yml line 12 · Copilot")
        expectEqual(
            change.line,
            "Changes ready - 1 file, +2 \u{2212}2. It's accurate, the plan job never "
                + "writes.")
        // What Apply and Redo are called when a ticket was written or couldn't be read.
        var ticket = try f.card("PRRT_2")
        guard case .ticket(var edit)? = ticket.ask else { throw CancellationError() }
        ticket.canReadAgain = true
        expectEqual(ProposalsPanels.label(.redo, on: ticket), "Try again")
        ticket.canReadAgain = false
        expectEqual(ProposalsPanels.label(.redo, on: ticket), "Redo")
        edit.doubtful = true
        ticket.ask = .ticket(edit)
        expectEqual(ProposalsPanels.label(.apply, on: ticket), "Reply and resolve")
        f.proposals.apply(change.id)
        await f.proposals.task?.value
        expectEqual(f.applied, [[try f.node("PRRT_1")]])
        f.proposals.askForChanges(change.id)
        expectEqual(f.proposals.flow?.asking, [change.id])
        expectEqual(change.placeholder, "What should change?")
        #expect(
            ProposalsPanels.label(.send, on: change) == "Send"
                && ProposalsPanels.label(.pick, on: change) == nil)
        f.proposals.draft(change.id).wrappedValue = "Keep write on the deploy job."
        f.proposals.send(change.id)
        await f.proposals.task?.value
        expectEqual(f.reworked, [try f.node("PRRT_1")])
        // The whole body lays out, a card with a box open included.
        let host = NSHostingController(rootView: ProposalsPanel(panels: f.proposals))
        #expect(host.sizeThatFits(in: CGSize(width: 780, height: 10_000)).height > 0)
        await f.end()
    }

    // With only an unused CI fix left, the panel says there's nothing to do rather than asking.
    @Test func anUnusedFixAsksForNothing() async throws {
        let f = try await ProposalsPanelFixture()
        await f.open()
        f.ci = nil
        let held = HeldChange(
            owner: CIHold.item, commit: f.commit, base: f.commit, message: "fix: the limit",
            paths: ["src/limit.ts"], stat: DiffStat(files: 1, added: 1, removed: 1))
        let question = CIHold.unused(held, summary: "The test expects 20.", at: f.at)
        await f.store.update { $0.prs[f.pr]?.questions = [CIHold.item: question] }
        expectEqual(f.proposals.cards.map(\.actions), [[.handleMyself]])
        expectEqual(
            f.proposals.intro, "This CI fix wasn't used, so there's nothing you need to do.")
        await f.end()
    }

    // Apply on a held CI fix says it pushes, since there's no thread to resolve, while a comment's
    // card keeps "Apply and resolve".
    @Test func applyOnAHeldCIFixSaysItPushes() async throws {
        let f = try await ProposalsPanelFixture()
        let held = HeldChange(
            owner: CIHold.item, commit: f.commit, base: f.commit, message: "fix: the limit",
            paths: ["src/limit.ts"], stat: DiffStat(files: 1, added: 1, removed: 1))
        let question = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: f.at)
        let card = ProposalCards.card(
            CIHold.item, question, board: .none, lacksWorkflowScope: false)
        expectEqual(f.labels(card), ["Apply and push", "Revise\u{2026}", "Discard"])
        let comment = ProposalCards.card(
            try f.node("PRRT_1"), question, board: .none, lacksWorkflowScope: false)
        expectEqual(f.labels(comment), ["Apply and resolve", "Revise\u{2026}", "Discard"])
        await f.end()
    }

    // The diff of a change, the ticket's new text with its reply, and a held reply start open,
    // and the reviewer's comment starts closed under "<author>'s comment". A click turns each one.
    // The ticket's new text marks what came in.
    @Test func theCommentIsFoldedAndTheDiffIsOpen() async throws {
        let f = try await ProposalsPanelFixture()
        await f.open()
        let change = try f.card("PRRT_1")
        #expect(change.fold == "The change" && change.commentFold == "Copilot's comment")
        expectEqual(change.quote, "Make it read-only.")
        #expect(f.proposals.isOpen(.proposal, of: change.id))
        #expect(!f.proposals.isOpen(.comment, of: change.id))
        let diff = try #require(f.proposals.diff(change))
        expectEqual(diff.files.map(\.path), [ProposalsPanelFixture.workflow])
        expectEqual(diff.files.first?.lines.filter { $0.kind == .add }.count, 2)
        // A small change shows whole, with its file open.
        let place = try #require(f.proposals.place(change))
        #expect(f.proposals.diffFolds.showsFiles(diff, at: place))
        #expect(f.proposals.diffFolds.isOpen(0, of: diff, at: place))
        f.proposals.toggleFile(0, at: place)
        #expect(!f.proposals.diffFolds.isOpen(0, of: diff, at: place))
        f.proposals.toggle(.comment, of: change.id)
        f.proposals.toggle(.proposal, of: change.id)
        #expect(f.proposals.isOpen(.comment, of: change.id))
        #expect(!f.proposals.isOpen(.proposal, of: change.id))
        let ticket = try f.card("PRRT_2")
        expectEqual(ticket.fold, "The new acceptance criteria")
        expectEqual(ticket.place, "PTF-0808, acceptance criteria · user-b")
        #expect(f.proposals.isOpen(.reply, of: ticket.id))
        #expect(f.proposals.isOpen(.proposal, of: ticket.id))
        let texts = TicketTexts(
            current: ProposalsPanelFixture.ticketNow, new: ProposalsPanelFixture.ticketNew)
        let pieces = try #require(f.proposals.pieces(texts))
        expectEqual(pieces.filter { $0.mark == .inserted }.map(\.text), ["(except Dependabot PRs)"])
        let shown = ProposalsPanel.ticketText(pieces, new: texts.new)
        expectEqual(String(shown.characters), ProposalsPanelFixture.ticketNew)
        // A removed piece reads with a space on each side, struck through.
        let removal = try #require(
            TextDiff.pieces("Given a PR from this repository, when", "Given a PR, when"))
        expectEqual(
            String(ProposalsPanel.ticketText(removal, new: "").characters),
            "Given a PR from this repository, when")
        expectEqual(String(ProposalsPanel.ticketText(nil, new: "plain").characters), "plain")
        try expectEqual(f.card("PRRT_3").fold, "The reply")
        await f.end()
    }

    // The diff is equal while its lines, what the user turned in this card's diff and the scale
    // are, so a store write or a click in another card doesn't lay it out again. A file is equal
    // while its own fold and full lines are, so a click in another file doesn't either.
    @Test func theDiffStaysEqualUntilSomethingInItChanges() async throws {
        let f = try await ProposalsPanelFixture()
        let hunk = PatchHunk(
            oldStart: 1, oldCount: 2, newStart: 1, newCount: 2, heading: "",
            lines: ["-a = 1", "+a = 2", " b"])
        let file = PatchFile(
            header: ["diff --git a/x b/x"], path: "x", binary: false, hunks: [hunk])
        let diff = HeldDiff(files: [file, file], bytes: 100)
        let place = DiffFolds.Place(card: .item(try f.node("PRRT_1")), commit: f.commit)
        let elsewhere = DiffFolds.Place(card: .item(try f.node("PRRT_2")), commit: f.commit)
        let metrics = PanelLook().metrics
        func view(_ diff: HeldDiff, _ folds: DiffFolds) -> DiffView {
            DiffView(
                diff: diff, place: place, turns: folds.turns(at: place), panels: f.proposals,
                metrics: metrics)
        }
        func fileView(_ index: Int, _ folds: DiffFolds) -> DiffFileView {
            let turns = folds.turns(at: place)
            return DiffFileView(
                file: diff.files[index], index: index, open: turns.isOpen(index, of: diff),
                full: turns.fullLines(index), place: place, panels: f.proposals, metrics: metrics)
        }
        var turned = DiffFolds()
        turned.toggle(0, at: place)
        var other = DiffFolds()
        other.toggle(0, at: elsewhere)
        other.showFull(1, of: 0, at: elsewhere)
        expectEqual(view(diff, DiffFolds()), view(diff, other))
        #expect(view(diff, DiffFolds()) != view(HeldDiff(files: [], bytes: 0), DiffFolds()))
        #expect(view(diff, DiffFolds()) != view(diff, turned))
        expectEqual(fileView(1, DiffFolds()), fileView(1, turned))
        #expect(fileView(0, DiffFolds()) != fileView(0, turned))
        var full = DiffFolds()
        full.showFull(1, of: 0, at: place)
        #expect(fileView(0, DiffFolds()) != fileView(0, full))
        await f.end()
    }

    // A choice card lists its options with "Suggested" on the one the session suggests, then
    // Something else and I'll handle it. A pick goes back as the answer with the option's text,
    // and the card says it's working on it in place of its body.
    @Test func aChoiceCardMarksTheSuggestedOption() async throws {
        let f = try await ProposalsPanelFixture()
        try await f.ask("PRRT_4", .choices(ProposalsPanelFixture.choices), minutes: 30)
        await f.open()
        let choice = try f.card("PRRT_4")
        #expect(choice.tag.text == "Your call" && ProposalTexts.suggested == "Suggested")
        guard case .choices(let options)? = choice.ask else {
            Issue.record("The choice card has no options.")
            return
        }
        expectEqual(options.map(\.suggested), [true, false])
        expectEqual(choice.actions, [.pick, .somethingElse, .handleMyself])
        expectEqual(f.labels(choice), ["Something else", "I'll handle it"])
        expectEqual(
            choice.after,
            "Picking one gets the change made or the reply written, ready for you to check.")
        expectEqual(choice.placeholder, "What would you like instead?")
        expectEqual(f.proposals.intro, "4 comments need you.")
        let host = NSHostingController(rootView: ProposalsPanel(panels: f.proposals))
        #expect(host.sizeThatFits(in: CGSize(width: 780, height: 10_000)).height > 0)
        f.proposals.pick(choice.id, index: 0)
        await f.proposals.task?.value
        expectEqual(f.answers, [[try f.node("PRRT_4"): .text("Add the cache to all six")]])
        let working = try f.card("PRRT_4")
        #expect(working.phase == .working && working.actions.isEmpty)
        expectEqual(working.phase.text, "Working on it, shouldn't take long...")
        await f.end()
    }

    // The footer line shows only while every card is a proposal: a question card can start a
    // round that pushes. Close is always there and closes the panel.
    @Test func theFooterShowsOnlyWhenEveryCardIsAProposal() async throws {
        let f = try await ProposalsPanelFixture()
        await f.open()
        #expect(f.proposals.showsFooterLine)
        expectEqual(ProposalTexts.footer, "Nothing is pushed or posted until you apply it.")
        expectEqual(ProposalTexts.close, "Close")
        try await f.ask("PRRT_5", .question(.offLimits), minutes: 20)
        #expect(!f.proposals.showsFooterLine)
        expectEqual(f.proposals.intro, "4 comments need you.")
        f.proposals.close()
        expectEqual(f.closed.values, [.answer])
        await f.end()
    }

    // A question card says why it needs you under its summary, has a box for "Your answer" and
    // offers Send and I'll handle it. Send gives the typed answer to the rounds, and I'll handle
    // it hands the comment to the user.
    @Test func aQuestionCardHasYourAnswerSendAndIllHandleIt() async throws {
        let f = try await ProposalsPanelFixture()
        try await f.ask("PRRT_5", .question(.offLimits), minutes: 20)
        try await f.ask("PRRT_6", .question(.unrelatedTicket), minutes: 10)
        await f.open()
        let question = try f.card("PRRT_5")
        #expect(question.tag.text == "Question" && question.placeholder == "Your answer")
        expectEqual(question.summary, "The reviewer wants it read-only.")
        expectEqual(
            question.line,
            "This comment is off-limits for an auto-fix, you'll need to take over.")
        #expect(question.after == nil && question.fold == nil)
        expectEqual(question.actions, [.send, .handleMyself])
        expectEqual(f.labels(question), ["Send", "I'll handle it"])
        try expectEqual(
            f.card("PRRT_6").line,
            "This would change a ticket unrelated to this PR, you'll need to handle this.")
        f.proposals.draft(question.id).wrappedValue = "  Leave the key file alone. "
        f.proposals.send(question.id)
        await f.proposals.task?.value
        let unrelated = try f.node("PRRT_6")
        f.proposals.handleMyself(.item(unrelated))
        await f.proposals.task?.value
        expectEqual(
            f.answers,
            [
                [try f.node("PRRT_5"): .text("Leave the key file alone.")],
                [unrelated: .handleMyself],
            ])
        try expectEqual(f.card("PRRT_5").phase, .working)
        #expect(f.proposals.cards.allSatisfy { $0.id != .item(unrelated) })
        await f.end()
    }

    // The store is observed, so a change of a round or a poll shows on the open panel, and the
    // patch of a new held change is read as it comes.
    @Test func aStoreChangeShowsOnTheOpenPanel() async throws {
        let f = try await ProposalsPanelFixture()
        await f.open()
        let changes = Mutex(0)
        withObservationTracking { _ = f.proposals.cards } onChange: {
            changes.withLock { $0 += 1 }
        }
        let other = try #require(CommitID(String(repeating: "2", count: 40)))
        let held = HeldChange(
            owner: try f.node("PRRT_7"), commit: other, base: other, message: "fix: the name",
            paths: ["src/a.swift"], stat: DiffStat(files: 1, added: 1, removed: 1))
        try await f.ask("PRRT_7", .change(held), minutes: 5)
        expectEqual(changes.withLock { $0 }, 1)
        let card = try f.card("PRRT_7")
        expectEqual(card.tag, .code)
        // The fake clone has no such commit, so its card goes out of date once its read ends.
        #expect(await waitUntil { (try? f.card("PRRT_7").phase.text) != nil })
        try expectEqual(
            f.card("PRRT_7").phase,
            .outOfDate(
                "Someone pushed to the PR and this change doesn't apply cleanly any more."))
        try expectEqual(f.card("PRRT_7").actions, [.redo, .handleMyself])
        expectEqual(f.labels(try f.card("PRRT_7")), ["Redo", "Discard"])
        await f.end()
    }

    // A card that goes quiet while the panel is open stays where it is, and moves to the resolved
    // section at the next open. The section starts closed beside other cards and open without any.
    @Test func aQuietCardMovesToItsSectionAtTheNextOpen() async throws {
        let f = try await ProposalsPanelFixture()
        await f.open()
        let (pr, third) = (f.pr, try f.node("PRRT_3"))
        await f.store.update { $0.prs[pr]?.questions[third]?.thread = .resolved }
        #expect(f.proposals.openCards.count == 3 && f.proposals.resolvedCards.isEmpty)
        expectEqual(f.proposals.intro, ProposalTexts.intro(comments: 2, allProposals: true))
        try expectEqual(f.labels(f.card("PRRT_3")), ["Bring back", "Clear"])
        f.panels.releaseBody(for: .answer)
        await f.open()
        expectEqual(f.proposals.openCards.count, 2)
        expectEqual(f.proposals.resolvedCards.map(\.id), [.item(third)])
        #expect(!f.proposals.showsResolved && !f.proposals.isOpen(.proposal, of: .item(third)))
        f.proposals.bringBack(.item(third))
        await f.proposals.task?.value
        #expect(f.proposals.openCards.count == 3 && f.proposals.resolvedCards.isEmpty)

        await f.store.update { state in
            for id in state.prs[pr]?.questions.keys.map({ $0 }) ?? [] {
                state.prs[pr]?.questions[id]?.thread = .resolved
            }
        }
        f.panels.releaseBody(for: .answer)
        await f.open()
        #expect(f.proposals.openCards.isEmpty && f.proposals.showsResolved)
        #expect(f.proposals.intro == nil && f.proposals.showsFooterLine)
        f.proposals.toggleResolved()
        #expect(!f.proposals.showsResolved)
        await f.end()
    }

    // Apply on a card whose proposal leaves the store before the Apply starts: the panel keeps the
    // card it showed at the click, which says the proposal has changed in place of its body, with
    // no buttons, and the intro stops counting it. Nothing goes to the rounds.
    @Test func applyOnACardThatWentSaysTheProposalChanged() async throws {
        let f = try await ProposalsPanelFixture()
        await f.open()
        let item = try f.node("PRRT_3")
        f.proposals.apply(.item(item))
        f.store.change { [pr = f.pr] state in state.prs[pr]?.questions[item] = nil }
        await f.proposals.task?.value
        #expect(f.applied.isEmpty)
        let card = try f.card("PRRT_3")
        #expect(card.phase == .gone && f.labels(card).isEmpty)
        expectEqual(card.phase.text, "This proposal has changed, so it can't be applied.")
        expectEqual(f.proposals.intro, "2 comments need you, and there's a proposal for each.")
        let host = NSHostingController(rootView: ProposalsPanel(panels: f.proposals))
        #expect(host.sizeThatFits(in: CGSize(width: 780, height: 10_000)).height > 0)
        await f.end()
    }

    // With only the question about failed CI left, the panel keeps that question's own intro. A
    // panel with nothing to show says so. View on GitHub opens the comment at its https address,
    // and one that doesn't open says why in the error line.
    @Test func theCIIntroAndTheLinks() async throws {
        let f = try await ProposalsPanelFixture()
        let head = try #require(CommitID("0123456789abcdef0123456789abcdef01234567"))
        f.ci = OpenCIQuestion(
            question: CIQuestion(
                text: "CI still fails. What next?", head: head, jobs: ["test"], at: Date(),
                byClaude: true),
            failedJobs: ["test", "lint"])
        await f.open()
        let first = try #require(f.proposals.cards.first)
        // The CI card has no link, so it opens nothing.
        f.proposals.openComment(first)
        f.proposals.openComment(try f.card("PRRT_1"))
        await f.proposals.task?.value
        let link = "https://github.com/Owner-A/Repo-A/pull/7#discussion_r1"
        expectEqual(f.opener.calls, [.browse(link)])
        f.opener.failure = .openFailed("The browser did not open.")
        f.proposals.openComment(try f.card("PRRT_1"))
        await f.proposals.task?.value
        expectEqual(
            f.proposals.error, ActionRefusal.openFailed("The browser did not open.").message)
        f.proposals.closeError()
        #expect(f.proposals.error == nil)
        #expect(first.id == .ci && first.place == "Failed checks on 0123456")
        #expect(first.line == "Failed: test, lint" && first.actions == [.send, .handleMyself])
        await f.store.update { $0.prs[f.pr]?.questions = [:] }
        expectEqual(f.proposals.intro, ProposalsPanels.ciIntroText)
        expectEqual(
            ProposalsPanels.ciIntroText,
            "The failed checks on this PR require your input before Bifrost can continue.")
        #expect(!f.proposals.showsFooterLine)
        f.ci = nil
        #expect(f.proposals.cards.isEmpty && f.proposals.intro == nil)
        expectEqual(ProposalsPanels.nothingText, "Nothing to review right now.")
        let host = NSHostingController(rootView: ProposalsPanel(panels: f.proposals))
        #expect(host.sizeThatFits(in: CGSize(width: 780, height: 10_000)).height > 0)
        await f.end()
    }
}
