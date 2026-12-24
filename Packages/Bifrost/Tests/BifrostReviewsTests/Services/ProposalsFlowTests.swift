// The Proposals panel's flow (docs/behaviour/reviews.md, "The Proposals panel"): the cards of a
// Reviews store in a temporary folder, and the clicks on them. The links are fakes that record
// each call and change the store as the rounds would, so no round, git or GitHub call runs.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
private final class ProposalsFixture {
    struct Rework: Equatable {
        var item: NodeID
        var notes: String?
    }

    // A patch of one workflow file that HeldPatch.files reads.
    static let patch =
        [
            "diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml",
            "index 1111111..2222222 100644", "--- a/.github/workflows/ci.yml",
            "+++ b/.github/workflows/ci.yml", "@@ -1,2 +1,2 @@", "-permissions: write-all",
            "+permissions: read-all", " jobs:",
        ].joined(separator: "\n") + "\n"

    let folder: TemporaryFolder
    let store: ReviewsStore
    let pr: PRKey
    let gate = TestGate()
    // Each Apply, each answer or each rework waits at the gate while this is true.
    var holdApply = false
    var holdAnswer = false
    // No answer gets through.
    var refuses = false
    // Ask for changes on a held CI fix is turned down, with what CI does on its line.
    var ciWaits: CIHoldReason?
    var holdRework = false
    // What each Apply answers. A done item's question leaves the store, as the rounds do it.
    var ends: [NodeID: ApplyEnd] = [:]
    var applied: [[NodeID]] = []
    var reworked: [Rework] = []
    var redone: [NodeID] = []
    var answers: [[NodeID: QuestionAnswer]] = []
    var ciAnswers: [QuestionAnswer] = []
    var ciRetries = 0
    var ci: OpenCIQuestion?
    var running: Set<NodeID> = []
    var resolved: Set<NodeID> = []
    var answered: Set<NodeID> = []
    var lacksScope = false
    var board = BoardFacts(name: "Board-A") { _ in true }
    // The patch the clone gives for each held commit, and the commits it was asked for.
    var patches: [CommitID: PatchRead] = [:]
    var patchReads: [CommitID] = []
    // The lines the flow wrote to the Event log.
    var lines: [String] = []

    init() async throws {
        folder = try TemporaryFolder()
        let layout = ReviewsLayout(
            folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory))
        store = try await ReviewsStore.open(
            layout: layout, log: Recorder<StoreEvent>(), steps: .unflushed)
        pr = try ReviewData.pr()
    }

    // The questions of PR 7, by item.
    func ask(_ questions: [(id: String, question: Question)]) async throws {
        let entries = try questions.map { (try ReviewData.node($0.id), $0.question) }
        await store.update { [pr] state in
            var prState = state.prs[pr] ?? PRState()
            for (id, question) in entries { prState.questions[id] = question }
            state.prs[pr] = prState
        }
    }

    func question(_ id: String) throws -> Question? {
        store.state.prs[pr]?.questions[try ReviewData.node(id)]
    }

    func flow() -> ProposalsFlow {
        let links = ProposalsLinks(
            apply: { [self] items, _ in
                applied.append(items)
                if holdApply { await gate.pass() }
                let done = ends.filter { if case .done = $0.value { true } else { false } }.keys
                await store.update { [pr] state in
                    for item in done { state.prs[pr]?.questions[item] = nil }
                }
                return ends
            },
            rework: { [self] item, notes in
                reworked.append(Rework(item: item, notes: notes))
                if holdRework { await gate.pass() }
                if refuses { return false }
                // A held CI fix becomes an answered CI question, as ReviewRounds.reworkCI makes it.
                if item == CIHold.item {
                    if let ciWaits {
                        await store.update { [pr] state in
                            let line = state.prs[pr]?.questions[item]?.line
                            state.prs[pr]?.questions[item]?.line = ProposalTexts.ciHeld(
                                line, now: ciWaits)
                        }
                        return false
                    }
                    await store.update { [pr] state in
                        guard let held = CIHold.waiting(in: state.prs[pr]) else { return }
                        state.prs[pr]?.questions[item] = nil
                        var ci = state.prs[pr]?.ci ?? CIMark(chain: [held.change.base])
                        ci.question = CIHold.sentBack(
                            held.question, change: held.change, answer: notes ?? "",
                            at: Rows.now)
                        state.prs[pr]?.ci = ci
                        state.queue = [QueueEntry(pr: pr, kind: .ci, at: Rows.now)]
                    }
                    return true
                }
                // As the rounds do, every open card of a shared change gets the answer.
                await store.update { [pr] state in
                    guard let prState = state.prs[pr] else { return }
                    for id in ProposalRules.sharers(of: item, in: prState) {
                        state.prs[pr]?.questions[id]?.answer = notes ?? ProposalRules.redoAnswer
                        state.prs[pr]?.questions[id]?.outOfDate = false
                    }
                    state.queue = [QueueEntry(pr: pr, kind: .request, at: Rows.now)]
                }
                return true
            },
            redoTicket: { [self] item in
                redone.append(item)
                return true
            },
            answer: { [self] list in
                answers.append(list)
                if holdAnswer { await gate.pass() }
                if refuses { return false }
                await store.update { [pr] state in
                    for (item, answer) in list {
                        switch answer {
                        case .text(let text): state.prs[pr]?.questions[item]?.answer = text
                        case .handleMyself: state.prs[pr]?.questions[item] = nil
                        }
                    }
                    state.queue = [QueueEntry(pr: pr, kind: .request, at: Rows.now)]
                }
                return true
            },
            answerCI: { [self] answer in
                ciAnswers.append(answer)
                return !refuses
            },
            ciQuestion: { [self] in ci }, applying: { [self] in running },
            lacksWorkflowScope: { [self] in lacksScope }, board: { [self] in board },
            patch: { [self] held in
                patchReads.append(held.commit)
                return patches[held.commit] ?? .missing
            },
            resolved: { [self] in resolved }, answered: { [self] in answered },
            retryCI: { [self] in
                ciRetries += 1
                return !refuses
            },
            eventLine: { [self] in lines.append($0) })
        return ProposalsFlow(pr: pr, store: store, links: links)
    }

    func end() async {
        gate.openAll()
        await ended(store.close())
        folder.remove()
    }
}

@MainActor
@Suite("the Proposals panel flow", .testTimeLimit)
struct ProposalsFlowTests {
    private typealias Sample = ProposalCardsTests

    private static func pushed() throws -> CommitID {
        try #require(CommitID("4f2a91c" + String(repeating: "0", count: 33)))
    }

    // Apply waits for the patch to show, then the card says it's applying while the Apply runs
    // and what went once it's done. The done card stays after the store drops its question.
    @Test func applyShowsApplyingThenDone() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(held), line: "It's fine.", minutes: 60))
        ])
        let item = try ReviewData.node("PRRT_1")
        let id = CardID.item(item)
        let flow = f.flow()
        #expect(flow.card(id)?.actions == [.askForChanges, .handleMyself])
        f.patches[held.commit] = .text(ProposalsFixture.patch)
        await flow.loadPatches()
        #expect(flow.patches[held.commit] == .text(ProposalsFixture.patch))
        #expect(flow.diffs[held.commit]?.files.map(\.path) == [".github/workflows/ci.yml"])
        #expect(flow.card(id)?.canApply == true)
        f.ends = [item: .done(pushed: try Self.pushed())]
        f.holdApply = true
        let task = Task { await flow.apply(id) }
        try #require(await f.gate.waitUntilHolding(1))
        let applying = try #require(flow.card(id))
        #expect(applying.phase == .applying && applying.actions.isEmpty)
        #expect(applying.phase.text == "Applying - pushing changes and resolving...")
        f.gate.open()
        await task.value
        #expect(f.applied == [[item]] && f.store.state.prs[f.pr]?.questions[item] == nil)
        let done = try #require(flow.card(id))
        #expect(done.phase == .done("Pushed 4f2a91c, replied and resolved the thread."))
        #expect(done.actions.isEmpty && flow.cards.count == 1)
        #expect(ProposalCards.intro(flow.cards) == nil)
        await f.end()
    }

    // The first Apply on unclear CI puts the reason in the card's line and sends nothing. The card
    // says why nothing went, with the line as it is now, and keeps Apply.
    @Test func anUnclearApplyKeepsItsReasonOnTheCard() async throws {
        let f = try await ProposalsFixture()
        let held = HeldChange(
            owner: CIHold.item, commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: the limit",
            paths: [".github/workflows/ci.yml"], stat: DiffStat(files: 1, added: 1, removed: 1))
        await f.store.update { [pr = f.pr] state in
            state.prs[pr, default: PRState()].questions[CIHold.item] = CIHold.question(
                held, why: .changesBehaviour, summary: "The test expects 20.", at: Rows.at(-5))
        }
        let id = CardID.item(CIHold.item)
        let flow = f.flow()
        f.patches[held.commit] = .text(ProposalsFixture.patch)
        await flow.loadPatches()
        f.ends = [CIHold.item: .failed("CI is running again. Apply again to push it anyway.")]
        f.holdApply = true
        let task = Task { await flow.apply(id) }
        try #require(await f.gate.waitUntilHolding(1))
        await f.store.update { [pr = f.pr] state in
            state.prs[pr]?.questions[CIHold.item]?.line = "The line of now."
        }
        f.gate.open()
        await task.value
        let card = try #require(flow.card(id))
        #expect(card.phase == .blocked("CI is running again. Apply again to push it anyway."))
        #expect(card.actions.contains(.apply))
        await f.end()
    }

    // A held CI fix says what went without a thread, and Ask for changes leaves a reworking card
    // while the CI question it turned the fix into waits with its answer.
    @Test func aHeldCIFixSaysWhatWentAndKeepsAReworkingCard() async throws {
        let f = try await ProposalsFixture()
        let held = HeldChange(
            owner: CIHold.item, commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: the limit",
            paths: [".github/workflows/ci.yml"], stat: DiffStat(files: 1, added: 1, removed: 1))
        let question = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: Rows.at(-5))
        await f.store.update { [pr = f.pr] state in
            var prState = PRState()
            prState.ci = CIMark(chain: [held.base], fixes: 1)
            prState.questions[CIHold.item] = question
            state.prs[pr] = prState
        }
        let id = CardID.item(CIHold.item)
        let flow = f.flow()
        f.patches[held.commit] = .text(ProposalsFixture.patch)
        await flow.loadPatches()
        #expect(flow.card(id)?.after == "Apply pushes this fix.")
        f.ends = [CIHold.item: .done(pushed: try Self.pushed())]
        await flow.apply(id)
        #expect(flow.card(id)?.phase == .done("Pushed 4f2a91c."))
        await f.end()

        let g = try await ProposalsFixture()
        await g.store.update { [pr = g.pr] state in
            var prState = PRState()
            prState.ci = CIMark(chain: [held.base], fixes: 1)
            prState.questions[CIHold.item] = question
            state.prs[pr] = prState
        }
        let again = g.flow()
        again.askForChanges(id)
        again.setDraft(id, "Fix only the test.")
        await again.send(id)
        let sent = ProposalsFixture.Rework(item: CIHold.item, notes: "Fix only the test.")
        #expect(g.reworked == [sent])
        let card = try #require(again.cards.first)
        #expect(card.id == id && card.phase == .reworking && again.cards.count == 1)
        #expect(again.asking.isEmpty && again.draft(id).isEmpty)
        // The round of the answer takes the question away, and the card goes with it.
        await g.store.update { [pr = g.pr] state in state.prs[pr]?.ci?.question = nil }
        #expect(again.cards.isEmpty)
        await g.end()
    }

    // A ticket edit's done card names the ticket, and a held reply's says it replied.
    @Test func aTicketDoneSaysUpdated() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.ticket(Sample.ticket), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("No."), minutes: 50)),
        ])
        let (ticket, reply) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        f.ends = [ticket: .done(pushed: nil)]
        await flow.apply(.item(ticket))
        f.ends = [reply: .done(pushed: nil)]
        await flow.apply(.item(reply))
        #expect(
            flow.cards.map(\.phase) == [
                .done("Updated PTF-0808, replied and resolved the thread."),
                .done("Replied and resolved the thread."),
            ])
        await f.end()
    }

    // A ticket Bifrost couldn't confirm keeps its reason, which comes from the state, and once the
    // user has sent the reply its card only says that.
    @Test func aDoubtfulTicketShowsItsReasonAndThenOnlyTheReply() async throws {
        let f = try await ProposalsFixture()
        var edit = Sample.ticket
        edit.doubtful = true
        try await f.ask([("PRRT_1", Sample.question(.ticket(edit), minutes: 60))])
        let item = try ReviewData.node("PRRT_1")
        let flow = f.flow()
        f.ends = [item: .ticketDoubtful]
        await flow.apply(.item(item))
        #expect(
            flow.card(.item(item))?.phase
                == .blocked(ProposalTexts.doubtful("PTF-0808")))
        f.ends = [item: .done(pushed: nil)]
        await flow.apply(.item(item))
        #expect(flow.cards.map(\.phase) == [.done("Replied and resolved the thread.")])
        await f.end()
    }

    // An Apply that stops says why on the card and leaves Apply on, so the next click goes
    // again. A failed ticket job points at the Event log.
    @Test func aFailedApplySaysWhyAndCanGoAgain() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.ticket(Sample.ticket), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("No."), minutes: 50)),
        ])
        let (ticket, reply) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let closed = RoundFailure.prClosed.message(for: .request)
        f.ends = [ticket: .ticketFailed, reply: .failed(closed)]
        let flow = f.flow()
        await flow.applyAll()
        let cards = flow.cards
        #expect(
            cards.map(\.phase) == [
                .blocked("Bifrost couldn't update PTF-0808, check the Event log for details."),
                .blocked(closed),
            ])
        #expect(cards.allSatisfy { $0.actions.first == .apply })
        f.ends = [reply: .done(pushed: nil)]
        await flow.apply(.item(reply))
        #expect(f.applied == [[ticket, reply], [reply]])
        #expect(flow.card(.item(reply))?.phase == .done("Replied and resolved the thread."))
        await f.end()
    }

    // A card that's out of date offers Redo it and no Apply. A held change goes back to the
    // session, so the card says it's reworking, and a ticket edit only has its field read again.
    @Test func outOfDateOffersRedoIt() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(try Sample.held()), minutes: 60, outOfDate: true)),
            ("PRRT_2", Sample.question(.ticket(Sample.ticket), minutes: 50, outOfDate: true)),
        ])
        let (change, ticket) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        let card = try #require(flow.card(.item(change)))
        #expect(
            card.phase
                == .outOfDate(
                    "Someone pushed to the PR and this change doesn't apply cleanly any more."))
        #expect(card.actions == [.redo, .handleMyself])
        await flow.apply(.item(change))
        #expect(f.applied.isEmpty)
        await flow.redo(.item(change))
        #expect(f.reworked == [ProposalsFixture.Rework(item: change, notes: nil)])
        let reworking = try #require(flow.card(.item(change)))
        #expect(reworking.phase == .reworking && reworking.actions.isEmpty)
        #expect(
            reworking.phase.text == "Reworking this one with your notes, it shouldn't take long.")
        await flow.redo(.item(ticket))
        #expect(f.redone == [ticket] && f.reworked.count == 1)
        await f.end()
    }

    // Without the workflow scope a workflow change says what to run, and Apply stays on, since
    // Apply reads the scopes again before it gives up. An Apply that only found out at the push
    // says so too, and the click works once the login has the scope.
    @Test func noWorkflowScopeSaysWhatToRunAndKeepsApply() async throws {
        let f = try await ProposalsFixture()
        let workflow = try Sample.held()
        let code = try Sample.held("src/a.swift", commit: ReviewData.baseHex)
        try await f.ask([
            ("PRRT_1", Sample.question(.change(workflow), minutes: 60)),
            ("PRRT_2", Sample.question(.change(code), minutes: 50)),
        ])
        let patch = PatchRead.text(ProposalsFixture.patch)
        f.patches = [workflow.commit: patch, code.commit: patch]
        let (first, second) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        await flow.loadPatches()
        f.lacksScope = true
        let off = try #require(flow.card(.item(first)))
        #expect(off.phase == .noWorkflowScope && off.canApply)
        #expect(
            off.phase.text
                == "Bifrost can't push workflow files without the workflow scope on your GitHub "
                + "login - run gh auth refresh -h github.com -s workflow, then apply it.")
        #expect(off.actions == [.apply, .askForChanges, .handleMyself])
        #expect(flow.card(.item(second))?.canApply == true)
        #expect(flow.applyAllItems == [first, second])
        f.lacksScope = false
        f.ends = [first: .noWorkflowScope]
        await flow.apply(.item(first))
        let pushed = try #require(flow.card(.item(first)))
        #expect(pushed.phase == .noWorkflowScope && pushed.canApply)
        #expect(pushed.actions.first == .apply)
        f.ends = [first: .done(pushed: try Self.pushed())]
        await flow.apply(.item(first))
        #expect(flow.card(.item(first))?.phase == .done(ProposalTexts.pushed(try Self.pushed())))
        await f.end()
    }

    // A held CI fix on the PR's CI chain, in a store of its own.
    private static func ciFix(_ f: ProposalsFixture) async throws -> HeldChange {
        let held = HeldChange(
            owner: CIHold.item, commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: the limit",
            paths: [".github/workflows/ci.yml"], stat: DiffStat(files: 1, added: 1, removed: 1))
        let question = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: Rows.at(-5))
        let key = [try #require(JobID(101))]
        await f.store.update { [pr = f.pr] state in
            var prState = PRState()
            prState.ci = CIMark(
                chain: [held.base], fixes: 1, handledHead: held.base, handled: key)
            prState.questions[CIHold.item] = question
            state.prs[pr] = prState
        }
        return held
    }

    // CI hasn't an answer yet, so the notes for a held CI fix can't go. The card says so and keeps
    // them in its box.
    @Test(arguments: [
        (
            CIHoldReason.running,
            "CI is running again, so your notes weren't sent. Send them again when it's finished."
        ),
        (
            .cantTell,
            "Bifrost couldn't tell whether this is still needed, so your notes weren't sent. Send "
                + "them again in a moment."
        ),
    ])
    func notesThatHaveToWaitStayInTheBox(_ why: CIHoldReason, _ text: String) async throws {
        let f = try await ProposalsFixture()
        _ = try await Self.ciFix(f)
        f.ciWaits = why
        let id = CardID.item(CIHold.item)
        let flow = f.flow()
        flow.askForChanges(id)
        flow.setDraft(id, "Fix only the test.")
        await flow.send(id)
        #expect(flow.card(id)?.phase == .blocked(text))
        #expect(flow.asking == [id] && flow.draft(id) == "Fix only the test.")
        #expect(flow.card(id)?.actions.contains(.askForChanges) == true)
        await f.end()
    }

    // git couldn't hand over the patch just now. The change isn't out of date for it, so the card
    // says so with Apply off, and the next read shows the patch.
    @Test func aPatchGitCantHandOverYetIsReadAgain() async throws {
        let f = try await ProposalsFixture()
        let held = try await Self.ciFix(f)
        f.patches[held.commit] = .unread
        let id = CardID.item(CIHold.item)
        let flow = f.flow()
        await flow.loadPatches()
        #expect(f.store.state.prs[f.pr]?.questions[CIHold.item]?.outOfDate == false)
        #expect(
            flow.card(id)?.phase
                == .blocked("Bifrost couldn't read this change just now, so it's trying again."))
        #expect(flow.card(id)?.actions.contains(.apply) == false)
        f.patches[held.commit] = .text(ProposalsFixture.patch)
        await flow.loadPatches()
        #expect(flow.card(id)?.phase == .ready && f.patchReads.count == 2)
        #expect(flow.card(id)?.actions.contains(.apply) == true)
        await f.end()
    }

    // The commit of a CI fix is gone, so nothing can apply it. The card says that rather than that
    // it wasn't needed, and the failure is free for another round.
    @Test func aCIFixThatsGoneSaysSo() async throws {
        let f = try await ProposalsFixture()
        _ = try await Self.ciFix(f)
        let flow = f.flow()
        await flow.loadPatches()
        let state = f.store.state.prs[f.pr]
        #expect(state?.questions[CIHold.item] == nil && state?.ci?.handledHead == nil)
        #expect(state?.ci?.chain.count == 1 && state?.ci?.fixes == 1)
        let card = try #require(flow.card(.item(CIHold.item)))
        #expect(
            card.phase.text
                == "This fix isn't in Bifrost's copy of the repository any more, so it'll make "
                + "another one if the checks still fail.")
        #expect(card.actions.isEmpty && f.lines.count == 1)
        await f.end()
    }

    // Ask for changes opens the box, and Send takes the trimmed notes back to the session. The
    // card says it's reworking while the store holds them, and shows the round's new proposal
    // once there is one.
    @Test func askForChangesShowsReworking() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.change(try Sample.held()), minutes: 60))])
        let item = try ReviewData.node("PRRT_1")
        let id = CardID.item(item)
        let flow = f.flow()
        flow.askForChanges(id)
        #expect(flow.asking == [id] && flow.card(id)?.placeholder == "What should change?")
        flow.setDraft(id, "   ")
        await flow.send(id)
        #expect(f.reworked.isEmpty && flow.asking == [id])
        flow.setDraft(id, " Keep write on the deploy job. ")
        await flow.send(id)
        let notes = "Keep write on the deploy job."
        #expect(f.reworked == [ProposalsFixture.Rework(item: item, notes: notes)])
        #expect(flow.card(id)?.phase == .reworking)
        #expect(flow.asking.isEmpty && flow.draft(id).isEmpty)
        let new = try Sample.held(commit: ReviewData.baseHex)
        await f.store.update { [pr = f.pr] state in
            state.prs[pr]?.questions[item]?.answer = nil
            state.prs[pr]?.questions[item]?.ask = .change(new)
        }
        #expect(flow.card(id)?.phase == .ready && flow.card(id)?.ask == .change(new))
        await f.end()
    }

    // Notes for a reply that couldn't go stay in the box, and its card says so.
    @Test func notesForAReplyThatCannotGoStay() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.reply("No."), minutes: 60))])
        let id = CardID.item(try ReviewData.node("PRRT_1"))
        let flow = f.flow()
        flow.askForChanges(id)
        flow.setDraft(id, "Make it shorter.")
        f.refuses = true
        for _ in 0..<2 {
            await flow.send(id)
            #expect(flow.card(id)?.phase == .blocked(ProposalTexts.notSent))
            #expect(flow.draft(id) == "Make it shorter." && flow.asking == [id])
        }
        #expect(flow.card(id)?.actions.contains(.apply) == true)
        f.refuses = false
        await flow.send(id)
        #expect(flow.card(id)?.phase == .reworking && flow.asking.isEmpty)
        await f.end()
    }

    // While a card's Apply runs, or one this panel didn't start, the card takes no click: no
    // second Apply, no Ask for changes or Send of notes typed before, no I'll handle it (which
    // wouldn't stop the push), and Apply all leaves it alone.
    @Test func aBusyCardTakesNoSecondClick() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(held), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("No."), minutes: 50)),
        ])
        f.patches[held.commit] = .text(ProposalsFixture.patch)
        let (change, reply) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        await flow.loadPatches()
        flow.askForChanges(.item(change))
        flow.setDraft(.item(change), "Keep write on the deploy job.")
        f.ends = [change: .done(pushed: try Self.pushed())]
        f.holdApply = true
        let task = Task { await flow.apply(.item(change)) }
        try #require(await f.gate.waitUntilHolding(1))
        await flow.apply(.item(change))
        await flow.send(.item(change))
        flow.cancel(.item(change))
        flow.askForChanges(.item(change))
        await flow.handleMyself(.item(change))
        await flow.applyAll()
        #expect(f.applied == [[change]] && flow.asking.isEmpty)
        #expect(f.answers.isEmpty && f.reworked.isEmpty)
        f.running = [reply]
        #expect(flow.card(.item(reply))?.phase == .applying)
        await flow.apply(.item(reply))
        f.gate.open()
        await task.value
        #expect(f.applied == [[change]])
        await f.end()
    }

    // While a pick or an answer goes, its card takes no other click: no second pick, no Send
    // and no I'll handle it.
    @Test func aCardWaitingOnAnAnswerTakesNoOtherClick() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.choices(Sample.choices), minutes: 60)),
            ("PRRT_2", Sample.question(.question(.offLimits), minutes: 50)),
        ])
        let (choice, question) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        flow.somethingElse(.item(choice))
        flow.setDraft(.item(choice), "Neither of them.")
        flow.setDraft(.item(question), "Leave it as it is.")
        f.holdAnswer = true
        let picking = Task { await flow.pick(.item(choice), index: 0) }
        try #require(await f.gate.waitUntilHolding(1))
        await flow.pick(.item(choice), index: 1)
        await flow.send(.item(choice))
        await flow.handleMyself(.item(choice))
        let sending = Task { await flow.send(.item(question)) }
        try #require(await f.gate.waitUntilHolding(2))
        await flow.send(.item(question))
        await flow.handleMyself(.item(question))
        let first = Sample.choices[0].label
        #expect(
            f.answers == [[choice: .text(first)], [question: .text("Leave it as it is.")]])
        f.gate.openAll()
        await picking.value
        await sending.value
        #expect(f.answers.count == 2)
        #expect(flow.cards.map(\.phase) == [.working, .working])
        await f.end()
    }

    // Apply all takes each card that's ready as it is, in card order: a held change once for both
    // cards that share it, a held reply and a ticket edit with its texts. Choices, a question, a
    // ticket edit still waiting for its texts and a change git can't hand over stay.
    @Test func applyAllSendsOnlyTheApplicableCardsInOrder() async throws {
        let f = try await ProposalsFixture()
        let shared = try Sample.held()
        let large = try Sample.held("src/b.swift", commit: ReviewData.baseHex)
        var waiting = Sample.ticket
        waiting.texts = nil
        try await f.ask([
            ("PRRT_1", Sample.question(.change(shared), minutes: 60)),
            ("PRRT_2", Sample.question(.choices(Sample.choices), minutes: 55)),
            ("PRRT_3", Sample.question(.reply("No."), minutes: 50)),
            ("PRRT_4", Sample.question(.question(.offLimits), minutes: 45)),
            ("PRRT_5", Sample.question(.ticket(waiting), minutes: 40)),
            ("PRRT_6", Sample.question(.change(large), minutes: 35)),
            ("PRRT_7", Sample.question(.ticket(Sample.ticket), minutes: 30)),
            ("PRRT_8", Sample.question(.change(shared), minutes: 25)),
        ])
        f.patches = [shared.commit: .text(ProposalsFixture.patch), large.commit: .overflow]
        let ids = try (1...8).map { try ReviewData.node("PRRT_\($0)") }
        let flow = f.flow()
        await flow.loadPatches()
        #expect(flow.applyAllItems == [ids[0], ids[2], ids[6]])
        #expect(flow.applyAllCount == 4 && flow.showsApplyAll)
        #expect(ProposalTexts.applyAll(flow.applyAllCount) == "Apply all 4")
        for item in [ids[0], ids[2], ids[6], ids[7]] { f.ends[item] = .done(pushed: nil) }
        await flow.applyAll()
        #expect(f.applied == [[ids[0], ids[2], ids[6]]])
        let done = flow.cards.filter { if case .done = $0.phase { true } else { false } }
        #expect(done.map(\.id) == [ids[0], ids[2], ids[6], ids[7]].map(CardID.item))
        #expect(flow.applyAllCount == 0 && !flow.showsApplyAll)
        await flow.applyAll()
        #expect(f.applied.count == 1)
        await f.end()
    }

    // A pick goes back as the answer with the option's label, and the card says it's on its way
    // until the round settles the item.
    @Test func pickSendsTheLabel() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.choices(Sample.choices), minutes: 60))])
        let item = try ReviewData.node("PRRT_1")
        let flow = f.flow()
        await flow.pick(.item(item), index: 5)
        #expect(f.answers.isEmpty)
        await flow.pick(.item(item), index: 1)
        #expect(f.answers == [[item: .text("Reply that it's not worth it for now")]])
        let card = try #require(flow.card(.item(item)))
        #expect(card.phase == .working && card.actions.isEmpty)
        #expect(card.phase.text == "Working on it, shouldn't take long...")
        await f.store.update { [pr = f.pr] state in state.prs[pr]?.questions[item] = nil }
        #expect(flow.card(.item(item)) == nil)
        await f.end()
    }

    // Something else opens the box of a choice card, Cancel closes it and drops the text, and
    // Send takes the user's own option back as the answer.
    @Test func somethingElseSendsTheText() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.choices(Sample.choices), minutes: 60))])
        let item = try ReviewData.node("PRRT_1")
        let id = CardID.item(item)
        let flow = f.flow()
        flow.setDraft(id, "Cache only the release workflow.")
        await flow.send(id)
        #expect(f.answers.isEmpty)
        flow.somethingElse(id)
        #expect(flow.asking == [id] && flow.card(id)?.placeholder == "What would you like instead?")
        flow.cancel(id)
        #expect(flow.asking.isEmpty && flow.draft(id).isEmpty)
        flow.somethingElse(id)
        flow.setDraft(id, "Cache only the release workflow.")
        await flow.send(id)
        #expect(f.answers == [[item: .text("Cache only the release workflow.")]])
        #expect(flow.card(id)?.phase == .working && flow.asking.isEmpty)
        await f.end()
    }

    // An answer that couldn't go says so on its card, which keeps its buttons, its box and what was
    // typed. The next try takes that back.
    @Test func anAnswerThatDidntGoStaysAndSaysSo() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.choices(Sample.choices), minutes: 60)),
            ("PRRT_2", Sample.question(.question(.asked), minutes: 50)),
        ])
        f.ci = try Sample.ci()
        let choice = CardID.item(try ReviewData.node("PRRT_1"))
        let question = CardID.item(try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        let failed = CardPhase.blocked("Couldn't send this. Try again.")
        f.refuses = true
        await flow.pick(choice, index: 0)
        #expect(flow.card(choice)?.phase == failed)
        flow.somethingElse(choice)
        for id in [choice, question, .ci] {
            flow.setDraft(id, "Leave it as it is.")
            await flow.send(id)
            #expect(flow.card(id)?.phase == failed && flow.draft(id) == "Leave it as it is.")
        }
        #expect(flow.asking == [choice])
        #expect(flow.card(choice)?.actions == [.pick, .somethingElse, .handleMyself])
        await flow.handleMyself(question)
        #expect(flow.card(question)?.phase == failed)

        (f.refuses, f.holdAnswer) = (false, true)
        let sending = Task { await flow.send(question) }
        try #require(await f.gate.waitUntilHolding(1))
        #expect(flow.card(question)?.phase == .ready && flow.card(question)?.busy == true)
        f.gate.openAll()
        await sending.value
        #expect(flow.card(question)?.phase == .working && flow.draft(question).isEmpty)
        await f.end()
    }

    // The Proposals panel and the review window each have a flow, and an answer in the one shows
    // in the other while the round that takes it waits or runs.
    @Test func anAnswerFromElsewhereShowsAsWorking() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.choices(Sample.choices), minutes: 60)),
            ("PRRT_2", Sample.question(.question(.asked), minutes: 50)),
        ])
        let ids = try ["PRRT_1", "PRRT_2"].map { CardID.item(try ReviewData.node($0)) }
        let (here, there) = (f.flow(), f.flow())
        there.setDraft(ids[0], "Typed there.")
        await here.pick(ids[0], index: 0)
        #expect(there.cards.map(\.phase) == [.working, .ready])
        #expect(there.card(ids[0])?.actions.isEmpty == true)
        await there.handleMyself(ids[1])
        #expect(here.cards.map(\.id) == [ids[0]])
        // Nothing takes it any more, so nothing says it's on its way.
        await f.store.update { $0.queue = [] }
        #expect(there.cards.isEmpty)

        let asked = try Sample.ci().question
        await f.store.update { [pr = f.pr] state in
            var ci = state.prs[pr]?.ci ?? CIMark(chain: [])
            ci.question = asked
            ci.question?.answer = "Retry them."
            state.prs[pr]?.ci = ci
            state.queue = [QueueEntry(pr: pr, kind: .ci, at: Rows.now)]
        }
        #expect(there.card(.ci)?.phase == .working)
        await f.end()
    }

    // A round that ends without a result, or that you call off, leaves the answer for the next one.
    // Nothing works on it then, so no card says so, in the place you answered it either.
    @Test func aCardStopsWorkingWithItsRound() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.choices(Sample.choices), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("No."), minutes: 50)),
        ])
        let ids = try ["PRRT_1", "PRRT_2"].map { CardID.item(try ReviewData.node($0)) }
        let flow = f.flow()
        await flow.pick(ids[0], index: 0)
        flow.askForChanges(ids[1])
        flow.setDraft(ids[1], "Shorter.")
        await flow.send(ids[1])
        #expect(flow.cards.map(\.phase) == [.working, .reworking])
        func round(_ kind: PRSessionKind?) async {
            await f.store.update { [pr = f.pr] state in
                state.queue = []
                state.prs[pr]?.round = kind.map {
                    ActiveRound(phase: .running, startedAt: Rows.now, at: Rows.now, kind: $0)
                }
            }
        }
        await round(.request)
        #expect(flow.cards.map(\.phase) == [.working, .reworking])
        await round(nil)
        #expect(flow.cards.isEmpty)

        // The same for the failed checks.
        var asked = try Sample.ci()
        f.ci = asked
        flow.setDraft(.ci, "Retry them.")
        await flow.send(.ci)
        f.ci = nil
        asked.question.answer = "Retry them."
        await f.store.update { [pr = f.pr, question = asked.question] state in
            var ci = state.prs[pr]?.ci ?? CIMark(chain: [])
            ci.question = question
            state.prs[pr]?.ci = ci
        }
        await round(.ci)
        #expect(flow.card(.ci)?.phase == .working && f.flow().card(.ci)?.phase == .working)
        await round(nil)
        #expect(flow.cards.isEmpty)
        await f.end()
    }

    // A question card's typed answer stays while the store changes around it, and Send needs no
    // box to open. A text over the limit is cut.
    @Test func aQuestionCardKeepsItsTypedAnswerWhenTheStoreChanges() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.question(.offLimits), minutes: 60))])
        let item = try ReviewData.node("PRRT_1")
        let id = CardID.item(item)
        let flow = f.flow()
        flow.setDraft(id, String(repeating: "a", count: Question.maxAnswer + 5))
        #expect(flow.draft(id).count == Question.maxAnswer)
        flow.setDraft(id, "Leave it as it is.")
        try await f.ask([("PRRT_2", Sample.question(.change(try Sample.held()), minutes: 10))])
        #expect(flow.draft(id) == "Leave it as it is." && flow.cards.count == 2)
        await flow.send(id)
        #expect(f.answers == [[item: .text("Leave it as it is.")]])
        #expect(flow.card(id)?.phase == .working && flow.draft(id).isEmpty)
        await f.end()
    }

    // The CI card's text belongs to the CI question it was typed for: a new question starts with
    // an empty box, so the old text never goes to it.
    @Test func aCIAnswerResetsForANewCIQuestion() async throws {
        let f = try await ProposalsFixture()
        let first = try Sample.ci()
        f.ci = first
        let flow = f.flow()
        #expect(flow.cards.map(\.id) == [.ci])
        flow.setDraft(.ci, "Retry it.")
        #expect(flow.draft(.ci) == "Retry it.")
        var next = first
        next.question = CIQuestion(
            text: "The new head fails too. What next?",
            head: try ReviewData.commit(ReviewData.oldHex), jobs: ["test"], at: Rows.at(-2),
            byClaude: false)
        f.ci = next
        #expect(flow.draft(.ci).isEmpty && flow.drafts[.ci] == nil)
        await flow.send(.ci)
        #expect(f.ciAnswers.isEmpty)
        flow.setDraft(.ci, "Skip the flaky test.")
        await flow.send(.ci)
        #expect(f.ciAnswers == [.text("Skip the flaky test.")])
        await f.end()
    }

    // After a round that was stopped, the box starts with the answer that the round took. Emptying
    // it keeps it empty, and a card with Try again has no box.
    @Test func theCIBoxStartsWithTheAnswerOfAStoppedRound() async throws {
        let f = try await ProposalsFixture()
        f.ci = try Sample.ci()
        f.ci?.question.answered = CIQuestion.Answered(
            text: "Flaky?", byClaude: true, answer: "Fix the test.")
        let flow = f.flow()
        #expect(flow.draft(.ci) == "Fix the test.")
        flow.setDraft(.ci, "")
        #expect(flow.draft(.ci).isEmpty)
        flow.setDraft(.ci, "Fix only the test.")
        await flow.send(.ci)
        #expect(f.ciAnswers == [.text("Fix only the test.")])
        f.ci?.question.step = .again
        #expect(flow.drafts[.ci] == nil)
        await f.end()
    }

    // Try again goes only from a card that has it.
    @Test func tryAgainOnTheCICardStartsARound() async throws {
        let f = try await ProposalsFixture()
        f.ci = try Sample.ci()
        let flow = f.flow()
        await flow.tryAgain(.ci)
        #expect(f.ciRetries == 0)
        f.ci?.question.step = .again
        await flow.tryAgain(.ci)
        #expect(f.ciRetries == 1 && f.ciAnswers.isEmpty)
        await f.end()
    }

    // I'll handle it makes an item the user's, and the CI on this head too, and their cards go.
    @Test func illHandleItHandsTheCardToTheUser() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.change(try Sample.held()), minutes: 60))])
        f.ci = try Sample.ci()
        let item = try ReviewData.node("PRRT_1")
        let flow = f.flow()
        await flow.handleMyself(.item(item))
        #expect(f.answers == [[item: .handleMyself]] && flow.card(.item(item)) == nil)
        await flow.handleMyself(.ci)
        #expect(f.ciAnswers == [.handleMyself])
        await f.end()
    }

    // A patch over the 200,000 bytes the card used to cap it at still applies, from Apply and
    // Apply all alike, and its diff starts collapsed. Apply sends the item, never the diff, so
    // it's the same whether the user shows the change or not.
    @Test func aLargeDiffStillApplies() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(held), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("No."), minutes: 50)),
        ])
        let long = (0..<2_500).map { "+" + String(repeating: "x", count: 99) + "\($0)" }
        let large =
            ([
                "diff --git a/app.min.js b/app.min.js", "index 1111111..2222222 100644",
                "--- a/app.min.js", "+++ b/app.min.js", "@@ -0,0 +1,2500 @@",
            ] + long).joined(separator: "\n") + "\n"
        #expect(large.utf8.count > 200_000)
        f.patches[held.commit] = .text(large)
        let item = try ReviewData.node("PRRT_1")
        let flow = f.flow()
        await flow.loadPatches()
        let card = try #require(flow.card(.item(item)))
        #expect(card.phase == .ready && card.canApply)
        #expect(card.actions == [.apply, .askForChanges, .handleMyself])
        let diff = try #require(flow.diffs[held.commit])
        #expect(diff.startsCollapsed && !diff.startsFolded(0))
        #expect(flow.applyAllItems == [item, try ReviewData.node("PRRT_2")])
        f.ends = [item: .done(pushed: try Self.pushed())]
        await flow.apply(.item(item))
        #expect(f.applied == [[item]])
        await f.end()
    }

    // A patch over git's own limit has no text to show, so Apply goes off with the reason, and
    // Apply all leaves it out.
    @Test func aDiffGitCantHandOverTurnsApplyOff() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([("PRRT_1", Sample.question(.change(held), minutes: 60))])
        f.patches[held.commit] = .overflow
        let id = CardID.item(try ReviewData.node("PRRT_1"))
        let flow = f.flow()
        await flow.loadPatches()
        let card = try #require(flow.card(id))
        #expect(
            card.phase
                == .blocked(
                    "This change is too large for Bifrost to read, so it can't be applied from "
                        + "here."))
        #expect(!card.canApply && card.actions == [.askForChanges, .handleMyself])
        #expect(flow.applyAllItems.isEmpty && flow.diffs[held.commit] == nil)
        await flow.apply(id)
        #expect(f.applied.isEmpty)
        await f.end()
    }

    // A patch with a file that isn't UTF-8 shows as something else than the file, so Apply goes
    // off with the reason too.
    @Test func aFileBifrostCantDisplayTurnsApplyOff() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([("PRRT_1", Sample.question(.change(held), minutes: 60))])
        let lossy = ProposalsFixture.patch.replacingOccurrences(
            of: "read-all", with: "read-\u{FFFD}ll")
        f.patches[held.commit] = .text(lossy)
        let id = CardID.item(try ReviewData.node("PRRT_1"))
        let flow = f.flow()
        await flow.loadPatches()
        let card = try #require(flow.card(id))
        #expect(
            card.phase
                == .blocked(
                    "Bifrost can't show you one of the files in this fix, so 'Apply' is disabled. "
                        + "Revise it, or handle the comment yourself."))
        #expect(!card.canApply && flow.diffs[held.commit] == nil)
        await f.end()
    }

    // A held commit that git can't hand over any more (Remove all clones, or a gc) sends every
    // card that holds it out of date in the store, as Apply would, so Redo it works. Each commit
    // is read once.
    @Test func aPatchThatWontLoadShowsOutOfDate() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(held), minutes: 60)),
            ("PRRT_2", Sample.question(.change(held), minutes: 50)),
        ])
        let item = try ReviewData.node("PRRT_1")
        let flow = f.flow()
        await flow.loadPatches()
        await flow.loadPatches()
        #expect(f.patchReads == [held.commit] && flow.patches[held.commit] == .missing)
        #expect(try f.question("PRRT_1")?.outOfDate == true)
        #expect(try f.question("PRRT_2")?.outOfDate == true)
        let card = try #require(flow.card(.item(item)))
        #expect(
            card.phase
                == .outOfDate(
                    "Someone pushed to the PR and this change doesn't apply cleanly any more."))
        #expect(card.actions == [.redo, .handleMyself])
        await flow.redo(.item(item))
        #expect(f.reworked == [ProposalsFixture.Rework(item: item, notes: nil)])
        await f.end()
    }
}

extension ProposalsFlowTests {
    // A card with a click on its way shows no buttons and stays out of Apply all. A card the
    // running round took, or one a kept applying outbox holds, only keeps Apply, which goes on
    // with that Apply.
    @Test func aBusyCardShowsNoButtonsAndStaysOutOfApplyAll() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.reply("No."), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("Yes."), minutes: 50)),
            ("PRRT_3", Sample.question(.reply("Maybe."), minutes: 40)),
        ])
        let (one, two, three) = (
            try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"),
            try ReviewData.node("PRRT_3")
        )
        let flow = f.flow()
        #expect(flow.applyAllItems == [one, two, three] && flow.applyAllCount == 3)
        flow.askForChanges(.item(one))
        flow.setDraft(.item(one), "Shorter, please.")
        f.holdRework = true
        let sending = Task { await flow.send(.item(one)) }
        try #require(await f.gate.waitUntilHolding(1))
        let busy = try #require(flow.card(.item(one)))
        #expect(busy.busy && busy.actions.isEmpty)
        #expect(flow.applyAllItems == [two, three] && flow.applyAllCount == 2)
        let head = try ReviewData.commit()
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: Rows.at(-5),
            seen: [three: Rows.at(-60)],
            posts: [try Posts.reply("PRRT_3", "Maybe."), try Posts.resolve("PRRT_3")],
            applying: true, stopped: true)
        await f.store.update { [pr = f.pr] state in
            state.prs[pr]?.round = ActiveRound(
                phase: .running, startedAt: Rows.now, at: Rows.now, kind: .request,
                items: [two: Rows.at(-60)])
            state.prs[pr]?.outbox = outbox
        }
        #expect(flow.card(.item(two))?.actions == [.apply])
        #expect(flow.card(.item(three))?.actions == [.apply])
        f.gate.openAll()
        await sending.value
        #expect(flow.card(.item(one))?.phase == .reworking)
        await f.end()
    }

    // Apply all takes a shared change through its oldest card, so while that card is busy the
    // change stays out, and "Apply all <n>" doesn't count its newer card either: the count is
    // what Apply all runs.
    @Test func anOlderBusySharerKeepsItsChangeOutOfTheApplyAllCount() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(held), minutes: 60)),
            ("PRRT_2", Sample.question(.change(held), minutes: 50)),
            ("PRRT_3", Sample.question(.reply("No."), minutes: 40)),
            ("PRRT_4", Sample.question(.reply("Yes."), minutes: 30)),
        ])
        f.patches = [held.commit: .text(ProposalsFixture.patch)]
        let ids = try (1...4).map { try ReviewData.node("PRRT_\($0)") }
        let flow = f.flow()
        await flow.loadPatches()
        #expect(flow.applyAllItems == [ids[0], ids[2], ids[3]] && flow.applyAllCount == 4)
        flow.askForChanges(.item(ids[0]))
        flow.setDraft(.item(ids[0]), "Only the plan job, please.")
        f.holdRework = true
        let sending = Task { await flow.send(.item(ids[0])) }
        try #require(await f.gate.waitUntilHolding(1))
        #expect(flow.card(.item(ids[1]))?.actions.contains(.apply) == true)
        #expect(flow.applyAllItems == [ids[2], ids[3]] && flow.applyAllCount == 2)
        #expect(ProposalTexts.applyAll(flow.applyAllCount) == "Apply all 2")
        await flow.applyAll()
        #expect(f.applied == [[ids[2], ids[3]]])
        f.gate.openAll()
        await sending.value
        await f.end()
    }

    // A done end closes the card's Ask for changes box, and notes typed before a card went out of
    // date go with Redo it instead of the fixed line.
    @Test func aDoneEndClosesTheBoxAndRedoTakesTypedNotes() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.reply("No."), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("Yes."), minutes: 50)),
        ])
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        flow.askForChanges(.item(one))
        flow.setDraft(.item(one), "Shorter, please.")
        f.ends = [one: .done(pushed: nil)]
        await flow.apply(.item(one))
        #expect(flow.card(.item(one))?.phase == .done(ProposalTexts.replied))
        #expect(!flow.asking.contains(.item(one)) && flow.draft(.item(one)).isEmpty)
        flow.askForChanges(.item(two))
        flow.setDraft(.item(two), " Say why it's safe. ")
        await f.store.update { [pr = f.pr] state in
            state.prs[pr]?.questions[two]?.outOfDate = true
        }
        await flow.redo(.item(two))
        #expect(f.reworked == [ProposalsFixture.Rework(item: two, notes: "Say why it's safe.")])
        #expect(flow.card(.item(two))?.phase == .reworking && flow.asking.isEmpty)
        await f.end()
    }

    // Ask for changes on one card of a shared change answers both in the rounds, so both cards say
    // they're reworking and the intro still counts both.
    @Test func aReworkOfASharedChangeShowsEveryCardReworking() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(held), minutes: 60)),
            ("PRRT_2", Sample.question(.change(held), minutes: 50)),
        ])
        let (one, two) = (try ReviewData.node("PRRT_1"), try ReviewData.node("PRRT_2"))
        let flow = f.flow()
        flow.askForChanges(.item(two))
        flow.setDraft(.item(two), "Only the plan job, please.")
        await flow.send(.item(two))
        #expect(f.reworked.map(\.item) == [two])
        #expect(flow.cards.map(\.id) == [.item(one), .item(two)])
        #expect(flow.cards.allSatisfy { $0.phase == .reworking })
        #expect(
            ProposalCards.intro(flow.cards)
                == ProposalTexts.intro(comments: 2, allProposals: true))
        await f.end()
    }

    // A held commit that's gone sends its open cards out of date, but not one a kept applying
    // outbox holds, since its next Apply goes on with that outbox.
    @Test func aGoneCommitLeavesACardAKeptApplyHolds() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([
            ("PRRT_1", Sample.question(.change(held), minutes: 60)),
            ("PRRT_2", Sample.question(.change(held), minutes: 50)),
        ])
        let one = try ReviewData.node("PRRT_1")
        let outbox = Outbox(
            headSHA: held.base, mergeBase: held.base, startedAt: Rows.at(-5),
            seen: [one: Rows.at(-60)],
            posts: [try Posts.reply("PRRT_1", nil), try Posts.resolve("PRRT_1")],
            applying: true, stopped: true)
        await f.store.update { [pr = f.pr] state in state.prs[pr]?.outbox = outbox }
        let flow = f.flow()
        await flow.loadPatches()
        #expect(try f.question("PRRT_1")?.outOfDate == false)
        #expect(try f.question("PRRT_2")?.outOfDate == true)
        await f.end()
    }

    // The panel reads which threads the last poll shows resolved, and a card on one offers no Ask
    // for changes, so the click can't quietly do nothing.
    @Test func aResolvedThreadsCardOffersNoAskForChanges() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.reply("No."), minutes: 60))])
        let id = CardID.item(try ReviewData.node("PRRT_1"))
        let flow = f.flow()
        #expect(flow.card(id)?.actions == [.apply, .askForChanges, .handleMyself])
        f.resolved = [try ReviewData.node("PRRT_1")]
        #expect(flow.card(id)?.actions == [.apply, .handleMyself])
        flow.askForChanges(id)
        #expect(flow.asking.isEmpty)
        await f.end()
    }

    // A quiet card keeps its body, waits for nothing and offers Bring back and Clear. Brought back,
    // it has its own Apply again but stays out of Apply all, and Clear is I'll handle it.
    @Test func aQuietCardComesBackOrGoes() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.reply("No."), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("Yes."), minutes: 50)),
            ("PRRT_3", Sample.question(.reply("Maybe."), minutes: 40)),
        ])
        let pr = f.pr
        let one = try ReviewData.node("PRRT_1")
        await f.store.update { $0.prs[pr]?.questions[one]?.thread = .resolved }
        let flow = f.flow()
        #expect(flow.cards.count == 3 && flow.card(.item(one))?.actions == [.bringBack, .clear])
        #expect(
            ProposalCards.intro(flow.cards)
                == ProposalTexts.intro(comments: 2, allProposals: true))
        #expect(flow.applyAllCount == 2)
        // With a kept Apply only Clear is left, and nothing while that runs or a round sends it.
        let kept = Outbox(
            headSHA: try ReviewData.commit(), mergeBase: try ReviewData.commit(),
            startedAt: Rows.now, seen: [one: Rows.now],
            posts: [try Posts.reply("PRRT_1", "No."), try Posts.resolve("PRRT_1")],
            applying: true, stopped: true)
        await f.store.update { $0.prs[pr]?.outbox = kept }
        #expect(flow.card(.item(one))?.actions == [.clear])
        let round = ActiveRound(
            phase: .running, startedAt: Rows.now, at: Rows.now, headSHA: kept.headSHA,
            baseSHA: kept.headSHA, kind: .request, items: [:])
        await f.store.update { $0.prs[pr]?.round = round }
        #expect(flow.card(.item(one))?.actions == [])
        await f.store.update {
            $0.prs[pr]?.round = nil
            $0.prs[pr]?.outbox = nil
        }
        await flow.bringBack(.item(one))
        #expect(try f.question("PRRT_1")?.thread == .broughtBack)
        f.resolved = [one]
        #expect(flow.card(.item(one))?.actions == [.apply, .handleMyself])
        #expect(flow.card(.item(one))?.note == ProposalTexts.broughtBack)
        #expect(!flow.applyAllItems.contains(one))
        await f.store.update { $0.prs[pr]?.questions[one]?.thread = .resolved }
        await flow.handleMyself(.item(one))
        #expect(f.answers == [[one: .handleMyself]])
        await f.end()
    }

    // A question the user had answered shows again once its conversation is resolved, with their
    // words and only Clear, since no round will take the answer.
    @Test func anAnsweredQuestionThatWentQuietKeepsItsWords() async throws {
        let f = try await ProposalsFixture()
        var question = Sample.question(.reply("No."), minutes: 60)
        question.answer = "Make it shorter."
        try await f.ask([("PRRT_1", question)])
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let flow = f.flow()
        #expect(flow.cards.isEmpty)
        await f.store.update { $0.prs[pr]?.questions[item]?.thread = .resolved }
        let card = try #require(flow.card(.item(item)))
        #expect(card.note == ProposalTexts.askedBefore("Make it shorter."))
        #expect(card.actions == [.clear])
        await f.end()
    }

    // The user's own reply on GitHub shows on the card and leaves it out of Apply all.
    @Test func aCardYouAnsweredOnGitHubSaysSo() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.reply("No."), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("Yes."), minutes: 50)),
        ])
        let one = try ReviewData.node("PRRT_1")
        let flow = f.flow()
        #expect(flow.showsApplyAll)
        f.answered = [one]
        #expect(flow.card(.item(one))?.note == ProposalTexts.youReplied)
        #expect(flow.card(.item(one))?.actions.contains(.apply) == true)
        #expect(!flow.showsApplyAll && !flow.applyAllItems.contains(one))
        await f.end()
    }

    // A reason a card shows already, the workflow scope's, isn't shown again under the intro,
    // while any other reason of the PR is.
    @Test func theScopeReasonShowsOnlyOnItsCard() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([("PRRT_1", Sample.question(.change(held), minutes: 60))])
        f.lacksScope = true
        let pr = f.pr
        await f.store.update { $0.prs[pr]?.lastError = ProposalTexts.noWorkflowScope }
        let flow = f.flow()
        #expect(flow.card(.item(try ReviewData.node("PRRT_1")))?.phase == .noWorkflowScope)
        #expect(flow.lastError == nil)
        await f.store.update { $0.prs[pr]?.lastError = "The push stopped." }
        #expect(flow.lastError == "The push stopped.")
        await f.end()
    }

    // A workflow card whose held commit is gone goes out of date, and the scope reason it held
    // the row with goes too, since nothing is left for Apply to push.
    @Test func aWorkflowCardOutOfDateTakesTheScopeReasonWithIt() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([("PRRT_1", Sample.question(.change(held), minutes: 60))])
        let pr = f.pr
        await f.store.update { $0.prs[pr]?.lastError = ProposalTexts.noWorkflowScope }
        let flow = f.flow()
        await flow.loadPatches()
        #expect(try f.question("PRRT_1")?.outOfDate == true)
        #expect(f.store.state.prs[pr]?.lastError == nil)
        await f.end()
    }
}

extension ProposalsFlowTests {
    // An Apply that didn't go says why on the card, in the approved words for each reason, and
    // keeps its buttons, so the next click goes again. The rounds log these, not the flow.
    @Test func anApplyThatDidntGoSaysWhyAndKeepsItsButtons() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([("PRRT_1", Sample.question(.reply("No."), minutes: 60))])
        let item = try ReviewData.node("PRRT_1")
        let flow = f.flow()
        let reasons: [(NotNowReason, String)] = [
            (.roundRuns, "Bifrost is working on this PR, try again when it's done."),
            (.otherRuns, "Something else is running on this PR, try again when it's finished."),
            (
                .unsentWrites,
                "This PR has earlier changes that weren't sent, use Try again or Don't send the "
                    + "rest first."
            ),
            (.notReady, "Reviews hasn't checked GitHub yet, try again in a moment."),
            (.changed, "This proposal has changed, so it can't be applied."),
        ]
        for (reason, text) in reasons {
            f.ends = [item: .notNow(reason)]
            await flow.apply(.item(item))
            let card = try #require(flow.card(.item(item)))
            #expect(card.phase == .blocked(text))
            #expect(card.actions == [.apply, .askForChanges, .handleMyself])
        }
        #expect(f.applied.count == reasons.count && f.lines.isEmpty)
        f.ends = [item: .done(pushed: nil)]
        await flow.apply(.item(item))
        #expect(flow.card(.item(item))?.phase == .done(ProposalTexts.replied))
        await f.end()
    }

    // A card whose proposal left the store before Apply could go stays to say so, with no
    // buttons, out of the intro's count, and the Event log gets a line. That holds for a card
    // gone before the Apply starts, which never reaches the rounds, and for one that goes while
    // its Apply waits. A new question for the item brings its card back as usual.
    @Test func aCardWhoseProposalLeftTheStateSaysSo() async throws {
        let f = try await ProposalsFixture()
        try await f.ask([
            ("PRRT_1", Sample.question(.reply("No."), minutes: 60)),
            ("PRRT_2", Sample.question(.reply("Yes."), minutes: 50)),
            ("PRRT_3", Sample.question(.reply("Maybe."), minutes: 40)),
        ])
        let ids = try (1...3).map { try ReviewData.node("PRRT_\($0)") }
        let pr = f.pr
        let flow = f.flow()
        let shown = try #require(flow.card(.item(ids[0])))
        await f.store.update { $0.prs[pr]?.questions[ids[0]] = nil }
        await flow.apply(.item(ids[0]), shown: shown)
        #expect(f.applied.isEmpty)
        let gone = try #require(flow.card(.item(ids[0])))
        #expect(gone.phase == .gone && gone.actions.isEmpty)
        #expect(gone.phase.text == "This proposal has changed, so it can't be applied.")
        #expect(
            f.lines == [
                "Reviews: couldn't apply a proposal on Owner-A/Repo-A#7: the proposal is gone."
            ])
        // The rounds found it gone while its Apply waited.
        f.ends = [ids[1]: .notNow(.changed)]
        f.holdApply = true
        let task = Task { await flow.apply(.item(ids[1])) }
        try #require(await f.gate.waitUntilHolding(1))
        await f.store.update { $0.prs[pr]?.questions[ids[1]] = nil }
        f.gate.open()
        await task.value
        #expect(flow.cards.map(\.id) == ids.map(CardID.item))
        #expect(flow.cards.map(\.phase) == [.gone, .gone, .ready])
        #expect(
            ProposalCards.intro(flow.cards)
                == ProposalTexts.intro(comments: 1, allProposals: true))
        #expect(f.lines.count == 1 && flow.applyAllItems == [ids[2]])
        try await f.ask([("PRRT_1", Sample.question(.reply("No, it stays."), minutes: 30))])
        #expect(flow.card(.item(ids[0]))?.phase == .ready)
        await f.end()
    }

    // An out-of-date end is in the store already, since the Apply marks the question, so the card
    // offers Redo it from there rather than nothing.
    @Test func anOutOfDateApplyOffersRedoIt() async throws {
        let f = try await ProposalsFixture()
        let held = try Sample.held()
        try await f.ask([("PRRT_1", Sample.question(.change(held), minutes: 60))])
        f.patches[held.commit] = .text(ProposalsFixture.patch)
        let (pr, item) = (f.pr, try ReviewData.node("PRRT_1"))
        let flow = f.flow()
        await flow.loadPatches()
        f.ends = [item: .outOfDate]
        f.holdApply = true
        let task = Task { await flow.apply(.item(item)) }
        try #require(await f.gate.waitUntilHolding(1))
        await f.store.update { $0.prs[pr]?.questions[item]?.outOfDate = true }
        f.gate.open()
        await task.value
        let card = try #require(flow.card(.item(item)))
        #expect(card.phase == .outOfDate(ProposalTexts.outOfDate))
        #expect(card.actions == [.redo, .handleMyself])
        await f.end()
    }
}
