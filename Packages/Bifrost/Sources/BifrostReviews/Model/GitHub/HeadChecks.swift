// The checks of the head commit of a PR, and the fresh read of the head of a PR
// (docs/behaviour/reviews.md, "The GitHub data"). The poll and HeadQueries read the same check
// fields. The conflict and CI rounds act on these values, so a value that Bifrost can't read never
// makes the checks look done: a check with no readable progress counts as running, and a node that
// Bifrost can't read makes the list cut.
import Foundation

// Where a check comes from. Only a job of GitHub Actions has logs that Bifrost can read and jobs
// that it can re-run.
package enum CheckSource: Sendable, Equatable {
    // A check run of the app github-actions, with its job ID and the ID of its workflow run.
    case actions(job: JobID, run: RunID)
    // A check run of another app, by the slug of the app. A check run of github-actions with no
    // job ID or no run ID is here too. The slug is empty when GitHub gave none.
    case app(String)
    // A commit status of a CI service.
    case status
}

package enum CheckOutcome: Sendable, Equatable {
    // Not done yet, or Bifrost can't read its progress.
    case running
    // SUCCESS, NEUTRAL or SKIPPED.
    case passed
    // The conclusion of a check run (FAILURE, TIMED_OUT, CANCELLED, STARTUP_FAILURE or
    // ACTION_REQUIRED) or the state of a status (FAILURE or ERROR), as GitHub gave it.
    case failed(String)
    // Done with another result, for example STALE or a value that Bifrost does not know.
    case other
}

// What GitHub calls a check that passed without a success of its own.
package enum PassedAs: Sendable, Equatable {
    case skipped, neutral
}

// Whether the PR can only be merged once a check has passed, in GitHub's own word.
package enum CheckNeed: Sendable, Equatable {
    case required, notRequired
    // Nobody asked, as in the poll, or GitHub didn't say.
    case notKnown
}

package struct HeadCheck: Sendable, Equatable {
    // The name of the check run, or the context of the status.
    package var name: String
    // The name of its workflow. nil for a check that isn't a job, or when GitHub didn't say.
    package var workflow: String?
    package var outcome: CheckOutcome
    // Only for the word beside the check. It counts as passed, and nothing decides by this.
    package var passedAs: PassedAs?
    // For what's shown, and for whether an agent can review (PullRequest.checksStopReview). An
    // approval and the other rounds go by every check, required or not.
    package var need: CheckNeed
    package var source: CheckSource
    // The page of the check on GitHub or on the CI service. Only an http or https address.
    package var url: URL?
    // When its run was created, so a re-run keeps the first time, as it tests the same commit
    // again. A check with no run has its own start. nil when GitHub didn't say.
    package var began: Date?

    package init(
        name: String, outcome: CheckOutcome, source: CheckSource, url: URL? = nil,
        began: Date? = nil, passedAs: PassedAs? = nil, need: CheckNeed = .notKnown,
        workflow: String? = nil
    ) {
        self.workflow = workflow
        self.name = name
        self.outcome = outcome
        self.source = source
        self.url = url
        self.began = began
        self.passedAs = passedAs
        self.need = need
    }

    // The name, with the workflow's before it when another workflow has a job of the same name
    // among the checks. One that ran twice for the same workflow has one name.
    package func name(among checks: [HeadCheck]) -> String {
        guard let workflow,
            checks.contains(where: { $0.name == name && $0.workflow != workflow })
        else { return name }
        return "\(workflow) / \(name)"
    }

    // The job ID of a job of GitHub Actions, or nil.
    package var job: JobID? {
        if case .actions(let job, _) = source { return job }
        return nil
    }

    // Only for what's shown, like passedAs.
    package var isSkipped: Bool { passedAs == .skipped }

    package var isFailed: Bool {
        if case .failed = outcome { return true }
        return false
    }
}

// GitHub's one combined result for a commit (statusCheckRollup), as the read gave it.
package enum Rollup: Sendable, Equatable {
    // SUCCESS. Only this word counts as passed.
    case passed
    // FAILURE or ERROR, also for an optional check.
    case failing
    // PENDING or EXPECTED.
    case running
    // GitHub says the commit has no checks.
    case absent
    // Missing, unreadable, or a word Bifrost doesn't know.
    case unread

    // The result for the state GitHub gave. A missing state is unread, never absent.
    package init(state: String?) {
        switch state {
        case "SUCCESS": self = .passed
        case "FAILURE", "ERROR": self = .failing
        case "PENDING", "EXPECTED": self = .running
        default: self = .unread
        }
    }
}

// GitHub's test merge of the head into the base (potentialMergeCommit). When something puts a
// result on that commit, GitHub asks for a pass there too.
package enum TestMerge: Sendable, Equatable {
    // GitHub has settled the merge and there's no such commit, for a conflict as a rule.
    case none
    // GitHub is still working it out (mergeable is UNKNOWN), as it does after a new commit or a
    // changed target. A commit it still lists then is the old one.
    case beingMade
    // The combined result of the test merge. It's absent when nothing ran there, as is usual.
    case made(Rollup)
    // The answer doesn't say, or says it in a way Bifrost can't read.
    case unread
}

// How the checks of the head are, as one answer (HeadChecks.verdict). A round, an Apply, an
// approval and the rows all ask this rather than reading the list their own way. Only passed means
// passed, and noChecks and unread are never taken for it.
package enum HeadVerdict: Sendable, Equatable {
    case passed
    // Every check is done and the read has them all. The jobs a CI round can act on, which is none
    // when only another service failed or a job was cancelled.
    case failing([HeadCheck])
    case running
    // GitHub says the head has no checks.
    case noChecks
    // The result is of another commit, or Bifrost can't read all of it.
    case unread
}

// The checks of the head commit as one read gives them.
package struct HeadChecks: Sendable, Equatable {
    // The conclusions of a job of GitHub Actions that a CI round can act on.
    package static let jobFailures: Set<String> = ["FAILURE", "TIMED_OUT", "STARTUP_FAILURE"]

    // GitHub's combined result for the commit of the checks. A value made without one is unread, so
    // nothing passes by default.
    package var rollup: Rollup
    package var checks: [HeadCheck]
    // True when GitHub has more checks than the read takes, or when Bifrost can't read a check or
    // the list of checks.
    package var cut: Bool
    // True when the checks are of the head commit of the PR.
    package var onHead: Bool
    // The test merge, which an approval asks for as well (ApproveGuard.refusal(of:)). It isn't part
    // of the verdict, as a CI round can only act on the head.
    package var testMerge: TestMerge
    // When the PR last got another target branch, or nil when it never did.
    package var targetChanged: Date?

    package init(
        rollup: Rollup = .unread, checks: [HeadCheck] = [], cut: Bool = false, onHead: Bool = false,
        testMerge: TestMerge = .unread, targetChanged: Date? = nil
    ) {
        self.rollup = rollup
        self.checks = checks
        self.cut = cut
        self.onHead = onHead
        self.testMerge = testMerge
        self.targetChanged = targetChanged
    }

    // GitHub has more checks than it gives in one page. A list that's cut because Bifrost couldn't
    // read a part of it is shorter.
    package var hasTooMany: Bool { cut && checks.count >= PollQuery.mineChecksLimit }

    // GitHub gives null for the checks both when there are none and when it couldn't get them, and
    // only an error next to it tells those apart.
    mutating func doubt() {
        if rollup == .absent { rollup = .unread }
    }

    // The checks of the head that began before the PR got the target it has now. They may have
    // tested the changes against the old one. A check with no time isn't one of them.
    package var beforeTarget: [HeadCheck] {
        guard onHead, let targetChanged else { return [] }
        return checks.filter { check in check.began.map { $0 < targetChanged } == true }
    }

    // The one answer to how the checks of the head are. The combined result decides it, as GitHub
    // can still list an old failure next to a pass, and the list then adds what it knows: a check
    // that's still going makes a pass or a failure running, and a failure needs the whole list, so
    // nothing acts on a part of it.
    package var verdict: HeadVerdict {
        guard onHead else { return .unread }
        let goesOn = checks.contains { $0.outcome == .running }
        switch rollup {
        case .passed: return goesOn ? .running : .passed
        case .running: return .running
        case .failing where cut: return .unread
        case .failing: return goesOn ? .running : .failing(failedJobs)
        case .absent: return .noChecks
        case .unread: return .unread
        }
    }

    // The jobs of GitHub Actions that failed in a way that a CI round can act on, in the order of
    // their job IDs, each job one time.
    package var failedJobs: [HeadCheck] {
        var seen: Set<JobID> = []
        return checks.compactMap { check -> (job: JobID, check: HeadCheck)? in
            guard let job = check.job, case .failed(let conclusion) = check.outcome,
                Self.jobFailures.contains(conclusion)
            else { return nil }
            return (job, check)
        }
        .sorted { $0.job < $1.job }
        .filter { seen.insert($0.job).inserted }
        .map(\.check)
    }

    // The job IDs of failedJobs: the key of one failure of the head.
    package var jobKey: [JobID] { failedJobs.compactMap(\.job) }

    // The failed checks that are not jobs of GitHub Actions: Bifrost shows only their state.
    package var others: [HeadCheck] {
        checks.filter { $0.isFailed && $0.job == nil }
    }
}

// The fresh read of the head of a PR (HeadQueries): the values that a conflict or CI round checks
// before it acts, and before the push.
package struct HeadRead: Sendable, Equatable {
    package var state: PRLifecycle
    // The login of the author, or empty when GitHub gave none (a deleted user).
    package var author: String
    package var isFork: Bool
    package var headRef: String
    package var head: CommitID
    package var baseRef: String
    package var base: CommitID?
    package var defaultBranch: String
    // nil when GitHub gave no known merge state.
    package var mergeable: Mergeable?
    package var checks: HeadChecks

    package init(
        state: PRLifecycle = .open, author: String, isFork: Bool = false,
        headRef: String = "feature", head: CommitID, baseRef: String = "main",
        base: CommitID? = nil, defaultBranch: String = "main", mergeable: Mergeable? = nil,
        checks: HeadChecks = HeadChecks()
    ) {
        self.state = state
        self.author = author
        self.isFork = isFork
        self.headRef = headRef
        self.head = head
        self.baseRef = baseRef
        self.base = base
        self.defaultBranch = defaultBranch
        self.mergeable = mergeable
        self.checks = checks
    }
}

// The pull request as GitHub has it now, for the review window (OpenPRReader).
package struct PRHead: Sendable, Equatable {
    package var read: HeadRead
    package var merged: PRNow.Merged
    // nil: GitHub didn't say, or said something Bifrost doesn't know.
    package var status: MergeStatus?
    package var decision: ReviewDecision?
    // The branch is behind and you may update it, and whether the target has a merge queue. nil:
    // GitHub didn't say.
    package var canUpdate: Bool?
    package var hasQueue: Bool?
    // GitHub gave an error next to the answer, so what's missing in it isn't known to be missing.
    package var isPart: Bool
    // GitHub's number for the repository, which stays when it gets another name.
    package var repository: Int?
    // How many files it changes.
    package var files: Int?
    // The newest commit of the branch it goes into, unlike the one that's kept with the pull
    // request (HeadRead.base). nil: the branch is gone, or GitHub didn't say.
    package var tip: CommitID?

    package init(
        read: HeadRead, merged: PRNow.Merged = .no, status: MergeStatus? = nil,
        decision: ReviewDecision? = nil, canUpdate: Bool? = nil, hasQueue: Bool? = nil,
        isPart: Bool = false, repository: Int? = nil, files: Int? = nil, tip: CommitID? = nil
    ) {
        self.read = read
        self.merged = merged
        self.status = status
        self.decision = decision
        self.canUpdate = canUpdate
        self.hasQueue = hasQueue
        self.isPart = isPart
        self.repository = repository
        self.files = files
        self.tip = tip
    }
}

// The decoded answer of the fresh read, with what goes to the log.
package struct HeadAnswer: Sendable, Equatable {
    package var read: HeadRead
    // The GraphQL errors next to the data, each one time.
    package var errors: [String]
    // The fields that GitHub left out or gave in a form that Bifrost can't read.
    package var faults: [WireFault]

    // Reads the output of gh. GitHub can give data and errors together, as in a poll: the read
    // then keeps the data, so an error on one check field does not stop each round. This is safe
    // for the push target. A read needs a known state, a full head commit and the fork flag, else
    // it fails. A missing head branch gives no PushTarget, and a missing base branch or default
    // branch makes PushPlan.targetRefusal refuse the push. Thus a field that an error left out
    // never sends a push to another branch or to a fork. With no such PR, an answer with errors
    // is the refusal of GitHub, and an answer with no errors is a bad answer.
    package static func decode(_ data: Data) -> Result<HeadAnswer, GitHubError> {
        guard let wire = try? JSONDecoder().decode(HeadWire.self, from: data) else {
            return .failure(.badAnswer)
        }
        let errors = PollAnswer.messages(wire.errors ?? [])
        guard let node = wire.data?.repository?.pullRequest,
            let state = node.state.flatMap(PRLifecycle.init(rawValue:)),
            let head = node.pull.headRefOid.flatMap(CommitID.init),
            let isFork = node.pull.isCrossRepository
        else { return .failure(errors.first.map(GitHubError.refused) ?? .badAnswer) }
        var faults = WireFaults()
        var read = HeadRead(
            state: state, author: node.pull.author?.login ?? "", isFork: isFork,
            headRef: node.pull.headRefName ?? "", head: head, baseRef: node.pull.baseRefName ?? "",
            base: node.pull.baseRefOid.flatMap(CommitID.init),
            defaultBranch: node.repository?.defaultBranchRef?.name ?? "",
            mergeable: node.pull.mergeState(&faults),
            checks: node.pull.headChecks(&faults))
        if !errors.isEmpty { read.checks.doubt() }
        if read.base == nil { faults.add(.baseRefOid) }
        if node.pull.headRefName == nil { faults.add(.headRefName) }
        if node.pull.baseRefName == nil { faults.add(.baseRefName) }
        if node.repository?.defaultBranchRef?.name == nil { faults.add(.defaultBranch) }
        return .success(HeadAnswer(read: read, errors: errors, faults: faults.sorted))
    }
}

// The JSON of the fresh read. The PR fields that the poll also reads decode as in the poll.
private struct HeadWire: Decodable {
    struct Body: Decodable {
        struct Repository: Decodable { var pullRequest: Pull? }
        var repository: Repository?

        init(from decoder: any Decoder) throws {
            repository = try decoder.container(keyedBy: AnyKey.self).lenient("repository")
        }
    }

    // The fields of the poll, and the two fields that only the fresh read has.
    struct Pull: Decodable {
        struct DefaultBranch: Decodable {
            struct Ref: Decodable { var name: String? }
            var defaultBranchRef: Ref?
        }
        var pull: PullRequestWire
        var state: String?
        var repository: DefaultBranch?

        init(from decoder: any Decoder) throws {
            pull = try PullRequestWire(from: decoder)
            let fields = try decoder.container(keyedBy: AnyKey.self)
            state = fields.lenient("state")
            repository = fields.lenient("repository")
        }
    }

    var data: Body?
    var errors: [PollWire.Failure]?
}
