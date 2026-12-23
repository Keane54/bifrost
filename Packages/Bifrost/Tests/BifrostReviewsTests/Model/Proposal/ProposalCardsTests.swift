// The cards of the Proposals panel (docs/behaviour/reviews.md, "The Proposals panel"): what each
// kind of question shows, with the texts of the mockup, and when the intro and the footer say what.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the cards of the Proposals panel", .testTimeLimit)
struct ProposalCardsTests {
    static let workflow = ".github/workflows/_production.yml"
    static let ticket = TicketEdit(
        key: "PTF-0808", field: .criteria,
        change: "add \"except Dependabot PRs\" to the criterion",
        reply: "I've added that to PTF-0808.",
        texts: TicketTexts(
            current: "Given a PR from this repository",
            new: "Given a PR from this repository (except Dependabot PRs)"))
    static let choices = [
        Choice(label: "Add the cache to all six", suggested: true),
        Choice(label: "Reply that it's not worth it for now", suggested: false),
    ]
    static let mockupLine =
        "add \"except Dependabot PRs\" to the criterion, so QA doesn't expect one"
    static var board: BoardFacts { BoardFacts(name: "Board-A") { _ in true } }

    // A held change of one path, +5 −2, on the base.
    static func held(_ path: String = workflow, commit: String = ReviewData.oldHex) throws
        -> HeldChange
    {
        HeldChange(
            owner: try ReviewData.node("PRRT_1"), commit: try ReviewData.commit(commit),
            base: try ReviewData.commit(), message: "ci: read-only jobs", paths: [path],
            stat: DiffStat(files: 1, added: 5, removed: 2))
    }

    // A question of the ask on a thread, asked the given minutes ago.
    static func question(
        _ ask: Ask, line: String? = nil, minutes: Double, author: String = "user-b",
        place: String = "src/a.swift line 12", outOfDate: Bool = false
    ) -> Question {
        Question(
            text: "The reviewer wants it read-only.", ask: ask, line: line, place: place,
            author: author, body: "Make it read-only.",
            url: URL(string: "https://github.com/Owner-A/Repo-A/pull/7#discussion_r1"),
            kind: .thread, at: Rows.at(-minutes), seenUntil: Rows.at(-minutes - 10),
            outOfDate: outOfDate)
    }

    static func state(_ questions: [(id: String, question: Question)]) throws -> PRState {
        var state = PRState()
        for (id, question) in questions { state.questions[try ReviewData.node(id)] = question }
        return state
    }

    // A state with one question of the ask, PRRT_1, an hour old.
    static func one(_ ask: Ask) throws -> PRState {
        try state([("PRRT_1", question(ask, minutes: 60))])
    }

    static func cards(
        _ state: PRState, ci: OpenCIQuestion? = nil, board: BoardFacts = board,
        lacksWorkflowScope: Bool = false
    ) -> [ProposalCard] {
        ProposalCards.cards(state, ci: ci, board: board, lacksWorkflowScope: lacksWorkflowScope)
    }

    static func ci() throws -> OpenCIQuestion {
        OpenCIQuestion(
            question: CIQuestion(
                text: "CI still fails. What next?", head: try ReviewData.commit(), jobs: ["test"],
                at: Rows.at(-5), byClaude: false),
            failedJobs: ["test", "lint"])
    }

    // The three asks of the mockup: a workflow change, a ticket edit and a choice.
    @Test func theCardsFollowTheMockup() throws {
        let state = try Self.state([
            (
                "PRRT_1",
                Self.question(
                    .change(try Self.held()), line: "It's accurate, the plan job never writes.",
                    minutes: 60, author: Authors.copilotLogin,
                    place: ".github/workflows/_production.yml line 12")
            ),
            (
                "PRRT_2",
                Self.question(
                    .ticket(Self.ticket),
                    line: Self.mockupLine,
                    minutes: 50)
            ),
            (
                "PRRT_3",
                Self.question(
                    .choices(Self.choices),
                    line: "There's no clear right answer here, so pick one.", minutes: 40,
                    author: Authors.copilotLogin, place: "release.yml line 30")
            ),
        ])
        let cards = Self.cards(state)
        #expect(cards.map(\.tag.text) == ["Workflow change", "Ticket", "Your call"])
        #expect(
            cards.map(\.line) == [
                "Changes ready - 1 file, +5 \u{2212}2. It's accurate, the plan job never writes.",
                "The suggestion is to add \"except Dependabot PRs\" to the criterion, so QA "
                    + "doesn't expect one.",
                "There's no clear right answer here, so pick one.",
            ])
        #expect(
            cards.map(\.place) == [
                ".github/workflows/_production.yml line 12 · Copilot",
                "PTF-0808, acceptance criteria · user-b", "release.yml line 30 · Copilot",
            ])
        #expect(
            cards.map(\.after) == [
                "Apply pushes this change and resolves the thread.",
                "Apply updates PTF-0808 in Board-A, then replies and resolves the thread.",
                "Picking one gets the change made or the reply written, ready for you to check.",
            ])
        #expect(cards.map(\.fold) == ["The change", "The new acceptance criteria", nil])
        #expect(
            cards.map(\.commentFold) == [
                "Copilot's comment", "user-b's comment", "Copilot's comment",
            ])
        #expect(cards[0].actions == [.apply, .askForChanges, .handleMyself])
        #expect(cards[1].actions == [.apply, .askForChanges, .handleMyself])
        #expect(cards[2].actions == [.pick, .somethingElse, .handleMyself])
        #expect(
            cards.map(\.placeholder) == [
                "What should change?", "What should change?", "What would you like instead?",
            ])
        #expect(ProposalCards.intro(cards) == "3 comments need you.")
        #expect(ProposalCards.footerShows(cards))
        // One trailing full stop goes, so the line never ends in two.
        #expect(
            ProposalTexts.suggestion("drop the rule, it's gone.")
                == "The suggestion is to drop the rule, it's gone.")
    }

    // Every comment with a proposal ready to apply gives the "for each" intro. Per kind: a held
    // change, a ticket edit and a held reply are ready as they are (Ask.allReady), while choices
    // and a question aren't, and the singular reads "for it".
    @Test func theIntroSaysThereIsAProposalForEach() throws {
        let two = try Self.state([
            ("PRRT_1", Self.question(.change(try Self.held()), minutes: 60)),
            (
                "PRRT_2",
                Self.question(.change(try Self.held(commit: ReviewData.baseHex)), minutes: 50)
            ),
        ])
        #expect(
            ProposalCards.intro(Self.cards(two))
                == "2 comments need you, and there's a proposal for each.")
        let each = "1 comment needs you, and there's a proposal for it."
        let kinds: [(ask: Ask, intro: String)] = [
            (.change(try Self.held()), each), (.ticket(Self.ticket), each), (.reply("No."), each),
            (.choices(Self.choices), "1 comment needs you."),
            (.question(.offLimits), "1 comment needs you."),
        ]
        for kind in kinds {
            let cards = Self.cards(try Self.one(kind.ask))
            #expect(ProposalCards.intro(cards) == kind.intro, "\(kind.ask)")
        }
        // A card whose Apply went no longer needs you, and the CI card alone keeps the CI intro.
        var done = Self.cards(two)
        done[0].phase = .done(ProposalTexts.replied)
        #expect(ProposalCards.intro(done) == each)
        #expect(ProposalCards.intro(Self.cards(PRState(), ci: try Self.ci())) == nil)
    }

    // The footer only shows while every card is a proposal (Ask.isProposal): a question card or
    // the CI card hides it. The CI card comes first, with its own question and the failed jobs.
    @Test func aQuestionOrACICardHidesTheFooter() throws {
        let kinds: [(ask: Ask, footer: Bool)] = [
            (.change(try Self.held()), true), (.ticket(Self.ticket), true), (.reply("No."), true),
            (.choices(Self.choices), true), (.question(.offLimits), false),
            (.question(.unrelatedTicket), false), (.question(.asked), false),
        ]
        for kind in kinds {
            let cards = Self.cards(try Self.one(kind.ask))
            #expect(ProposalCards.footerShows(cards) == kind.footer, "\(kind.ask)")
        }
        let change = try Self.one(.change(try Self.held()))
        let cards = Self.cards(change, ci: try Self.ci())
        #expect(cards.map(\.id) == [.ci, .item(try ReviewData.node("PRRT_1"))])
        #expect(!ProposalCards.footerShows(cards))
        let ci = cards[0]
        #expect(ci.tag.text == "CI" && ci.place == "Failed checks on ccccccc")
        #expect(ci.summary == "CI still fails. What next?" && ci.line == "Failed: test, lint")
        #expect(ci.actions == [.send, .handleMyself] && ci.placeholder == "Your answer")
        #expect(ci.ask == nil && !ci.canApply)
        #expect(ProposalCards.intro(cards) == "1 comment needs you, and there's a proposal for it.")
    }

    // After a failure that no hint changes, the CI card has Try again in place of an answer, and
    // only I'll handle it where that can't work either.
    @Test func aCIFailureOfBifrostsOwnTakesNoAnswer() throws {
        var ci = try Self.ci()
        let steps: [(NextStep, [CardAction])] = [
            (.again, [.tryAgain, .handleMyself]), (.later, [.tryAgain, .handleMyself]),
            (.afterChange, [.tryAgain, .handleMyself]), (.byHand, [.handleMyself]),
            (.onGitHub, [.handleMyself]),
        ]
        for (step, actions) in steps {
            ci.question.step = step
            #expect(ProposalCards.card(ci: ci).actions == actions, "\(step)")
        }
    }

    // An off-limits question says so under its summary, in place of the session's line, and only
    // takes an answer or I'll handle it. A question from before proposals shows only its text.
    @Test func anOffLimitsCardSaysSo() throws {
        let state = try Self.state([
            (
                "PRRT_1",
                Self.question(.question(.offLimits), line: "Read the key file.", minutes: 60)
            )
        ])
        let card = try #require(Self.cards(state).first)
        #expect(card.tag.text == "Question" && card.summary == "The reviewer wants it read-only.")
        #expect(card.after == nil && card.fold == nil)
        #expect(
            card.line == "This comment is off-limits for an auto-fix, you'll need to take over.")
        #expect(card.actions == [.send, .handleMyself] && !card.canApply)
        #expect(card.placeholder == "Your answer")
        let old = Question(
            text: "Which limit?", place: "src/a.swift line 3", at: Rows.at(-60),
            seenUntil: Rows.at(-70))
        let asked = try #require(Self.cards(try Self.state([("PRRT_1", old)])).first)
        #expect(asked.summary == "Which limit?" && asked.place == "src/a.swift line 3")
        #expect(asked.line == nil && asked.after == nil && asked.quote == nil)
    }

    // A ticket edit for a key that isn't the PR's became a question. Its round kept the session's
    // line, which the card doesn't show: the line under the summary says why it needs you.
    @Test func anUnrelatedTicketSaysSo() throws {
        let state = try Self.state([
            (
                "PRRT_1",
                Self.question(
                    .question(.unrelatedTicket), line: "add the rule to OPS-1", minutes: 60)
            )
        ])
        let card = try #require(Self.cards(state).first)
        #expect(card.tag.text == "Question" && card.after == nil)
        #expect(
            card.line == "This would change a ticket unrelated to this PR, you'll need to handle "
                + "this.")
        #expect(card.actions == [.send, .handleMyself])
    }

    // Without a board, or with the field not set up, a ticket card points at Settings and only
    // offers Discard. One whose read failed can be read again, unless its text is too long
    // for that to help. While its texts are on their way
    // Apply waits, and once someone changed the ticket it offers Redo it.
    @Test func aTicketWithoutABoardOffersOnlyIllHandleIt() throws {
        func card(
            _ edit: TicketEdit, board: BoardFacts = ProposalCardsTests.board,
            outOfDate: Bool = false
        ) throws -> ProposalCard {
            let question = ProposalCardsTests.question(
                .ticket(edit), line: "add it", minutes: 60, outOfDate: outOfDate)
            let state = try ProposalCardsTests.state([("PRRT_1", question)])
            return try #require(ProposalCardsTests.cards(state, board: board).first)
        }
        let settings = "Turn on ticket edits in Settings to apply this from here."
        let boards = [BoardFacts.none, BoardFacts(name: "Board-A") { $0 != .criteria }]
        for board in boards {
            let off = try card(Self.ticket, board: board)
            #expect(off.phase == .blocked(settings) && off.phase.text == settings)
            #expect(off.actions == [.handleMyself] && !off.canApply && off.after == nil)
        }
        var failed = Self.ticket
        failed.texts = nil
        failed.prepareFailed = true
        let read = try card(failed)
        #expect(
            read.phase
                == .blocked(
                    "Bifrost couldn't read PTF-0808 from Board-A, check the Event log for "
                        + "details."))
        #expect(read.actions == [.redo, .handleMyself] && read.canReadAgain)
        failed.tooLong = true
        let long = try card(failed)
        #expect(
            long.phase
                == .blocked(
                    "That text in PTF-0808 is too long for Bifrost to edit, so you'll need to "
                        + "handle this one yourself."))
        #expect(long.actions == [.handleMyself])
        // While the board reads the field, the card says so where Apply's line would go.
        var waiting = Self.ticket
        waiting.texts = nil
        let loading = try card(waiting)
        #expect(loading.phase == .ready && loading.actions == [.askForChanges, .handleMyself])
        #expect(
            loading.after
                == "Reading PTF-0808 from Board-A, this can take a few minutes..."
                && loading.after == ProposalTexts.readingTicket(key: "PTF-0808", board: "Board-A"))
        let changed = try card(Self.ticket, outOfDate: true)
        #expect(changed.phase == .outOfDate("Someone changed PTF-0808 since this was written."))
        #expect(changed.actions == [.redo, .handleMyself] && !changed.canReadAgain)
        let reply = try #require(
            Self.cards(try Self.state([("PRRT_1", Self.question(.reply("No."), minutes: 60))]))
                .first)
        #expect(reply.tag.text == "Reply" && reply.fold == "The reply")
        #expect(reply.after == "Apply posts this reply and resolves the thread.")
    }

    // After a write Bifrost couldn't confirm, the card says so and what's left is the reply, which
    // needs no board. Once the conversation is resolved it doesn't claim the edit wasn't made.
    @Test func aDoubtfulTicketSaysToCheckIt() throws {
        let text =
            "PTF-0808 may have been edited, but Bifrost couldn't confirm the text. Check the "
            + "ticket, correct it if you need to, then choose Reply and resolve."
        var edit = Self.ticket
        edit.doubtful = true
        var question = Self.question(.ticket(edit), line: "add it", minutes: 60)
        for board in [Self.board, .none] {
            let card = try #require(
                Self.cards(try Self.state([("PRRT_1", question)]), board: board).first)
            #expect(card.phase == .blocked(text) && card.onlyReplies)
            #expect(card.actions == [.apply, .askForChanges, .handleMyself])
        }
        question.thread = .resolved
        let quiet = try #require(Self.cards(try Self.state([("PRRT_1", question)])).first)
        #expect(quiet.isQuiet && quiet.note == nil && quiet.phase == .blocked(text))
        let plain = Self.cards(try Self.one(.ticket(Self.ticket))).first
        #expect(plain?.onlyReplies == false)
    }

    // While the board can't read any ticket, a card with no texts yet says why in place of the
    // reading line, and its buttons stay as they were. A card that has its texts, or a reason of
    // its own, doesn't change. Once the board can read again, the card is back to reading.
    @Test func aTicketThatCantBeReadForNowSaysWhy() throws {
        func card(_ edit: TicketEdit, _ wait: TicketWait?, outOfDate: Bool = false) throws
            -> ProposalCard
        {
            let question = Self.question(
                .ticket(edit), line: "add it", minutes: 60, outOfDate: outOfDate)
            let board = BoardFacts(name: "Board-A", wait: wait) { _ in true }
            return try #require(
                Self.cards(try Self.state([("PRRT_1", question)]), board: board).first)
        }
        var unread = Self.ticket
        unread.texts = nil
        let old = try card(unread, .oldVersion)
        #expect(
            old.phase
                == .blocked(
                    "Update Claude Code to 2.1.299 or later. Bifrost then reads PTF-0808 by "
                        + "itself."))
        let unknown = try card(unread, .unknownVersion)
        #expect(
            unknown.phase
                == .blocked(
                    "Bifrost couldn't check your Claude Code version. It'll try again by itself."))
        for waiting in [old, unknown] {
            #expect(waiting.actions == [.askForChanges, .handleMyself])
        }
        let reading = try card(unread, nil)
        #expect(reading.phase == .ready && reading.actions == old.actions)
        #expect(reading.after == ProposalTexts.readingTicket(key: "PTF-0808", board: "Board-A"))
        var failed = unread
        failed.prepareFailed = true
        #expect(try card(Self.ticket, .oldVersion) == card(Self.ticket, nil))
        #expect(try card(failed, .oldVersion) == card(failed, nil))
        #expect(
            try card(unread, .oldVersion, outOfDate: true) == card(unread, nil, outOfDate: true))
    }

    // A held CI fix is a change card about the checks: its place is the failed checks of its
    // head, its line says why Bifrost held it, and what Apply does and why it went out of date say
    // so without a thread. Out of date, it only offers I'll handle it, since there's nothing left
    // for a round to redo, and a patch git can't hand over gives it the same text.
    @Test func aHeldCIFixHasItsOwnTexts() throws {
        let held = HeldChange(
            owner: CIHold.item, commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: the limit", paths: ["src/limit.ts"],
            stat: DiffStat(files: 1, added: 5, removed: 2))
        var question = CIHold.question(
            held, why: .notTestsOnly(first: "src/limit.ts", others: 2),
            summary: "The test expects the new limit.", at: Rows.at(-5))
        let card = ProposalCards.card(
            CIHold.item, question, board: Self.board, lacksWorkflowScope: false)
        #expect(card.tag == .code && card.isCI && card.author == nil && card.quote == nil)
        #expect(card.place == ProposalTexts.ciPlace(held.base))
        #expect(card.summary == "The test expects the new limit.")
        #expect(
            card.line
                == "Changes ready - 1 file, +5 \u{2212}2. Pending review - changes src/limit.ts "
                + "and 2 more files")
        #expect(card.after == "Apply pushes this fix.")
        #expect(card.actions == [.apply, .askForChanges, .handleMyself])
        #expect(card.fold == ProposalTexts.changeFold && card.phase == .ready)
        #expect(card.leftOut == nil && card.agentChecks?.text == "Unknown")
        #expect(
            ProposalCards.showing(card, patch: .missing, shows: true).phase
                == .outOfDate(ProposalTexts.ciOutOfDate))
        question.outOfDate = true
        let old = ProposalCards.card(
            CIHold.item, question, board: Self.board, lacksWorkflowScope: false)
        #expect(
            old.phase
                == .outOfDate(
                    "The checks have changed since this fix was made, so it might be outdated."))
        #expect(old.actions == [.handleMyself])
        let comment = ProposalCards.card(
            try ReviewData.node("PRRT_1"), question, board: Self.board, lacksWorkflowScope: false)
        #expect(comment.after == ProposalTexts.afterChange && !comment.isCI)
        #expect(comment.phase == .outOfDate(ProposalTexts.outOfDate))
    }

    private static func heldFix(_ why: CIHoldReason = .changesBehaviour) throws -> Question {
        let held = HeldChange(
            owner: CIHold.item, commit: try ReviewData.commit(ReviewData.oldHex),
            base: try ReviewData.commit(), message: "fix: the limit", paths: ["src/limit.ts"],
            stat: DiffStat(files: 1, added: 5, removed: 2))
        return CIHold.question(held, why: why, summary: "A test.", at: Rows.at(-5))
    }

    // The label says what the agent reported, and that's all it does: the card offers the same
    // actions, and Apply all takes the same cards, whatever the report is.
    @Test func theAgentsChecksAreALabelOnly() throws {
        let labels: [(ChecksState?, String, RowTone)] = [
            (.passed, "Passed", .green), (.failed, "Failed", .red),
            (.blocked, "Incomplete", .amber), (ChecksState.none, "Not run", .amber),
            (nil, "Unknown", .dim),
        ]
        var question = try Self.heldFix()
        func card() -> ProposalCard {
            ProposalCards.card(CIHold.item, question, board: Self.board, lacksWorkflowScope: false)
        }
        var plain = card()
        plain.agentChecks = nil
        for (checks, text, tone) in labels {
            question.checks = checks
            var dropped = DroppedFields()
            #expect(Question(stored: question.stored, dropped: &dropped) == question)
            var shown = card()
            #expect(shown.agentChecks?.text == text && shown.agentChecks?.tone == tone)
            #expect(shown.agentChecks?.tip?.isEmpty == false)
            shown.agentChecks = nil
            #expect(shown == plain)
            var state = PRState()
            state.questions[CIHold.item] = question
            #expect(ProposalRules.applicable(state) { _ in true }.count == 1)
        }
        question.ask = .reply("It's needed.")
        #expect(card().agentChecks == nil)
    }

    // Development builds of 2.0 kept what they had read from the session's record. That form reads
    // as unknown, and as nothing lost.
    @Test func theOldFormOfTheChecksIsUnknown() throws {
        var dropped = DroppedFields()
        let question = try Self.heldFix()
        var fields = try #require(question.stored.object)
        fields["checks"] = ["state": "passed", "names": ["npm test"], "together": true]
        #expect(Question(stored: .object(fields), dropped: &dropped) == question)
        #expect(dropped.sorted.isEmpty)
    }

    // The card says why Apply all leaves it out. The line says what it may hold when that's why it
    // waits, so the note doesn't say it again.
    @Test func aCardSaysWhyItIsLeftOut() throws {
        func leftOut(_ why: CIHoldReason) throws -> String? {
            var question = try Self.heldFix(why)
            question.mayHold = .token
            return ProposalCards.card(
                CIHold.item, question, board: Self.board, lacksWorkflowScope: false
            ).leftOut
        }
        #expect(try leftOut(.mayHold(.token)) == "Apply all leaves it out.")
        #expect(
            try leftOut(.changesBehaviour)
                == "Check this before it's posted, as it may contain a token. Apply all leaves it "
                + "out.")
    }

    // The intro counts a held CI fix the way Apply all does, as one more card that needs the
    // user, and names comments and CI fixes apart once both are there, with the plurals right.
    // With only CI cards the panel keeps the CI intro.
    @Test func theIntroCountsAHeldCIFixLikeApplyAll() throws {
        let held = HeldChange(
            owner: CIHold.item, commit: try ReviewData.commit(ReviewData.baseHex),
            base: try ReviewData.commit(), message: "fix: the limit", paths: ["src/limit.ts"],
            stat: DiffStat(files: 1, added: 1, removed: 1))
        var state = try Self.one(.change(try Self.held()))
        state.questions[CIHold.item] = CIHold.question(
            held, why: .changesBehaviour, summary: "The test expects 20.", at: Rows.at(-5))
        let cards = Self.cards(state, ci: try Self.ci())
        #expect(cards.count == 3)
        #expect(ProposalCards.intro(cards) == "1 comment and 1 CI fix need you.")
        #expect(
            ProposalTexts.intro(comments: 2, ciFixes: 1) == "2 comments and 1 CI fix need you.")
        #expect(
            ProposalTexts.intro(comments: 1, ciFixes: 2) == "1 comment and 2 CI fixes need you.")
        var alone = PRState()
        alone.questions[CIHold.item] = state.questions[CIHold.item]
        #expect(ProposalCards.intro(Self.cards(alone, ci: try Self.ci())) == nil)
    }

    // The line of a held CI fix for each reason, with a path cut to its end.
    @Test func theLineSaysWhyACIFixWaits() throws {
        #expect(
            ProposalTexts.ciHeld(.notTestsOnly(first: "package.json", others: 0))
                == "Pending review - changes package.json")
        #expect(
            ProposalTexts.ciHeld(.notTestsOnly(first: "src/a.ts", others: 1))
                == "Pending review - changes src/a.ts and 1 more file")
        #expect(
            ProposalTexts.ciHeld(.changesBehaviour)
                == "Pending review - marked as a behaviour change")
        #expect(
            ProposalTexts.ciHeld(.changesBehaviour, and: .running)
                == "Pending review - marked as a behaviour change, and CI is running again")
        #expect(
            ProposalTexts.ciHeld(.unchecked)
                == "Pending review - Bifrost couldn't read the whole change")
        #expect(
            ProposalTexts.ciHeld(.weakensTests("tests/a.test.ts"))
                == "Pending review - removes or skips tests in tests/a.test.ts")
        let long = String(repeating: "x", count: 150) + "/a.test.ts"
        #expect(
            ProposalTexts.ciHeld(.weakensTests("tests/\n" + long))
                == "Pending review - removes or skips tests in \u{2026}"
                + String(long.suffix(ProposalTexts.ciPathLength)))
        let commit = try ReviewData.commit()
        #expect(ProposalTexts.pushedFix(commit) == "Pushed \(commit.short).")
    }

    // No text of a card, in any kind or state, names the provider, apart from the lines of a
    // ticket that waits for a version of Claude Code (ProposalTexts.waiting), which have to say
    // what to update.
    @Test func theCardsNameNoProvider() throws {
        var failed = Self.ticket
        failed.texts = nil
        failed.prepareFailed = true
        let asks: [Ask] = [
            .change(try Self.held()), .change(try Self.held("src/a.swift")),
            .ticket(Self.ticket), .ticket(failed), .reply("No."), .choices(Self.choices),
            .question(.offLimits), .question(.unrelatedTicket), .question(.asked),
        ]
        var texts: [String] = []
        for ask in asks {
            for outOfDate in [false, true] {
                for board in [Self.board, BoardFacts.none] {
                    for lacks in [false, true] {
                        let question = Self.question(
                            ask, line: "keep it", minutes: 60, outOfDate: outOfDate)
                        let cards = Self.cards(
                            try Self.state([("PRRT_1", question)]), ci: try Self.ci(),
                            board: board, lacksWorkflowScope: lacks)
                        for card in cards {
                            texts += [card.tag.text, card.place, card.summary, card.placeholder]
                            texts += [
                                card.line, card.after, card.fold, card.commentFold,
                                card.phase.text,
                            ].compactMap(\.self)
                            for patch in [PatchRead.overflow, .missing, .text("x")] {
                                texts += [
                                    ProposalCards.showing(card, patch: patch, shows: false)
                                        .phase.text
                                ].compactMap(\.self)
                            }
                        }
                        texts += [ProposalCards.intro(cards)].compactMap(\.self)
                    }
                }
            }
        }
        let phases: [CardPhase] = [.applying, .reworking, .working, .noWorkflowScope]
        texts += phases.compactMap(\.text)
        texts += [
            ProposalTexts.title, ProposalTexts.footer, ProposalTexts.close,
            ProposalTexts.applyAll(3), ProposalTexts.suggested, ProposalTexts.viewOnGitHub,
            ProposalTexts.applyAndResolve, ProposalTexts.askForChanges, ProposalTexts.handleIt,
            ProposalTexts.somethingElse, ProposalTexts.send, ProposalTexts.cancel,
            ProposalTexts.redoIt, ProposalTexts.pushed(try ReviewData.commit()),
            ProposalTexts.updated("PTF-0808"), ProposalTexts.replied,
            ProposalTexts.readingTicket(key: "PTF-0808", board: "Board-A"),
            ProposalTexts.couldntUpdate("PTF-0808"),
            ProposalTexts.heldNotKept(ProposalTexts.eventLogDetails),
            ProposalTexts.showChange(DiffStat(files: 7, added: 56, removed: 56)),
            ProposalTexts.showFile, ProposalTexts.showFullLine, ProposalTexts.afterCIFix,
            ProposalTexts.applyAndPush, ProposalTexts.intro(comments: 2, ciFixes: 2),
            ProposalTexts.ciOutOfDate, ProposalTexts.pushedFix(try ReviewData.commit()),
            ProposalTexts.unusedFixIntro, ProposalTexts.replacingUnused(nil),
        ]
        let reasons: [CIHoldReason] = [
            .notTestsOnly(first: "src/a.ts", others: 0), .notTestsOnly(first: "a", others: 1),
            .notTestsOnly(first: "a", others: 3), .changesBehaviour, .unchecked,
            .weakensTests("tests/a.test.ts"), .ranAgain, .otherFailure, .running, .cantTell,
            .maybePushed, .notOnBranch,
        ]
        texts += reasons.map { ProposalTexts.ciHeld($0) }
        for text in texts {
            #expect(!text.localizedCaseInsensitiveContains("claude"), "\(text)")
        }
    }

    // Only a patch that can't show turns Apply off: one the card would show as something other
    // than the file, one git can't hand over at all and one that's gone. A patch whose diff shows
    // applies, whatever its size (ProposalsFlowTests.aLargeDiffStillApplies reads a large one),
    // and the card offers to show a large one with its counts.
    @Test func onlyAPatchThatCantShowTurnsApplyOff() throws {
        let card = try #require(Self.cards(try Self.one(.change(try Self.held()))).first)
        let shown = ProposalCards.showing(card, patch: .text("x"), shows: true)
        #expect(shown.phase == .ready && shown.canApply)
        #expect(shown.actions == [.apply, .askForChanges, .handleMyself])
        let lossy = ProposalCards.showing(card, patch: .text("x\u{FFFD}\n"), shows: false)
        #expect(
            lossy.phase
                == .blocked(
                    "Bifrost can't show you one of the files in this fix, so 'Apply' is disabled. "
                        + "Revise it, or handle the comment yourself."))
        let overflow = ProposalCards.showing(card, patch: .overflow, shows: false)
        #expect(
            overflow.phase
                == .blocked(
                    "This change is too large for Bifrost to read, so it can't be applied from "
                        + "here."))
        #expect(!lossy.canApply && !overflow.canApply)
        let gone = ProposalCards.showing(card, patch: .missing, shows: false)
        #expect(gone.phase == .outOfDate(ProposalTexts.outOfDate) && !gone.canApply)
        #expect(!ProposalCards.showing(card, patch: nil, shows: false).canApply)
        #expect(
            ProposalTexts.showChange(DiffStat(files: 7, added: 56, removed: 56))
                == "Show the change (7 files, +56 \u{2212}56)")
        #expect(
            ProposalTexts.showChange(DiffStat(files: 1, added: 5, removed: 0))
                == "Show the change (1 file, +5 \u{2212}0)")
        #expect(ProposalTexts.showFullLine == "Show the full line")
    }

    // A held change a round couldn't keep: the row's reason, with the rule the commit broke or a
    // pointer to the Event log.
    @Test func aChangeBifrostCouldntHoldSaysSo() throws {
        let start =
            "Bifrost was unable to save a fix for one of the comments, so you'll need to handle "
            + "that comment yourself or try again: "
        #expect(
            ProposalTexts.heldNotKept(CommitFileRefusal.gitFolder.message)
                == start + "Bifrost won't commit a file in a .git folder.")
        #expect(
            ProposalTexts.heldNotKept(ProposalTexts.eventLogDetails)
                == start + "The Event log has the details.")
    }
}

extension ProposalCardsTests {
    // A busy card shows no buttons. A card the rounds can't take an answer for keeps only Apply,
    // which goes on with a kept Apply, so a choice or an out of date card shows none.
    @Test func aBusyCardShowsNoButtonsAndAHeldOneOnlyApply() throws {
        let id = try ReviewData.node("PRRT_1")
        func card(_ question: Question) -> ProposalCard {
            ProposalCards.card(id, question, board: Self.board, lacksWorkflowScope: false)
        }
        var reply = card(Self.question(.reply("No."), minutes: 60))
        #expect(reply.actions == [.apply, .askForChanges, .handleMyself])
        reply.takesAnswer = false
        #expect(reply.actions == [.apply])
        reply.busy = true
        #expect(reply.actions.isEmpty)
        var choice = card(Self.question(.choices(Self.choices), minutes: 60))
        choice.takesAnswer = false
        #expect(choice.actions.isEmpty)
        var late = card(Self.question(.reply("No."), minutes: 60, outOfDate: true))
        #expect(late.actions == [.redo, .handleMyself])
        late.takesAnswer = false
        #expect(late.actions.isEmpty)
    }

    // An unused CI fix needs nothing from the user, so the intro leaves it out beside a comment.
    @Test func theIntroLeavesAnUnusedFixOut() throws {
        func card(_ id: NodeID, _ question: Question) -> ProposalCard {
            ProposalCards.card(id, question, board: Self.board, lacksWorkflowScope: false)
        }
        let comment = card(
            try ReviewData.node("PRRT_1"), Self.question(.reply("No."), minutes: 60))
        let held = CIHold.unused(try Self.held(), summary: "The test expects 20.", at: Date())
        let unused = card(CIHold.item, held)
        #expect(unused.isUnusedFix && !comment.isUnusedFix)
        #expect(
            ProposalCards.intro([unused, comment])
                == "1 comment needs you, and there's a proposal for it.")
    }

    // A card whose thread the last poll shows resolved isn't work for any round, so it takes
    // nothing that goes back to one: no Ask for changes, Redo it, pick or answer. Apply stays
    // where it's on, and I'll handle it clears the card.
    @Test func aResolvedCardOffersNoAskForChanges() throws {
        let id = try ReviewData.node("PRRT_1")
        func card(_ question: Question) -> ProposalCard {
            var card = ProposalCards.card(
                id, question, board: Self.board, lacksWorkflowScope: false)
            card.resolved = true
            return card
        }
        #expect(card(Self.question(.reply("No."), minutes: 60)).actions == [.apply, .handleMyself])
        let late = Self.question(.change(try Self.held()), minutes: 60, outOfDate: true)
        #expect(card(late).actions == [.handleMyself])
        let ticket = Self.question(.ticket(Self.ticket), minutes: 60, outOfDate: true)
        #expect(card(ticket).actions == [.handleMyself])
        #expect(card(Self.question(.choices(Self.choices), minutes: 60)).actions == [.handleMyself])
        let question = Self.question(.question(.offLimits), minutes: 60)
        #expect(card(question).actions == [.handleMyself])
    }
}
