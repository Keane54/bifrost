// The fixture of the tests of the Approve button and of the Review panel: a Reviews store in a
// temporary folder, FakeGitHub with the answers of DraftAnswers, the Approve flow, the progress of
// the review writes on a manual clock, and the polls, the ends of a progress and the Event log
// lines that the flows ask for. No test reaches GitHub.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// A wall time that a test moves. onRead runs each time the review writes read it, which is just
// before the record of a review is saved.
@MainActor
final class DraftWallTime {
    var now = Rows.now
    var onRead: @MainActor () -> Void = {}

    func read() -> Date {
        onRead()
        return now
    }
}

// A git that runs nothing: it keeps what it was asked in the steps, and gives an answer.
final class AnsweringGit: CommandRunner {
    let steps: Recorder<String>
    let answer: @Sendable (String) -> ExecResult

    init(
        _ steps: Recorder<String>,
        _ answer: @escaping @Sendable (String) -> ExecResult = { _ in ExecResult(.exited(0)) }
    ) {
        self.steps = steps
        self.answer = answer
    }

    func run(_ command: Command) async -> ExecResult {
        let words = command.arguments
        let step = words.drop { $0 != "update-ref" && $0 != "for-each-ref" }
            .filter { !$0.hasPrefix("--") }.joined(separator: " ")
        await MainActor.run { steps.record(step) }
        return answer(step)
    }
}

@MainActor
final class FlowFixture {
    static let viewer = Rows.viewer
    nonisolated static let claudeReview = "PRR_claude"
    // The private note of the findings mark. No write may hold it.
    nonisolated static let note = "PRIVATE-NOTE-4c1e"
    // The findings of the findings mark: a bug on the diff (a range), a minor finding off the
    // diff, a minor finding with no place, and a nit on the diff.
    nonisolated static let findings: [Finding] = [
        Finding(
            kind: .bug,
            place: FindingPlace(path: "src/a.swift", line: 12, side: .right, startLine: 10),
            body: "This loop never ends when the list is empty.", onDiff: true),
        Finding(
            kind: .minor, place: FindingPlace(path: "src/b.swift", line: 40, side: .right),
            body: "This log line names the wrong file.", onDiff: false),
        Finding(kind: .minor, place: nil, body: "No test covers the retry.", onDiff: false),
        Finding(
            kind: .nit, place: FindingPlace(path: "src/a.swift", line: 3, side: .right),
            body: "A clearer name would help here.", onDiff: true),
    ]

    let folder: TemporaryFolder
    let layout: ReviewsLayout
    let store: ReviewsStore
    let github = FakeGitHub()
    let client: GitHubClient
    let approver: ApproveFlow
    let writes: ReviewWrites
    let seen: SeenCommits?
    let clock = ManualClock()
    // The clock that a typed text waits on for its save.
    let typingClock = ManualClock()
    // The wall time of the review writes. pollAnswered(after:) moves it on.
    let wall = DraftWallTime()
    let polls = Recorder<Bool>()
    let progressEnds = Recorder<Bool>()
    let lines = Recorder<String>()
    let pr: PRKey
    let head: CommitID

    // mark: the mark of the PR in the state. earlier: the folder of a Bifrost that ran before. git:
    // the runner of the git that keeps the commits of your reviews, or nil for no clones.
    init(
        mark: RecommendationMark? = nil, earlier: TemporaryFolder? = nil,
        git: (any CommandRunner)? = nil
    ) async throws {
        folder = try earlier ?? TemporaryFolder()
        layout = ReviewsLayout(
            folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory))
        store = try await ReviewsStore.open(
            layout: layout, log: Recorder<StoreEvent>(), steps: .unflushed, clock: typingClock)
        client = GitHubClient(access: github)
        pr = try ReviewData.pr()
        head = try ReviewData.commit()
        let (polls, progressEnds, lines) = (polls, progressEnds, lines)
        let (client, wall) = (client, wall)
        let folders = layout
        let seen = git.map {
            SeenCommits(git: RepoGit(path: "git", environment: [:], layout: folders, runner: $0))
        }
        self.seen = seen
        let writes = ReviewWrites(
            files: store.files, clock: clock,
            progressEnded: { progressEnds.record(true) },
            ownReviews: { pr, login in
                try? await DraftQueries.ownReviews(pr, viewer: login, on: client)
            }, seen: seen, now: { wall.read() })
        self.writes = writes
        approver = ApproveFlow(
            store: store, github: client, writes: writes, viewer: { Self.viewer },
            ended: { polls.record(true) }, log: .lines(lines))
        // Your own reviews on the PR: none, unless a test gives some.
        github.answers[DraftQueries.ownReviewsName] = .success(DraftAnswers.ownReviews([]))
        if let mark { await setMark(mark) }
    }

    // A flow of the Review panel on the services of the fixture.
    func draftFlow() -> DraftFlow {
        let lines = lines
        return DraftFlow(
            store: store, github: client, viewer: { Self.viewer }, ended: askForPoll,
            log: .lines(lines))
    }

    // A flow of the findings form of the Review panel on the services of the fixture.
    func findingsFlow() -> FindingsFlow {
        let lines = lines
        return FindingsFlow(
            store: store, github: client, approver: approver, writes: writes,
            viewer: { Self.viewer }, ended: askForPoll, log: .lines(lines))
    }

    // A request of a flow for a poll.
    private var askForPoll: @MainActor () -> Void {
        let polls = polls
        return { polls.record(true) }
    }

    // The next poll of the watcher gives a good answer. As in the shell, each unsettled review is
    // then checked against your own reviews, and this waits for that check. after: the seconds
    // since the last one.
    func pollAnswered(after seconds: TimeInterval = 0) async {
        wall.now += seconds
        writes.checkReviews()
        await ended(writes.checkTask(pr))
    }

    // Two good polls, half a minute apart, whose checks don't find the unsettled review, so its
    // wait ends.
    func notFound() async {
        await pollAnswered(after: ReviewWrites.settleTime)
        await pollAnswered(after: ReviewWrites.settleTime)
    }

    // The mark a round leaves, with its result beside it unless the test says otherwise.
    func setMark(_ mark: RecommendationMark?, run: Bool = true) async {
        let pr = pr
        if run, let mark, mark.reviewID == nil {
            #expect(await store.files.save(pr) { $0.keepResult(of: mark) })
        }
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.recommendation = mark
            state.prs[pr] = prState
        }
    }

    // Claude's mark on the head: Approve with no draft, or a draft review of the value, with
    // the private note.
    func mark(_ value: Recommendation, draft: Bool = true, note: String = "") throws
        -> RecommendationMark
    {
        RecommendationMark(
            value: value, why: "The reason.", headSHA: head,
            reviewID: draft ? try ReviewData.node(Self.claudeReview) : nil, at: Rows.at(-30),
            note: note, target: "main")
    }

    // The mark of a result on this Mac for the head, with the private note and the findings: an
    // Approve, unless the test gives another suggestion.
    func findingsMark(_ value: Recommendation = .approve, at: Date = Rows.at(-30))
        -> RecommendationMark
    {
        RecommendationMark(
            value: value, why: "the retry change is correct", headSHA: head, reviewID: nil,
            at: at, note: Self.note, findings: Self.findings, target: "main")
    }

    // The fresh read of the PR: open, by user-a, on the head, with Claude's draft as the pending
    // review, unless the test gives other values. pending: .some(nil) gives no pending review.
    func answerFresh(
        head: CommitID? = nil, author: String = "user-a", state: String = "OPEN",
        viewer: String = FlowFixture.viewer, ci: String? = "SUCCESS", checks: [JSONValue] = [],
        checked: CommitID? = nil, pending: DraftAnswers.Pending?? = .none,
        opinions: [DraftAnswers.Opinion] = [], own: [String] = []
    ) {
        let claude = DraftAnswers.Pending(id: Self.claudeReview, commit: self.head)
        github.answers[DraftQueries.freshName] = .success(
            DraftAnswers.fresh(
                pr, viewer: viewer, state: state, author: author, head: head ?? self.head, ci: ci,
                checks: checks, checked: checked, pending: pending ?? claude, opinions: opinions,
                own: own))
    }

    // The read of Claude's draft: the summary and the comments, pending on the head.
    func answerDraft(
        body: String, comments: [DraftRead.Comment], state: String = "PENDING"
    ) {
        github.answers[DraftQueries.draftName] = .success(
            DraftAnswers.draft(
                Self.claudeReview, state: state, body: body, commit: head, comments: comments))
    }

    // The answer of a write.
    func answerWrite(_ write: GitHubWrite, state: String? = nil, submittedAt: String? = nil) {
        github.answers[FakeGitHub.key(write)] = .success(
            DraftAnswers.written(write, state: state, submittedAt: submittedAt))
    }

    // GitHub takes the review write: the answer has its ID, and your own reviews have it as it was
    // sent, unless the test changes it.
    func answerReview(
        _ write: GitHubWrite, submittedAt: String? = nil,
        change: (inout OwnReview) -> Void = { _ in }
    ) throws {
        let sent = try #require(DraftAnswers.saved(write, at: wall.now))
        answerWrite(write, state: sent.state.rawValue, submittedAt: submittedAt)
        var saved = sent
        change(&saved)
        answerOwn([saved])
    }

    // The write of what the findings form sends with the verdict.
    func write(of flow: FindingsFlow, _ verdict: ReviewEvent) throws -> GitHubWrite {
        let review = try #require(flow.review(verdict))
        return .reviewCommit(
            pr: try ReviewData.node("PR_node7"), commit: head, event: verdict, body: review.body,
            threads: review.comments, click: UserClick())
    }

    // The record of a Comment that's about to go, with only a summary. False when it isn't saved.
    func recordSend(account: String = FlowFixture.viewer, before: [String] = []) async -> Bool {
        guard let id = NodeID("PR_node7") else { return false }
        let fresh = FreshPR(
            account: account, id: id, url: pr.webURL.absoluteString, author: "user-a",
            headSHA: head, ownReviews: before)
        let review = SentReview(.comment, run: "r1", findings: [], body: "Summary.", comments: [])
        return await writes.willSend(review, of: nil, pr, fresh, on: head)
    }

    // Your own reviews on the PR.
    func answerOwn(_ reviews: [OwnReview]) {
        github.answers[DraftQueries.ownReviewsName] = .success(DraftAnswers.ownReviews(reviews))
    }

    // What the run of the mark sends with the verdict, with these findings ticked.
    nonisolated static func run(_ mark: RecommendationMark, ticked: Set<Int>, summary: String = "")
        -> ReviewRun
    {
        var run = ReviewRun.of(mark)
        for index in run.findings.indices {
            run.findings[index].state = ticked.contains(index) ? .included : .open
        }
        run.editedSummary = summary
        return run
    }

    var written: [GitHubWrite] {
        github.calls.compactMap { if case .write(let write) = $0 { write } else { nil } }
    }

    var reads: [String] {
        github.calls.compactMap { if case .read(let name) = $0 { name } else { nil } }
    }

    var savedMark: RecommendationMark? { store.state.prs[pr]?.recommendation }

    // Bifrost quits and starts again: the store closes, and new services open the same folder.
    // GitHub has no answer yet.
    func restart(git: (any CommandRunner)? = nil) async throws -> FlowFixture {
        await ended(store.close())
        return try await FlowFixture(earlier: folder, git: git)
    }

    // The same, but one field of the saved run of the PR now has a form this Bifrost doesn't know,
    // as a later one could leave it. The run as it is in the file comes along.
    func restartWithAnUnreadRun(git: (any CommandRunner)? = nil) async throws
        -> (FlowFixture, JSONValue)
    {
        await ended(store.close())
        var fields = try savedFields()
        var run = try #require(fields["runs"]?.array?.first?.object)
        run["sent"] = "twice"
        fields["runs"] = [.object(run)]
        try JSONEncoder().encode(JSONValue.object(fields)).write(to: layout.reviewFile(pr))
        return (try await FlowFixture(earlier: folder, git: git), .object(run))
    }

    // What's in the file of the PR.
    func savedFields() throws -> [String: JSONValue] {
        let data = try Data(contentsOf: layout.reviewFile(pr))
        return try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
    }

    func end() async {
        await ended(store.close())
        folder.remove()
    }
}

// How the checks of the head can come back for an approval. Only a pass of the head lets one go.
enum CIAnswer: CaseIterable, CustomTestStringConvertible {
    case failing, running, expected, passedWithAJobRunning, passedWithAStatusExpected
    case noChecks, unknownWord, anotherCommit
    // The head passed in all of these, and GitHub's test merge didn't, or isn't settled.
    case mergeFails, mergeRuns, mergeUnread, mergeInTheWorks, targetChanged

    var testDescription: String { "\(self)" }

    var refusal: ApproveRefusal {
        switch self {
        case .failing, .mergeFails: .ciFailing
        case .running, .expected, .passedWithAJobRunning, .passedWithAStatusExpected, .mergeRuns:
            .ciRunning
        case .noChecks: .noChecks
        case .unknownWord, .mergeUnread: .checksUnread
        case .mergeInTheWorks, .targetChanged: .mergeUnsettled
        case .anotherCommit: .checksBehind
        }
    }

    @MainActor
    func fresh(_ f: FlowFixture, pending: DraftAnswers.Pending? = nil) throws -> Data {
        let old = try ReviewData.commit(ReviewData.oldHex)
        func answer(
            _ ci: String?, checks: [JSONValue] = [], checked: CommitID? = nil
        ) -> Data {
            DraftAnswers.fresh(
                f.pr, head: f.head, ci: ci, checks: checks, checked: checked, pending: pending)
        }
        let done = DraftAnswers.job("build", conclusion: "SUCCESS")
        func merge(_ testMerge: JSONValue, _ mergeable: String = "MERGEABLE") -> Data {
            DraftAnswers.fresh(
                f.pr, head: f.head, checks: [done], pending: pending, mergeable: mergeable,
                testMerge: testMerge)
        }
        return switch self {
        case .mergeFails: merge(DraftAnswers.testMerge("FAILURE"))
        case .mergeRuns: merge(DraftAnswers.testMerge("PENDING"))
        case .mergeUnread: merge(["oid": "c"])
        case .mergeInTheWorks: merge(.null, "UNKNOWN")
        // GitHub can still list the test merge for the old target, which passed.
        case .targetChanged: merge(DraftAnswers.testMerge("SUCCESS"), "UNKNOWN")
        case .failing: answer("FAILURE", checks: [DraftAnswers.job("test", conclusion: "FAILURE")])
        case .running: answer("PENDING")
        case .expected: answer("EXPECTED")
        case .passedWithAJobRunning:
            answer("SUCCESS", checks: [done, DraftAnswers.job("test", conclusion: nil)])
        case .passedWithAStatusExpected:
            answer(
                "SUCCESS",
                checks: [
                    done,
                    [
                        "__typename": "StatusContext", "context": "ci/build",
                        "state": "EXPECTED", "targetUrl": .null,
                    ],
                ])
        case .noChecks: answer(nil)
        case .unknownWord: answer("NEWWORD", checks: [done])
        case .anotherCommit: answer("SUCCESS", checks: [done], checked: old)
        }
    }
}

// A pass of the head with something still to come, or with an answer that can't tell.
enum StillToCome: CaseIterable, CustomTestStringConvertible {
    case queuedJob, waitingJob, protectedCheck, rulesetCheck
    case unknownStatus, unknownApp, cutSuites, noSuites, cutRules, noBase
    case namelessCheck, emptyRule, stackForAnotherBranch, unreadStack

    var testDescription: String { "\(self)" }

    var refusal: ApproveRefusal {
        switch self {
        case .queuedJob, .waitingJob: .ciRunning
        case .protectedCheck, .rulesetCheck: .checksMissing(["deploy"])
        case .unknownStatus, .unknownApp, .cutSuites, .noSuites, .cutRules, .noBase,
            .namelessCheck, .emptyRule, .stackForAnotherBranch, .unreadStack:
            .checksUnread
        }
    }

    @MainActor
    func fresh(_ f: FlowFixture) -> Data {
        func answer(
            suites: JSONValue = DraftAnswers.suites([]),
            required: JSONValue = DraftAnswers.required(), stack: JSONValue = .null
        ) -> Data {
            DraftAnswers.fresh(
                f.pr, head: f.head, checks: [DraftAnswers.job("build", conclusion: "SUCCESS")],
                suites: suites, required: required, stack: stack)
        }
        func suite(_ app: String?, _ status: String) -> Data {
            answer(suites: DraftAnswers.suites([DraftAnswers.suite(app, status)]))
        }
        return switch self {
        case .queuedJob: suite("github-actions", "QUEUED")
        case .waitingJob: suite("github-actions", "WAITING")
        case .protectedCheck:
            answer(required: DraftAnswers.required(protection: ["build", "deploy"]))
        case .rulesetCheck: answer(required: DraftAnswers.required(rulesets: ["deploy"]))
        case .unknownStatus: suite("github-actions", "NEWWORD")
        case .unknownApp: suite(nil, "QUEUED")
        case .cutSuites: answer(suites: DraftAnswers.suites([], cut: true))
        case .noSuites: answer(suites: .null)
        case .cutRules: answer(required: DraftAnswers.required(cut: true))
        case .noBase: answer(required: .null)
        // The rules that count are those of the branch the stack is for, not of the one below.
        case .stackForAnotherBranch: answer(stack: ["baseRefName": "release"])
        case .unreadStack: answer(stack: [:])
        // The schema lets a name in the list, and a rule, be null. Bifrost can't say then what's
        // missing.
        case .namelessCheck:
            answer(required: [
                "refUpdateRule": ["requiredStatusCheckContexts": ["build", .null]],
                "rules": ["pageInfo": ["hasNextPage": false], "nodes": []],
            ])
        case .emptyRule:
            answer(required: [
                "refUpdateRule": .null,
                "rules": ["pageInfo": ["hasNextPage": false], "nodes": [.null]],
            ])
        }
    }
}
