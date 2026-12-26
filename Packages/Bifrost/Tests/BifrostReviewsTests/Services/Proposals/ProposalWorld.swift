// The proposals of PR 7 on a real git, for the tests of what only the whole thing shows
// (ProposalCutTests, ProposalJourneyTests, ProposalStopTests, FixJourneyTests). It's an ApplyWorld
// with conversations on GitHub that take each reply, resolve and request as GitHub does. A world
// begins with a card of each kind, and each has a reviewer of its own who asked for changes.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The cards that a world begins with, by the ID of their comment.
enum Card {
    // Two conversations of one reviewer that wait for the same change, of the test.
    static let shared = "PRRT_1", sharedToo = "PRRT_2"
    // A change of the app, and one of a workflow file.
    static let lone = "PRRT_3", workflow = "PRRT_4"
    // A reply in a conversation, and one to a comment outside of any.
    static let reply = "PRRT_5", comment = "IC_6"
    static let ticket = "PRRT_7"

    static let people = [
        shared: "user-b", sharedToo: "user-b", lone: "user-c", workflow: "user-d",
        reply: "user-e", comment: "user-f", ticket: "user-g",
    ]
}

// The ticket board, whose job is a step like any other.
@MainActor
final class SteppedBoard: TicketBoard {
    let board = FakeTicketBoard()
    var steps: Steps
    // What happens while the job runs, once.
    var during: (() async -> Void)?
    init(_ steps: Steps) { self.steps = steps }

    var name: String? { board.name }
    var wait: TicketWait? { board.wait }
    func canEdit(_ field: TicketField) -> Bool { board.canEdit(field) }
    func prepare(_ pr: PRKey, key: String, field: TicketField, change: String) async -> TicketRead {
        await board.prepare(pr, key: key, field: field, change: change)
    }
    func apply(
        _ pr: PRKey, key: String, field: TicketField, expected: String, new: String
    ) async -> TicketWrite? {
        let step = steps.take("ticket job", .sends)
        guard step.goes else { return nil }
        let answer = await board.apply(pr, key: key, field: field, expected: expected, new: new)
        await during?()
        during = nil
        await steps.over()
        return step.heard ? answer : nil
    }
}

@MainActor
final class ProposalWorld {
    static let text = "We keep it, as @user-z asked."
    static let ticketWas = "Given a PR\n- it runs the checks"
    static let ticketNow = "Given a PR (except Dependabot PRs)\n- it runs the checks"
    static let edit = TicketEdit(
        key: "PTF-0808", field: .criteria, change: "leave Dependabot PRs out of the rule",
        reply: "I've left Dependabot PRs out of it.",
        texts: TicketTexts(current: ticketWas, new: ticketNow))

    let w: ApplyWorld
    let board: SteppedBoard
    // What's on GitHub now.
    var threads: [WritesData.Thread]
    var comments: [WritesData.Comment]
    var decisions: [WritesData.Decision]
    var requested: [String] = [], isPending = false
    // Somebody opens a conversation again just as GitHub resolves it.
    var reopens = false
    // Why GitHub refuses every reply for good, and whether it has more comments than it lists.
    var refuses: String?
    var isCut = false
    // A part that GitHub leaves out of the conversations, and what it doesn't answer at all.
    var lacking: WritesData.Lacking?
    var down: Set<String> = []
    // What Bifrost knows from its last poll, which GitHub may have moved on from.
    private var polled = Rows.answer()
    // What happens just before GitHub takes a read or a write, after so many of them.
    private var hooks: [(name: String, left: Int, action: () async -> Void)] = []
    private var earlier: [String] = []

    init(
        _ seed: Seed? = nil, plan: Steps.Plan? = nil, signed: Bool = false, coAuthor: Bool = false,
        _ before: (ApplyWorld) async throws -> Void = { _ in }
    ) async throws {
        threads = Card.people.sorted { $0.key < $1.key }.filter { $0.key.hasPrefix("PRRT") }.map {
            WritesData.Thread(
                id: $0.key,
                comments: [.init(id: $0.key + "c", login: $0.value, body: "Fix.", at: Rows.at(-120))
                ])
        }
        comments = [
            .init(
                id: Card.comment, login: "user-f", body: "Why, @user-z?\nIt's odd.",
                at: Rows.at(-120))
        ]
        decisions = Set(Card.people.values).sorted().map { .init(login: $0) }
        let seed = if let seed { seed } else { try await Seed.proposals() }
        w = try await ApplyWorld(seed, signed: signed, coAuthor: coAuthor, plan: plan, before)
        board = SteppedBoard(w.steps)
        board.board.fieldTexts[Self.edit.key] = Self.ticketWas
        polled = poll
        connect()
        playGitHub()
    }

    private func connect() {
        board.steps = w.steps
        w.rounds.board = board
        w.rounds.answer = { [weak self] in self?.polled }
    }

    func restart(_ plan: Steps.Plan? = nil) async throws {
        earlier += w.steps.names
        try await w.restart(plan)
        polled = poll
        connect()
    }

    func end() async { await w.end() }

    // Everything that the next life of Bifrost and the checks after it can see, once this one has
    // quit: the disk, GitHub, the board, and what has gone to them so far.
    func left() -> String {
        """
        \(w.left())
        \(threads) \(comments) \(decisions) \(requested) \(isPending) \(w.hub)
        \(posts) \(pushes) \(w.unsaved.values) \(board.board.writes)
        \(board.board.fieldTexts.sorted { $0.key < $1.key })
        """
    }

    // MARK: - GitHub

    private func playGitHub() {
        w.github.onRead = { [weak self] in await self?.happens($0) }
        w.github.onQuery = { [weak self] query in
            guard let self else { return nil }
            if down.contains(query.name) { return .failure(.timedOut) }
            switch query.name {
            case RequestQueries.contextName:
                return .success(
                    WritesData.context(
                        head: w.branch, state: w.hub.state, author: w.hub.author,
                        decisions: decisions, requested: requested, pending: isPending,
                        fork: w.hub.isFork))
            case RequestQueries.threadsName:
                return .success(WritesData.threads(threads, lacking: lacking))
            case RequestQueries.commentsName:
                return .success(isCut ? Self.tooMany : WritesData.comments(comments))
            case RequestQueries.stateName:
                guard case .string(let id)? = query.variables["thread"],
                    let thread = threads.first(where: { $0.id == id })
                else { return .success(WritesData.lifecycle(w.hub.state, resolved: nil)) }
                return .success(
                    WritesData.lifecycle(
                        w.hub.state, resolved: thread.resolved,
                        newest: thread.comments.suffix(2).map(\.id)))
            case HeadQueries.name:
                return .success(w.hub.answer(w.branch, base: w.commits.base))
            default: return nil
            }
        }
        w.github.onWrite = { [weak self] write in
            guard let self else { return }
            await happens(FakeGitHub.key(write))
            let number = w.github.calls.count
            switch write {
            case .replyToThread where refuses != nil:
                w.github.answers[FakeGitHub.key(write)] = .failure(.refused(refuses ?? ""))
            case .replyToThread(let thread, let body):
                say(body, in: thread.text, as: "PRRC_\(number)", by: Rows.viewer)
                w.github.answers[FakeGitHub.key(write)] = .success(
                    WritesData.replied("PRRC_\(number)"))
            case .resolveThread(let thread):
                resolve(thread.text, !reopens)
                w.github.answers[FakeGitHub.key(write)] = .success(
                    WritesData.resolved(thread.text, isResolved: !reopens))
            case .addPRComment(_, let body):
                comments.append(
                    .init(id: "IC_\(number)", login: Rows.viewer, body: body, at: Rows.now))
                w.github.answers[FakeGitHub.key(write)] = .success(
                    WritesData.commented("IC_\(number)"))
            case .requestReviews(_, let users):
                requested += users.map { $0.text.replacing("U_", with: "") }
                w.github.answers[FakeGitHub.key(write)] = .success(WritesData.requestedAgain)
            case .createSignedCommit(let commit):
                w.github.answers[FakeGitHub.key(write)] = w.sign(commit)
            default: break
            }
        }
    }

    private static let tooMany = ReviewData.json([
        "data": [
            "repository": [
                "pullRequest": [
                    "comments": [
                        "nodes": [], "pageInfo": ["hasNextPage": true, "endCursor": .null],
                    ]
                ]
            ]
        ]
    ])

    private func happens(_ name: String) async {
        for index in hooks.indices where hooks[index].name == name { hooks[index].left -= 1 }
        let due = hooks.filter { $0.left == 0 }
        hooks.removeAll { $0.left == 0 }
        for hook in due { await hook.action() }
    }

    // Something that happens on GitHub or in Bifrost just before a read or a write by that name.
    func before(_ name: String, _ count: Int = 1, _ action: @escaping () async -> Void) {
        hooks.append((name, count, action))
    }

    // Somebody pushes the files on top of the branch, or takes them out again (nil).
    func push(_ files: [String: String?]) async -> CommitID {
        _ = await w.ask(["read-tree", w.branch.hex])
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            guard let text else {
                _ = await w.ask(["update-index", "--force-remove", path])
                continue
            }
            let file = w.root + "/pushed"
            try? text.write(toFile: file, atomically: false, encoding: .utf8)
            w.touched()
            let blob = await w.ask(["hash-object", "-w", file])
            _ = await w.ask(["update-index", "--add", "--cacheinfo", "100644,\(blob),\(path)"])
        }
        let tree = await w.ask(["write-tree"])
        let commit = await w.ask([
            "-c", "user.name=a", "-c", "user.email=a@example.com", "commit-tree", "-p",
            w.branch.hex, "-m", "feat: something else", tree,
        ])
        if let commit = CommitID(commit) { w.land(commit) }
        return w.branch
    }

    // Somebody writes in a conversation.
    func say(
        _ body: String, in thread: String, as id: String = "PRRC_NEW", by login: String,
        at minutes: Double = 0
    ) {
        for index in threads.indices where threads[index].id == thread {
            threads[index].comments.append(
                .init(id: id, login: login, body: body, at: Rows.at(minutes)))
        }
    }
    func resolve(_ thread: String, _ resolved: Bool? = true) {
        for index in threads.indices where threads[index].id == thread {
            threads[index].resolved = resolved
        }
    }
    func delete(_ id: String) {
        threads.removeAll { $0.id == id }
        comments.removeAll { $0.id == id }
    }

    // What GitHub took, in order: every reply, resolve and request for a review.
    var posts: [String] {
        w.github.calls.compactMap { call in
            guard case .write(let write) = call else { return nil }
            return switch write {
            case .replyToThread(let thread, let body): "\(thread.text): \(body)"
            case .addPRComment(_, let body): "comment: \(body)"
            case .resolveThread(let thread): "resolve \(thread.text)"
            case .requestReviews(_, let users): "ask \(users.map(\.text).joined(separator: ", "))"
            default: nil
            }
        }
    }

    // The steps by that name in every life of Bifrost, also the ones that never arrived.
    func tries(_ name: String) -> Int { (earlier + w.steps.names).count { $0 == name } }
    var pushes: Int { tries("git push") + tries("write createCommitOnBranch") }

    // MARK: - An Apply that didn't get to its end

    // Its writes stopped, before its push began or in it, and it waits for a click.
    static func stopped(
        _ card: String = Card.lone, begun: Bool, asking: [String]? = nil
    ) async throws -> ProposalWorld {
        let p = try await ProposalWorld(
            plan: begun ? .init(step: .first("git push"), cut: .lost(landed: false)) : nil)
        let read = RequestQueries.contextName
        if !begun { p.before(read, 2) { p.down = [read] } }
        await p.didntGo(p.click(card, asking: asking))
        p.down = []
        try #require(p.state.outbox?.stopped == true && p.state.lastError != nil)
        try #require(p.w.branch == p.w.head && p.pushes == (begun ? 1 : 0) && p.posts.isEmpty)
        return p
    }

    // Bifrost quit then and started again, so the next poll goes on with it.
    static func quit(_ card: String = Card.lone, begun: Bool) async throws -> ProposalWorld {
        let p = try await ProposalWorld(
            plan: begun
                ? .init(step: .first("git push"), cut: .quit)
                : .init(step: .first("save state.json"), cut: .quitAfter))
        await p.apply(card)
        try await p.restart()
        try #require(p.state.outbox?.stopped == false && p.state.lastError == nil)
        try #require(p.w.branch == p.w.head && p.posts.isEmpty)
        return p
    }

    func went(_ end: ApplyEnd?, _ at: SourceLocation = #_sourceLocation) {
        if case .done? = end { return }
        Issue.record("It ended with \(String(describing: end)).", sourceLocation: at)
    }
    func didntGo(_ end: ApplyEnd?, _ at: SourceLocation = #_sourceLocation) {
        if case .failed? = end { return }
        Issue.record("It ended with \(String(describing: end)).", sourceLocation: at)
    }
    // No write reached GitHub or the board, and nothing of the Apply is left.
    func nothingWent(_ at: SourceLocation = #_sourceLocation) {
        expectEqual(posts, [], sourceLocation: at)
        expectEqual(board.board.calls, [], sourceLocation: at)
        #expect(state.outbox == nil, sourceLocation: at)
        #expect(state.handled.isEmpty && state.held.isEmpty, sourceLocation: at)
    }
    // What GitHub takes for a card whose change went as the commit.
    func answers(_ id: String, _ commit: CommitID) -> [String] {
        ["\(id): Fixed by \(commit.short)", "resolve \(id)"]
    }

    // MARK: - What the user does and sees

    var poll: PollAnswer {
        var poll = w.poll
        guard !poll.mine.isEmpty else { return poll }
        poll.mine[0].threads = threads.compactMap { thread in
            NodeID(thread.id).map {
                PRThread(
                    id: $0, resolved: thread.resolved, path: "src/a.swift", line: 12, reviewID: nil,
                    comments: thread.comments.compactMap { comment in
                        try? Rows.comment(
                            comment.id, by: Rows.person(comment.login), at: comment.at,
                            body: comment.body)
                    })
            }
        }
        return poll
    }

    // The next poll, and everything that it starts.
    func pollEnds() async {
        await w.rest()
        polled = poll
        w.rounds.afterPoll(polled)
        await w.rest()
    }

    @discardableResult
    func apply(_ ids: String..., asking: [String]? = nil) async -> [String: ApplyEnd] {
        let ends = await w.rounds.applyProposals(
            w.pr, items: ids.compactMap(NodeID.init), asking: asking)
        return Dictionary(uniqueKeysWithValues: ends.map { ($0.key.text, $0.value) })
    }
    // A click on one card.
    func click(_ id: String, asking: [String]? = nil) async -> ApplyEnd? {
        await apply(id, asking: asking)[id]
    }
    func tryAgain() async {
        await w.rounds.tryAgain(w.pr)
        await w.rest()
    }

    var state: PRState { w.prState }
    var cards: Set<String> { Set(state.questions.keys.map(\.text)) }
    func card(_ id: String) -> Question? { NodeID(id).flatMap { state.questions[$0] } }
    func held(_ id: String) -> HeldChange? {
        if case .change(let held)? = card(id)?.ask { held } else { nil }
    }
    func handled(_ id: String) -> Handled? { NodeID(id).flatMap { state.handled[$0] } }
    func change(_ id: String, _ change: (inout Question) -> Void) async {
        guard let item = NodeID(id), var question = state.questions[item] else { return }
        change(&question)
        await update { [question] in $0.questions[item] = question }
    }
    func update(_ change: @Sendable (inout PRState) -> Void) async {
        await w.store.update { [pr = w.pr] in change(&$0.prs[pr, default: PRState()]) }
    }

    // One of the places that show the proposals, as the app joins them to the rounds.
    // patch: what Git hands over for every change.
    func flow(patch: PatchRead = .missing) -> ProposalsFlow {
        let (rounds, pr) = (w.rounds, w.pr)
        return ProposalsFlow(
            pr: pr, store: w.store,
            links: ProposalsLinks(
                apply: { await rounds.applyProposals(pr, items: $0, asking: $1, ended: $2) },
                rework: { await rounds.rework(pr, item: $0, notes: $1) },
                redoTicket: { await rounds.redoTicket(pr, item: $0) },
                answer: { await rounds.answerQuestions(pr, $0) }, answerCI: { _ in false },
                ciQuestion: { nil }, applying: { rounds.applying(pr) },
                lacksWorkflowScope: { false }, board: { .none }, patch: { _ in patch }))
    }

    // The commits that the clone keeps for the cards.
    func refs() async -> Set<String> {
        let refs = await w.ask(
            ["for-each-ref", "--format=%(objectname)", "refs/bifrost/held"], in: .clone)
        return Set(refs.split(separator: "\n").map(String.init))
    }
    // What the commit changes against another, without the numbers that git gives its lines.
    func patch(_ from: CommitID, _ to: CommitID) async -> String {
        await w.ask(["diff", from.hex, to.hex], in: .clone).split(separator: "\n")
            .filter { !$0.hasPrefix("index ") }.joined(separator: "\n")
    }
    // The commits on the branch since the head the cards were made on, newest first.
    func landed(_ format: String = "%H") async -> [String] {
        await w.ask(["log", "--format=\(format)", "\(w.head.hex)..feat"])
            .split(separator: "\n").map(String.init)
    }
}

extension Seed {
    // Bifrost has read every comment and holds its changes in the clone, as a round leaves them.
    @MainActor static func proposals() async throws -> Seed {
        try await shared("proposals") {
            try await holding(
                from: try await fresh(),
                [
                    (Card.shared, [CIWorld.test: CIWorld.lines("fixed")], CIWorld.message),
                    (Card.lone, [CIWorld.app: "limit = 20\n"], "fix: a higher limit"),
                    (Card.workflow, [".github/workflows/ci.yml": "on: push\n"], "ci: run it"),
                ]
            ) { asks in
                asks[Card.sharedToo] = asks[Card.shared]
                asks[Card.reply] = .reply(ProposalWorld.text)
                asks[Card.comment] = .reply(ProposalWorld.text)
                asks[Card.ticket] = .ticket(ProposalWorld.edit)
            }
        }
    }

    typealias Fix = (id: String, files: [String: String], message: String)

    // files: what somebody pushed to the head before, if anything.
    @MainActor static func holding(
        from seed: Seed, files: [String: String] = [:], _ fixes: [Fix],
        and more: (inout [String: Ask]) -> Void = { _ in }
    ) async throws -> Seed {
        let w = try await ApplyWorld(seed)
        try await w.repos.clones.ensureClone(w.pr.repo)
        var commits = w.commits
        if !files.isEmpty {
            _ = try await w.repos.copies.prepareWorktree(w.pr, head: w.head)
            try w.write(files)
            _ = await w.ask(["add", "."], in: .copy)
            _ = await w.ask(
                [
                    "-c", "user.name=a", "-c", "user.email=a@example.com", "commit", "-qm",
                    "feat: more",
                ], in: .copy)
            let head = await w.ask(["rev-parse", "HEAD"], in: .copy)
            commits.head = try #require(CommitID(head))
            let hub = "\(w.root)/sources/\(w.pr.repo.key).git"
            _ = await w.ask(["push", "-q", hub, "HEAD:refs/made/more"], in: .copy)
            w.land(commits.head)
        }
        var asks: [String: Ask] = [:]
        for fix in fixes {
            asks[fix.id] = .change(try await w.hold(fix, on: commits.head))
        }
        more(&asks)
        await w.store.update { [pr = w.pr, asks] state in
            for (number, ask) in asks.sorted(by: { $0.key < $1.key }).enumerated() {
                guard let item = NodeID(ask.key) else { continue }
                state.prs[pr, default: PRState()].questions[item] = Question(
                    text: "Make it so.", ask: ask.value, line: "It's right.", place: "a.txt",
                    at: Rows.at(-30 + Double(number)), seenUntil: Rows.at(-120))
            }
        }
        // The copy that the changes were made in goes first, as a world would begin halfway else.
        await w.repos.saved.idle()
        // Every loose object is a file in a folder of its own, for each world to copy and look at.
        for place in [CIWorld.Place.hub, .clone] {
            _ = await w.ask(["repack", "-adq"], in: place)
            _ = await w.ask(["prune-packed", "-q"], in: place)
        }
        await w.quit()
        let made = try Seed(root: w.root, commits: commits)
        await w.end()
        return made
    }
}

extension ProposalsFlow {
    // Everything that's ready with its tick, as the sheet of Apply all opens.
    var allTicked: [NodeID: Question] {
        Dictionary(
            applyAllGroups.joined().compactMap { item in question(item).map { (item, $0) } }
        ) { first, _ in first }
    }

    func applyAll() async { await applyAll(allTicked) }
}
