import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// A pull request of yours with what the agent asks and has ready, and a flow for each place that
// shows it. What the rounds do with a click is made up here, and their own tests have the rest.
@MainActor
class AgentCardsFixture {
    let folder: TemporaryFolder
    let store: ReviewsStore
    let workspace: Workspace
    // The pictures open another one.
    var pr: PRKey
    var page: ReviewPage { workspace.page }
    var questions: ReviewQuestions { page.questions }
    var answers: [[NodeID: QuestionAnswer]] = []
    var checksAnswers: [QuestionAnswer] = []
    // What each Apply takes, and how it ends. One that's done takes the proposal away.
    var applied: [[NodeID]] = []
    var asked: [[String]?] = []
    var ends: [NodeID: ApplyEnd] = [:]
    var running: Set<NodeID> = []
    let gate = TestGate()
    var holdsApply = false
    var reworked: [NodeID: String?] = [:]
    var redone: [NodeID] = []
    var board = BoardFacts.none
    var patches: [CommitID: PatchRead] = [:]
    // No answer gets through, and no notes either.
    var refuses = false
    var checks: OpenCIQuestion?
    // How often the cards were worked out, as each time asks for the question about the checks.
    var reads = 0

    init() async throws {
        folder = try TemporaryFolder()
        store = try await ReviewsStore.open(
            layout: ReviewsLayout(
                folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory)),
            log: Recorder<StoreEvent>())
        workspace = try Workspace()
        pr = try Workspace.key(1)
        workspace.links.proposals = { [weak self] in self?.flow($0) }
    }

    // Each call gives a new one, as the app does. An answer changes the state the way the rounds
    // do.
    func flow(_ pr: PRKey) -> ProposalsFlow {
        let store = store
        return ProposalsFlow(
            pr: pr, store: store,
            links: ProposalsLinks(
                apply: { [weak self] in
                    await self?.apply(pr, $0, asking: $1, ended: $2) ?? [:]
                },
                rework: { [weak self] item, notes in
                    guard let self, !refuses else { return false }
                    reworked[item] = notes
                    await store.update { state in
                        state.prs[pr]?.questions[item]?.answer = notes ?? "Redo"
                        state.prs[pr]?.questions[item]?.outOfDate = false
                        state.queue = [QueueEntry(pr: pr, kind: .request, at: Workspace.now)]
                    }
                    return true
                },
                redoTicket: { [weak self] in
                    self?.redone.append($0)
                    return true
                },
                answer: { [weak self] list in
                    guard let self, !refuses else { return false }
                    answers.append(list)
                    await store.update { state in
                        for (item, answer) in list {
                            switch answer {
                            case .text(let text): state.prs[pr]?.questions[item]?.answer = text
                            case .handleMyself: state.prs[pr]?.questions[item] = nil
                            }
                        }
                        state.queue = [QueueEntry(pr: pr, kind: .request, at: Workspace.now)]
                    }
                    return true
                },
                answerCI: { [weak self] in
                    self?.checksAnswers.append($0)
                    self?.checks = nil
                    return true
                },
                ciQuestion: { [weak self] in
                    self?.reads += 1
                    return self?.checks
                },
                applying: { [weak self] in self?.running ?? [] },
                lacksWorkflowScope: { false }, board: { [weak self] in self?.board ?? .none },
                patch: { [weak self] in self?.patches[$0.commit] ?? .missing }))
    }

    // One at a time and only what's still there, as the rounds have it.
    private func apply(
        _ pr: PRKey, _ items: [NodeID], asking: [String]?,
        ended: @MainActor ([NodeID: ApplyEnd]) -> Void
    ) async -> [NodeID: ApplyEnd] {
        guard running.isEmpty else {
            return Dictionary(uniqueKeysWithValues: items.map { ($0, .notNow(.otherRuns)) })
        }
        running = Set(items)
        applied.append(items)
        asked.append(asking)
        // One Apply of a shared change goes for every card that holds it.
        var all: [NodeID: ApplyEnd] = [:]
        for item in items {
            if holdsApply { await gate.pass() }
            var covered = [item]
            if case .change(let held)? = store.state.prs[pr]?.questions[item]?.ask {
                covered = ProposalRules.sharing(held.commit, in: store.state.prs[pr] ?? PRState())
            }
            // Without an end it was cut off here, and so were the ones after it.
            guard let end = ends[item] else { break }
            if case .done = end {
                await store.update { [covered] state in
                    for item in covered { state.prs[pr]?.questions[item] = nil }
                }
            }
            let new = Dictionary(uniqueKeysWithValues: covered.map { ($0, end) })
            all.merge(new) { _, new in new }
            ended(new)
        }
        for item in items where all[item] == nil && !ends.isEmpty { all[item] = .notNow(.notReady) }
        running = []
        return all
    }

    func node(_ id: String) throws -> NodeID { try #require(NodeID(id)) }

    func ask(
        _ id: String, _ ask: Ask = .question(.asked), kind: Question.Kind = .thread
    ) async throws {
        let (pr, item) = (pr, try node(id))
        let question = Question(
            text: "What should \(id) show?", ask: ask, line: nil, place: "a.txt line 1",
            author: "user-b", body: "Two?", kind: kind, at: Workspace.now,
            seenUntil: Workspace.now)
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.questions[item] = question
            state.prs[pr] = prState
        }
    }

    // One review with these conversations.
    func talk(_ ids: [String], resolved: Bool = false) throws {
        workspace.talk.reviews = [
            PRReview(
                id: try node("R1"), databaseID: 1,
                author: Author(login: "user-b", isBot: false, association: .member),
                state: .commented, body: "", submittedAt: Workspace.now)
        ]
        workspace.talk.threads = try ids.map { id in
            FullThread(
                thread: PRThread(
                    id: try node(id), resolved: resolved, path: "a.txt", line: 1,
                    reviewID: try node("R1"),
                    comments: [
                        PRComment(
                            id: try node("C-\(id)"), databaseID: 1,
                            author: Author(login: "user-b", isBot: false, association: .member),
                            body: "Two?", createdAt: Workspace.now)
                    ]), isOutdated: false, diffHunk: "", viewerCanReply: true,
                viewerCanResolve: true)
        }
    }

    func load() async {
        page.open(pr)
        _ = try? await page.facts.headRead?.value
        await page.facts.talkRead?.value
        page.talkFolds.start(pr)
    }

    func card(_ id: String) throws -> ProposalCard {
        try #require(page.agentCards.about[try node(id)])
    }

    // What GitHub or a round changes about one of them.
    func change(_ id: String, _ change: @Sendable @escaping (inout Question) -> Void) async throws {
        let (pr, item) = (pr, try node(id))
        await store.update { state in
            guard var question = state.prs[pr]?.questions[item] else { return }
            change(&question)
            state.prs[pr]?.questions[item] = question
        }
    }

    func end() async {
        page.stop()
        await store.close().value
        folder.remove()
    }
}
