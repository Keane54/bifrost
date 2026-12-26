// The texts of the ticket proposals (docs/behaviour/reviews.md, "Ticket edits"): after a round
// and after each poll, the rounds ask the board for each proposal's field as it is now and after
// the change. Here the real rounds run on a Reviews store in a temporary folder with the
// FakeTicketBoard, and the queue holds each job, so no session, git or GitHub call runs. Only the
// last test runs a whole round, in the world of RequestWorld.swift.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
private final class PrepFixture {
    let repos: RepoFixture
    let deps = FakeActionDeps()
    let store: ReviewsStore
    let rounds: ReviewRounds
    let board = FakeTicketBoard()
    let gate = TestGate()
    let pr: PRKey

    init() async throws {
        repos = try RepoFixture()
        store = try await ReviewsStore.open(
            layout: repos.layout, log: Recorder<StoreEvent>(), steps: .unflushed)
        let home = URL(filePath: repos.root, directoryHint: .isDirectory)
        let setup = RepoSetup(
            repos: repos.store, store: store, ptys: nil, home: home, notify: { _ in },
            now: { Rows.now })
        let sessions = PRSessions(
            store: store, registry: deps.registry, actions: deps.makeActions(),
            claude: deps.claudeRunner(), clock: deps.clock, now: { Rows.now }, testPrefix: true)
        rounds = ReviewRounds(
            store: store, github: GitHubClient(access: FakeGitHub()), repos: repos.store,
            setup: setup, sessions: sessions,
            skills: URL(filePath: repos.root + "/skills", directoryHint: .isDirectory),
            userHome: home, config: ReviewsConfig(), now: { Rows.now })
        // Each round waits in the queue.
        rounds.queue.isReady = { _ in false }
        rounds.board = board
        board.texts["PTF-0808"] = TicketPrepTests.texts
        pr = try Rows.key("Owner-A/Repo-A#7")
    }

    // A ticket question for each item on PR 7, asked the given minutes ago.
    func ask(_ items: [(id: String, edit: TicketEdit, minutes: Double)]) async throws {
        let questions = try items.map { item in
            (
                try Rows.node(item.id),
                Question(
                    text: "Leave Dependabot PRs out?", ask: .ticket(item.edit),
                    line: "drop the rule for Dependabot PRs", place: "user-b",
                    at: Rows.at(-item.minutes), seenUntil: Rows.at(-item.minutes - 10))
            )
        }
        let pr = pr
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            for (id, question) in questions { prState.questions[id] = question }
            state.prs[pr] = prState
        }
    }

    // The ticket edit of the item's question, or nil when it holds another kind or none.
    func edit(_ id: String) throws -> TicketEdit? {
        guard case .ticket(let edit)? = store.state.prs[pr]?.questions[try Rows.node(id)]?.ask
        else { return nil }
        return edit
    }

    // Read the PR's ticket texts and wait for the end of the read.
    func prepare() async {
        rounds.prepareTickets(pr)
        await ended(rounds.ticketPreps[pr])
    }

    func end() async {
        gate.openAll()
        rounds.stop()
        await rounds.waitForEnd()
        await ended(store.close())
        repos.folder.remove()
    }
}

@MainActor
@Suite("the texts of the ticket proposals", .testTimeLimit)
struct TicketPrepTests {
    static let change = "Leave Dependabot PRs out of the rule."
    static let texts = TicketTexts(
        current: "Given a PR …", new: "Given a PR (except Dependabot PRs) …")

    static func edit(_ key: String = "PTF-0808", field: TicketField = .criteria) -> TicketEdit {
        TicketEdit(key: key, field: field, change: change, reply: "I've updated the ticket.")
    }

    // A poll reads the texts that are still missing, and a question that has them, or whose
    // read failed, isn't read again.
    @Test func aPollReadsTheTextsThatAreStillMissing() async throws {
        let f = try await PrepFixture()
        var done = Self.edit("OPS-1")
        done.texts = Self.texts
        var failed = Self.edit("OPS-2")
        failed.prepareFailed = true
        try await f.ask([
            ("PRRT_1", Self.edit(), 30), ("PRRT_2", done, 20), ("PRRT_3", failed, 10),
        ])
        f.rounds.afterPoll(Rows.answer(mine: [try Rows.pull("Owner-A/Repo-A#7")]))
        await ended(f.rounds.ticketPreps[f.pr])
        var ready = Self.edit()
        ready.texts = Self.texts
        try expectEqual(f.edit("PRRT_1"), ready)
        #expect(try f.edit("PRRT_2") == done && f.edit("PRRT_3") == failed)
        expectEqual(
            f.board.calls, [.prepare(key: "PTF-0808", field: .criteria, change: Self.change)])
        await f.end()
    }

    // The new text loses the AI credit the job added, while a line the field already held stays
    // (docs/behaviour/reviews.md, "AI credit").
    @Test func theNewTextLosesTheCreditTheJobAdded() async throws {
        let f = try await PrepFixture()
        let generated = "\n\n\u{1F916} Generated with Claude Code"
        let current = "Given a PR …" + generated
        let new = "Given a PR (except Dependabot PRs) …" + generated
        f.board.texts["PTF-0808"] = TicketTexts(
            current: current, new: new + "\nCo-authored-by: Claude <noreply@anthropic.com>")
        try await f.ask([("PRRT_1", Self.edit(), 30)])
        await f.prepare()
        try expectEqual(f.edit("PRRT_1")?.texts, TicketTexts(current: current, new: new))
        await f.end()
    }

    // A field the board can't edit is never read, so its card points at Settings instead, and
    // nor is anything without a board.
    @Test func aFieldThatIsntSetUpIsNeverPrepared() async throws {
        let f = try await PrepFixture()
        f.board.fields = [.criteria]
        try await f.ask([("PRRT_1", Self.edit(field: .description), 30)])
        await f.prepare()
        f.board.fields = [.description]
        f.board.name = nil
        await f.prepare()
        f.board.name = "board"
        f.rounds.board = nil
        await f.prepare()
        #expect(f.board.calls.isEmpty)
        try expectEqual(f.edit("PRRT_1"), Self.edit(field: .description))
        await f.end()
    }

    // A read that fails marks the edit, so it's never read again by itself, and the board wrote
    // why to the Event log.
    @Test func aFailedPrepareMarksTheEdit() async throws {
        let f = try await PrepFixture()
        f.board.texts = [:]
        try await f.ask([("PRRT_1", Self.edit(), 30)])
        await f.prepare()
        var failed = Self.edit()
        failed.prepareFailed = true
        try expectEqual(f.edit("PRRT_1"), failed)
        await f.prepare()
        expectEqual(f.board.calls.count, 1)
        await f.end()
    }

    // A board that can't run its jobs for now says nothing about the ticket: the edits stay as they
    // are, the read ends at the first one, and each poll tries again until the board can.
    @Test func aBoardThatCantReadForNowLeavesTheEditWaiting() async throws {
        let f = try await PrepFixture()
        f.board.wait = .oldVersion
        f.board.texts["OPS-1"] = Self.texts
        try await f.ask([("PRRT_1", Self.edit(), 30), ("PRRT_2", Self.edit("OPS-1"), 20)])
        let poll = Rows.answer(mine: [try Rows.pull("Owner-A/Repo-A#7")])
        for reads in 1...2 {
            f.rounds.afterPoll(poll)
            await ended(f.rounds.ticketPreps[f.pr])
            expectEqual(f.board.calls.count, reads)
            #expect(try f.edit("PRRT_1") == Self.edit() && f.edit("PRRT_2") == Self.edit("OPS-1"))
        }
        f.board.wait = nil
        f.rounds.afterPoll(poll)
        await ended(f.rounds.ticketPreps[f.pr])
        #expect(try f.edit("PRRT_1")?.texts == Self.texts && f.edit("PRRT_2")?.texts == Self.texts)
        await f.end()
    }

    // A round can change a question while its job runs. The answer of the job then doesn't fit,
    // so the question keeps its new form. A second call while the read runs starts nothing beside
    // it, and the read makes one more pass at its end, which takes the new change.
    @Test func aQuestionThatChangedMeanwhileKeepsItsNewForm() async throws {
        let f = try await PrepFixture()
        f.board.gate = f.gate
        try await f.ask([("PRRT_1", Self.edit(), 30), ("PRRT_2", Self.edit("OPS-1"), 20)])
        f.rounds.prepareTickets(f.pr)
        let task = try #require(f.rounds.ticketPreps[f.pr])
        try #require(await f.gate.waitUntilHolding(1))
        f.rounds.prepareTickets(f.pr)
        #expect(f.rounds.ticketPreps[f.pr] == task && f.board.calls.count == 1)
        var changed = Self.edit()
        changed.change = "Leave bots out of the rule."
        try await f.ask([("PRRT_1", changed, 30)])
        // The second question becomes another kind while the first job runs, so it isn't read.
        let other = try Rows.node("PRRT_2")
        await f.store.update { [pr = f.pr] state in
            state.prs[pr]?.questions[other]?.ask = .question(.offLimits)
        }
        f.gate.open()
        try #require(await f.gate.waitUntilHolding(1))
        try expectEqual(f.edit("PRRT_1"), changed)
        expectEqual(f.rounds.ticketPreps[f.pr], task)
        f.gate.open()
        await ended(task)
        try expectEqual(f.edit("PRRT_1")?.texts, Self.texts)
        expectEqual(
            f.board.calls,
            [
                .prepare(key: "PTF-0808", field: .criteria, change: Self.change),
                .prepare(key: "PTF-0808", field: .criteria, change: changed.change),
            ])
        await f.end()
    }

    // A round that ends while the PR's read runs asks for its new proposals then, so the read
    // takes them in one more pass at its end instead of leaving them for the next poll. A read
    // that nothing asked for again doesn't make another pass.
    @Test func aCallDuringAReadReadsAgainAtItsEnd() async throws {
        let f = try await PrepFixture()
        f.board.gate = f.gate
        f.board.texts["OPS-1"] = Self.texts
        try await f.ask([("PRRT_1", Self.edit(), 30)])
        f.rounds.prepareTickets(f.pr)
        let task = try #require(f.rounds.ticketPreps[f.pr])
        try #require(await f.gate.waitUntilHolding(1))
        try await f.ask([("PRRT_2", Self.edit("OPS-1"), 5)])
        f.rounds.prepareTickets(f.pr)
        f.gate.open()
        try #require(await f.gate.waitUntilHolding(1))
        #expect(f.rounds.ticketPreps[f.pr] == task && f.board.mostAtOnce == 1)
        f.gate.open()
        await ended(task)
        #expect(try f.edit("PRRT_1")?.texts == Self.texts && f.edit("PRRT_2")?.texts == Self.texts)
        #expect(f.board.calls.count == 2 && f.rounds.ticketPreps.isEmpty)
        #expect(f.rounds.ticketPrepsAgain.isEmpty)
        await f.end()
    }

    // The board reads the settings when a job's turn comes, so a field the user switched off
    // while the job waited gives no texts. That isn't a failed read: the edit stays unmarked, so
    // its card points at Settings, and a read once the field is back takes it.
    @Test func aFieldSwitchedOffDuringItsReadIsntMarked() async throws {
        let f = try await PrepFixture()
        f.board.gate = f.gate
        try await f.ask([("PRRT_1", Self.edit(), 30)])
        f.rounds.prepareTickets(f.pr)
        try #require(await f.gate.waitUntilHolding(1))
        f.board.fields = []
        f.board.texts = [:]
        f.gate.open()
        await ended(f.rounds.ticketPreps[f.pr])
        try expectEqual(f.edit("PRRT_1"), Self.edit())
        f.board.fields = [.criteria]
        f.board.texts["PTF-0808"] = Self.texts
        f.gate.openAll()
        await f.prepare()
        try expectEqual(f.edit("PRRT_1")?.texts, Self.texts)
        await f.end()
    }

    // One read of a PR takes at most five proposals, oldest first, and runs their jobs one after
    // another, never side by side. The rest wait for the next read.
    @Test func atMostFivePerRound() async throws {
        let f = try await PrepFixture()
        f.board.gate = f.gate
        let keys = (1...7).map { "PTF-\($0)" }
        for key in keys { f.board.texts[key] = Self.texts }
        // PTF-1 is the oldest.
        try await f.ask(
            keys.enumerated().map { index, key in
                ("PRRT_\(index + 1)", Self.edit(key), Double(70 - index))
            })
        f.rounds.prepareTickets(f.pr)
        for _ in 1...5 {
            try #require(await f.gate.waitUntilHolding(1))
            expectEqual(f.board.running, 1)
            f.gate.open()
        }
        await ended(f.rounds.ticketPreps[f.pr])
        let asked = f.board.calls.map { call -> String in
            if case .prepare(let key, _, _) = call { key } else { "" }
        }
        expectEqual(asked, Array(keys.prefix(5)))
        expectEqual(f.board.mostAtOnce, 1)
        #expect(try f.edit("PRRT_6")?.texts == nil && f.edit("PRRT_7")?.texts == nil)
        f.gate.openAll()
        await f.prepare()
        expectEqual(f.board.calls.count, 7)
        try expectEqual(f.edit("PRRT_7")?.texts, Self.texts)
        await f.end()
    }

    // A stop (Watch GitHub off or the quit) cancels the read: what the job gave isn't saved and
    // the edit isn't marked, so the next start reads it again.
    @Test func aStopSavesNothing() async throws {
        let f = try await PrepFixture()
        f.board.gate = f.gate
        try await f.ask([("PRRT_1", Self.edit(), 30)])
        f.rounds.prepareTickets(f.pr)
        try #require(await f.gate.waitUntilHolding(1))
        f.rounds.stop()
        f.gate.open()
        await f.rounds.waitForEnd()
        #expect(f.rounds.ticketPreps.isEmpty)
        try expectEqual(f.edit("PRRT_1"), Self.edit())
        // After a stop nothing starts.
        f.rounds.prepareTickets(f.pr)
        #expect(f.rounds.ticketPreps.isEmpty)
        await f.end()
    }

    // A failed read goes again once for each click of Try again, and never by itself, whether that
    // one fails too or not. The card gets its texts once the board answers.
    @Test func aFailedReadCanBeTriedAgain() async throws {
        let f = try await PrepFixture()
        f.board.texts = [:]
        try await f.ask([("PRRT_1", Self.edit(), 30)])
        let item = try Rows.node("PRRT_1")
        let poll = Rows.answer(mine: [try Rows.pull("Owner-A/Repo-A#7")])
        await f.prepare()
        for reads in 1...2 {
            try expectEqual(f.edit("PRRT_1")?.prepareFailed, true)
            f.rounds.afterPoll(poll)
            await ended(f.rounds.ticketPreps[f.pr])
            expectEqual(f.board.calls.count, reads)
            if reads == 2 { f.board.texts["PTF-0808"] = Self.texts }
            #expect(await f.rounds.redoTicket(f.pr, item: item))
            await ended(f.rounds.ticketPreps[f.pr])
            expectEqual(f.board.calls.count, reads + 1)
        }
        var ready = Self.edit()
        ready.texts = Self.texts
        try expectEqual(f.edit("PRRT_1"), ready)
        await expectEqual(f.rounds.redoTicket(f.pr, item: item), false)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.waiting.isEmpty)
        await f.end()
    }

    // A text that's too long to edit would be as long the next time, so there's no second read.
    @Test func aTextThatsTooLongIsntReadAgain() async throws {
        let f = try await PrepFixture()
        f.board.tooLong = ["PTF-0808"]
        try await f.ask([("PRRT_1", Self.edit(), 30)])
        await f.prepare()
        let edit = try #require(try f.edit("PRRT_1"))
        #expect(edit.prepareFailed && edit.tooLong && edit.texts == nil)
        await expectEqual(f.rounds.redoTicket(f.pr, item: try Rows.node("PRRT_1")), false)
        await f.prepare()
        expectEqual(f.board.calls.count, 1)
        await f.end()
    }

    // Redo on a ticket edit that went out of date reads the ticket again, with no round: the
    // edit drops the texts it showed, a failed read and the out-of-date mark straight away, and
    // the board's read gives it the new texts. A ticket edit that isn't out of date, and another
    // kind of proposal, aren't redone this way.
    @Test func redoItOnATicketReadsItAgainWithNoRound() async throws {
        let f = try await PrepFixture()
        f.board.gate = f.gate
        var stale = Self.edit()
        stale.texts = TicketTexts(current: "Given a PR", new: "Given a PR (except bots)")
        try await f.ask([("PRRT_1", stale, 30)])
        let (pr, item, other) = (f.pr, try Rows.node("PRRT_1"), try Rows.node("PRRT_2"))
        await expectEqual(f.rounds.redoTicket(pr, item: item), false)
        await f.store.update { state in
            state.prs[pr]?.questions[item]?.outOfDate = true
            stale.prepareFailed = true
            state.prs[pr]?.questions[item]?.ask = .ticket(stale)
            state.prs[pr]?.questions[other] = Question(
                text: "Say no?", ask: .reply("No."), place: "user-b", at: Rows.at(-20),
                seenUntil: Rows.at(-30), outOfDate: true)
        }
        await expectEqual(f.rounds.redoTicket(pr, item: other), false)
        #expect(f.board.calls.isEmpty)
        #expect(await f.rounds.redoTicket(pr, item: item))
        let task = try #require(f.rounds.ticketPreps[pr])
        try #require(await f.gate.waitUntilHolding(1))
        let question = try #require(f.store.state.prs[pr]?.questions[item])
        #expect(question.ask == .ticket(Self.edit()) && !question.outOfDate)
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.waiting.isEmpty)
        f.gate.openAll()
        await ended(task)
        try expectEqual(f.edit("PRRT_1")?.texts, Self.texts)
        expectEqual(
            f.board.calls, [.prepare(key: "PTF-0808", field: .criteria, change: Self.change)])
        #expect(f.store.state.queue.isEmpty && f.rounds.queue.waiting.isEmpty)
        await f.end()
    }

    // A round leaves a ticket proposal for the PR's own ticket, and right after it the rounds ask
    // the board for the field's text now and after the change, so the card can show both.
    @Test(.tags(.realProcess)) func aRoundsProposalGetsItsTexts() async throws {
        let reply = "I've added the exception to the ticket."
        let ticket: JSONValue = [
            "key": "PTF-0808", "field": "criteria", "change": .string(Self.change),
            "reply": .string(reply),
        ]
        let board = FakeTicketBoard()
        board.texts["PTF-0808"] = Self.texts
        let turn = AgentTurn(items: [
            AgentTurn.proposes("PRRT_1", "ticket", ticket), AgentTurn.nothing("PRRT_2"),
        ])
        // The title of the PR names its ticket.
        let w = try await CIWorld.asked(try await .commented()) { w in
            w.rounds.board = board
            let answers = w.github.onQuery
            w.github.onQuery = { query in
                let answer = answers?(query)
                guard query.name == RequestQueries.contextName,
                    case .success(let data)? = answer
                else { return answer }
                return .success(data.replacing(Data("Add the".utf8), with: Data("PTF-0808".utf8)))
            }
        }
        try await w.round(turn)
        await ended(w.rounds.ticketPreps[w.pr])
        let edit = TicketEdit(
            key: "PTF-0808", field: .criteria, change: Self.change, reply: reply,
            texts: Self.texts)
        expectEqual(w.question("PRRT_1")?.ask, .ticket(edit))
        expectEqual(board.calls, [.prepare(key: "PTF-0808", field: .criteria, change: Self.change)])
        expectEqual(w.notices.values, [.needsYou(w.pr, questions: 1)])
        await w.end()
    }
}
