import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The review window on a pull request of yours that's ready to merge, with one more after it, and
// the real MergeFlow on a GitHub that never leaves the test.
@MainActor
final class MergeFixture {
    let github = FakeGitHub()
    let workspace: Workspace
    let page: ReviewPage
    let review: ReviewWindow
    let flow: MergeFlow
    let pr: PRKey
    let next: PRKey
    // What the row offers. nil: it isn't ready any more.
    var offer: MergeOffer?
    var note: String?
    let onGitHub = Recorder<PRKey>()
    private let polls: Recorder<PollCount>
    // The time of the merges, for one in doubt.
    let time = Recorder<Date>()

    // queue: a list of its own, for the pictures, with pr in it.
    init(_ pr: PRKey? = nil, in queue: PRQueue? = nil) async throws {
        workspace = try Workspace()
        page = workspace.page
        self.pr = try pr ?? Workspace.key(1)
        next = try Workspace.key(2)
        let polls = Recorder<PollCount>()
        self.polls = polls
        flow = MergeFlow(
            github: GitHubClient(access: github), polls: { polls.values.last ?? PollCount() },
            now: { [time] in time.values.last ?? Workspace.now })
        offer = MergeOffer(
            head: try Self.commit("a"), base: "main", method: .squash, methods: [.merge, .squash])
        workspace.source.list.account = "user-a"
        workspace.source.list.queue = try queue ?? Self.queue([1, 2])
        workspace.head.hasQueue = false
        workspace.head.status = .clean
        review = workspace.window()
        workspace.links.merger = { [flow] in flow }
        workspace.links.mergeOffer = { [weak self] in
            guard let self, $0 == self.pr, let offer else { return nil }
            return (offer, note)
        }
        workspace.links.openOnGitHub = { [onGitHub] in onGitHub.record($0) }
        try github(FakeMerge())
        github.answers[MergeQueries.messagesName] = .success(
            try FakeMerge.messages([
                "mergeTitle": "Merge pull request #1", "mergeBody": "One",
                "squashTitle": "One (#1)", "squashBody": "",
            ]))
        github.answers["mergePullRequest"] = .success(Self.took)
        page.open(self.pr)
        await workspace.poll()
    }

    // GitHub's answer to the merge itself.
    static let took = Data(
        #"{"data":{"mergePullRequest":{"pullRequest":{"id":"PR_1","merged":true}}}}"#.utf8)

    static func commit(_ digit: Character) throws -> CommitID {
        guard let commit = CommitID(String(repeating: digit, count: 40)) else {
            throw Workspace.NotThere()
        }
        return commit
    }

    // Each is yours and approved.
    static func queue(_ numbers: [Int]) throws -> PRQueue {
        PRQueue(
            try numbers.map { number in
                var row = try Workspace.row(number, .readyToMerge)
                row.isYours = true
                row.reason = PRReason(
                    "Approved by reviewer-b", at: Workspace.now.addingTimeInterval(-3600),
                    step: .merge)
                return row
            })
    }

    // How GitHub has it from now on, for the sheet and for the read before the write.
    func github(_ merge: FakeMerge) throws {
        let answer = try merge.answer()
        github.answers[MergeQueries.factsName] = .success(answer)
        github.answers[MergeQueries.freshName] = .success(answer)
    }

    // A look at GitHub that started after everything so far has answered.
    func poll() async {
        let started = (polls.values.last ?? PollCount()).started + 1
        polls.record(PollCount(started: started, answered: started))
        await workspace.poll()
        await flow.check()
        await review.merge?.settled()
        await review.merge?.polled()
    }

    // The sheet as the button opens it.
    func open() async throws -> MergeModel {
        page.mergePR(pr)
        await review.mergeRead?.value
        guard let model = review.merge else { throw Workspace.NotThere() }
        return model
    }

    var writes: [GitHubWrite] {
        github.calls.compactMap { if case .write(let write) = $0 { write } else { nil } }
    }

    // What the last one says in the commit.
    var sent: MergeMessage? {
        guard case .mergePR(_, _, _, let message, _)? = writes.last else { return nil }
        return message
    }

    // How the merge stands, as Overview says it.
    var row: OverviewRow? { page.overviewRows(page.agentWork).first }
}
