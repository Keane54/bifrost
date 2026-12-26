// What Re-run failed starts, and what became of it (RerunFlow): the workflows whose jobs failed,
// each with one result of its own.
import BifrostFoundation
import Foundation

// A run of a workflow of GitHub Actions as it is now.
package struct RunRead: Sendable, Equatable {
    package var name: String
    // How often it has gone. A re-run adds one.
    package var attempt: Int
    // Only one that's done can go again.
    package var isDone: Bool

    package init(name: String, attempt: Int = 1, isDone: Bool = true) {
        self.name = name
        self.attempt = attempt
        self.isDone = isDone
    }

    static func decode(_ data: Data) -> RunRead? {
        guard let run = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object,
            case .int(let attempt)? = run["run_attempt"], let status = run["status"]?.string
        else { return nil }
        // A run whose workflow file is broken has no name but a path.
        let name = [run["name"], run["path"]].compactMap { $0?.string }.first { !$0.isEmpty }
        return RunRead(name: name ?? "Workflow", attempt: attempt, isDone: status == "completed")
    }
}

package struct RerunOffer: Sendable, Equatable {
    package struct Run: Sendable, Equatable, Identifiable {
        package let id: RunID
        package var name: String
        // Its jobs that failed. One that went again has other IDs.
        package var jobs: [JobID]

        package init(id: RunID, name: String, jobs: [JobID]) {
            self.id = id
            self.name = name
            self.jobs = jobs
        }
    }

    // The commit whose checks they are.
    package var head: CommitID
    package var runs: [Run]

    package init(head: CommitID, runs: [Run]) {
        self.head = head
        self.runs = runs
    }

    // The failed jobs of each run, in the order of the runs.
    package static func jobs(_ checks: HeadChecks) -> [(run: RunID, jobs: [JobID])] {
        var all: [RunID: [JobID]] = [:]
        for check in checks.failedJobs {
            if case .actions(let job, let run) = check.source { all[run, default: []].append(job) }
        }
        return all.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}

package struct RerunResult: Sendable, Equatable {
    // Why nothing was sent.
    package enum Hold: Sendable, Equatable {
        case switchedOff, busy, changed
        case failed(GitHubError)

        package var message: String {
            switch self {
            case .switchedOff: "Re-running checks is off in this version."
            case .busy: "Huginn is working on this pull request. Try again after that."
            case .changed: "The checks have changed. Check them again first."
            case .failed(let error): "Couldn\u{2019}t load the checks. \(error.message)"
            }
        }
    }

    package enum Why: Sendable, Equatable {
        // Another job of it still goes.
        case running
        // The one before it is in doubt.
        case stopped
        case failed(GitHubError)
    }

    package enum State: Sendable, Equatable {
        case started
        case notStarted(Why)
        // It was sent, and nobody knows whether GitHub has it.
        case unsure
    }

    package var offer: RerunOffer
    package var hold: Hold?
    // None: it's still to be sent.
    package var states: [RunID: State] = [:]

    package init(offer: RerunOffer, hold: Hold? = nil, states: [RunID: State] = [:]) {
        self.offer = offer
        self.hold = hold
        self.states = states
    }
}
