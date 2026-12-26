// Re-run failed in Checks (docs/behaviour/review-window.md, "Checks"), apart from how it looks:
// what it would start, and what became of each workflow. When it may go is all in RerunFlow.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class RerunModel {
    // What the names are read for. The others that still run are in it, as a run is only done, and
    // can only go again, once they are too. The jobs are as well, as each attempt has its own.
    struct Failure: Hashable {
        var runs: [RunID]
        var jobs: [JobID]
        var running: Int
    }

    // GitHub closes a workflow a little after its last job. How long to wait before each new look
    // at one that's still open by then, and after the last of these nothing looks any more.
    nonisolated static let waits = [5, 10, 20, 40].map { Duration.seconds($0) }

    struct Line: Equatable, Identifiable {
        enum State: Equatable {
            case waiting, starting, started, notStarted, unsure
        }
        let id: RunID
        var name: String
        var state: State
        var detail: String?
    }

    private var known: [RunID: RunRead] = [:]
    // The names couldn't be read.
    package private(set) var couldntLoad = false
    private var asked: Failure?
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    @ObservationIgnored private let clock: any Clock<Duration>

    init(
        links: ReviewPageLinks, files: FilesPage, facts: PRFacts, clock: any Clock<Duration>
    ) {
        self.links = links
        self.files = files
        self.facts = facts
        self.clock = clock
    }

    // Another pull request is open, or none.
    func clear() {
        known = [:]
        couldntLoad = false
        asked = nil
    }

    private var flow: RerunFlow? { links.rerunner?() }
    private var checks: HeadRead? {
        guard let read = facts.head?.value?.read, read.checks.onHead else { return nil }
        return read
    }
    private var jobs: [(run: RunID, jobs: [JobID])] {
        checks.map { RerunOffer.jobs($0.checks) } ?? []
    }

    // The runs with a job that's going now, so whatever was read of one before, it isn't done.
    private var going: Set<RunID> {
        Set(
            (checks?.checks.checks ?? []).compactMap { check in
                guard check.outcome == .running, case .actions(_, let run) = check.source
                else { return nil }
                return run
            })
    }

    // Not in a version that doesn't write to GitHub, and not without a failed job of GitHub
    // Actions.
    package var isOffered: Bool { flow != nil && !jobs.isEmpty }

    var failure: Failure? {
        guard isOffered else { return nil }
        return Failure(
            runs: jobs.map(\.run), jobs: jobs.flatMap(\.jobs),
            running: checks?.checks.checks.count { $0.outcome == .running } ?? 0)
    }

    // Reads the workflows, once for each failure.
    package func look(again: Bool = false) async {
        guard let pr = files.pr, let flow, let failure, again || asked != failure else { return }
        // One that has been started again since is another attempt.
        let (going, before) = (going, Set(asked?.jobs ?? []))
        for (run, jobs) in jobs where going.contains(run) || !before.isSuperset(of: jobs) {
            known[run] = nil
        }
        asked = failure
        couldntLoad = false
        for run in failure.runs where known[run]?.isDone != true {
            do {
                let read = try await flow.read(run, of: pr)
                guard asked == failure else { return }
                known[run] = read
            } catch {
                guard !Task.isCancelled, asked == failure else { return }
                couldntLoad = true
            }
        }
    }

    // Every check is done, and GitHub still has one of these workflows as running.
    var unsettled: Failure? {
        guard let failure, failure.running == 0,
            failure.runs.contains(where: { known[$0]?.isDone == false })
        else { return nil }
        return failure
    }

    // Reads those again a few times, as no poll says when GitHub has closed them. It's only for
    // while Checks shows, and the view cancels it after that.
    func settle() async {
        guard let pr = files.pr, let flow, let unsettled else { return }
        for wait in Self.waits {
            try? await clock.sleep(for: wait)
            for run in unsettled.runs where known[run]?.isDone == false {
                guard isStill(unsettled, pr) else { return }
                let read = try? await flow.read(run, of: pr)
                guard isStill(unsettled, pr) else { return }
                if let read, read.isDone { known[run] = read }
            }
            guard isStill(unsettled, pr) else { return }
        }
    }

    private func isStill(_ failure: Failure, _ pr: PRKey) -> Bool {
        !Task.isCancelled && files.pr == pr && unsettled == failure
    }

    // What a press starts now. nil: nothing can go, or its workflows aren't known yet.
    package var offer: RerunOffer? {
        guard let checks, facts.isHeadNew else { return nil }
        let gone = Set(lines.filter { $0.state == .started }.map(\.id))
        let jobs = jobs.filter { !gone.contains($0.run) }
        // All of them are named before any of them starts.
        guard jobs.allSatisfy({ known[$0.run] != nil }) else { return nil }
        let going = going
        let runs = jobs.compactMap { run, jobs in
            known[run].flatMap {
                $0.isDone && !going.contains(run)
                    ? RerunOffer.Run(id: run, name: $0.name, jobs: jobs) : nil
            }
        }
        return runs.isEmpty ? nil : RerunOffer(head: checks.head, runs: runs)
    }

    package var canPress: Bool {
        guard let pr = files.pr, let flow else { return false }
        return offer != nil && !flow.running.contains(pr) && !flow.isInDoubt(pr)
    }

    // What a press does, or why it can't. nil: the lines say it.
    package var note: String? {
        if let pr = files.pr, let flow, flow.running.contains(pr) || flow.isInDoubt(pr) {
            return nil
        }
        if couldntLoad { return "Couldn\u{2019}t load the workflows" }
        if let offer {
            let names = MergeNeed.joined(offer.runs.map { withoutHiddenCharacters($0.name) })
            return "Re-runs \(names) and dependent jobs"
        }
        let left = jobs.filter { job in !lines.contains { $0.id == job.run } }
        if left.isEmpty { return nil }
        guard left.allSatisfy({ known[$0.run] != nil }) else {
            return "Loading the workflows\u{2026}"
        }
        return "Other jobs are still running"
    }

    package func press(click: UserClick) async {
        guard let pr = files.pr, let flow, canPress, let offer else { return }
        await flow.rerun(pr, offer, click: click)
        // What's up is old then.
        if files.pr == pr, flow.results[pr]?.hold == .changed { facts.read() }
    }

    // MARK: - What became of it

    // The last press, for as long as it's about the checks that are up.
    private var result: RerunResult? {
        guard let pr = files.pr, let result = flow?.results[pr],
            result.offer.head == checks?.head
        else { return nil }
        return result
    }

    // Why nothing went at all.
    package var hold: String? {
        guard let result, let hold = result.hold else { return nil }
        let failed = Set(jobs.flatMap(\.jobs))
        return Set(result.offer.runs.flatMap(\.jobs)).isSubset(of: failed) ? hold.message : nil
    }

    // One line for each workflow. It goes once its old jobs aren't listed any more, as the new
    // ones say how it is from then on.
    var lines: [Line] {
        guard let pr = files.pr, let result, result.hold == nil else { return [] }
        let isRunning = flow?.running.contains(pr) == true
        let failed = Set(jobs.flatMap(\.jobs))
        let next = result.offer.runs.first { result.states[$0.id] == nil }?.id
        return result.offer.runs.compactMap { run in
            let state = result.states[run.id]
            guard state == .unsure || !failed.isDisjoint(with: run.jobs) else { return nil }
            var line = Line(
                id: run.id, name: withoutHiddenCharacters(run.name), state: .waiting)
            switch state {
            case nil:
                guard isRunning else { return nil }
                line.state = run.id == next ? .starting : .waiting
            case .started: line.state = .started
            case .unsure:
                line.state = .unsure
                line.detail = "GitHub didn\u{2019}t answer. Nothing is sent again."
            case .notStarted(let why):
                line.state = .notStarted
                line.detail =
                    switch why {
                    case .running: "Other jobs are still running"
                    case .stopped: nil
                    case .failed(let error): error.message
                    }
            }
            return line
        }
    }
}
