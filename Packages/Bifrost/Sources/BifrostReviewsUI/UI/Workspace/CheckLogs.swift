// Why the failed checks of the open pull request failed (docs/behaviour/review-window.md,
// "Checks"): the logs that have been read, which ones are open, and how much of each is up. It's
// all in memory, and it goes when you open another pull request or close the window.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class CheckLogs {
    package enum Reading: Equatable {
        case loading
        case read(CheckLog)
        // It couldn't be, and why when that's known.
        case failed(String?)
    }

    // So many open by themselves. The rest is read once you open it.
    static let mostAtOnce = 3

    package private(set) var logs: [JobID: Reading] = [:]
    // The ones that are open or folded, and how much more of a log you've asked for.
    private var folds: [JobID: Bool] = [:]
    private var extra: [JobID: Int] = [:]
    // The first ones, which are read without a click.
    @ObservationIgnored private var first: Set<JobID> = []
    // Checks is what you're looking at.
    @ObservationIgnored var isInSight: () -> Bool = { false }
    // The ones that have been read a second time for the files.
    @ObservationIgnored private var placed: Set<JobID> = []
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    // The reads that run. A test waits for them.
    @ObservationIgnored package private(set) var reads: [JobID: Task<Void, Never>] = [:]

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts) {
        self.links = links
        self.files = files
        self.facts = facts
    }

    // Another pull request is open, or none.
    func clear() {
        reads.values.forEach { $0.cancel() }
        reads = [:]
        logs = [:]
        folds = [:]
        extra = [:]
        first = []
        placed = []
    }

    // The failed jobs of GitHub Actions, as they're listed. Only those have a log to read.
    package var jobs: [JobID] {
        guard let checks = facts.head?.value?.read.checks, checks.onHead else { return [] }
        return PRText.sorted(checks.checks).filter(\.isFailed).compactMap(\.job)
    }

    package func isOpen(_ job: JobID) -> Bool { folds[job] ?? false }

    package func fold(_ job: JobID) {
        folds[job] = !isOpen(job)
        look()
    }

    // Reads the first ones and the ones that are open, unless they have been. A re-run has jobs of
    // its own, so a log is never read twice, and the ones that aren't listed any more go. One that
    // has opened stays open until you fold it, also when another check fails that's listed before
    // it.
    package func look() {
        let jobs = jobs
        for job in Set(logs.keys).subtracting(jobs) {
            reads.removeValue(forKey: job)?.cancel()
            logs[job] = nil
        }
        let new = jobs.filter { folds[$0] == nil && !first.contains($0) }
        first.formUnion(new.prefix(max(0, Self.mostAtOnce - (jobs.count - new.count))))
        for job in jobs where logs[job] == nil && (isOpen(job) || first.contains(job)) {
            read(job)
        }
    }

    // The repository's files are here now, so what a log says can be placed in them. That takes
    // another read, and one that still doesn't know them then never will.
    package func place() {
        guard files.changes == .shown else { return }
        for case (let job, .read(let log)) in logs where log.text != nil && !log.knewFiles {
            if reads[job] == nil, placed.insert(job).inserted { read(job) }
        }
    }

    package func read(_ job: JobID) {
        guard let pr = files.pr, reads[job] == nil else { return }
        // One that's up stays until the other is there.
        let before = logs[job]
        if case .read? = before {} else { logs[job] = .loading }
        reads[job] = Task { [links] in
            let reading: Reading
            do {
                reading = .read(try await links.checkLog(pr, job))
            } catch {
                reading = .failed(PRFacts.reason(error))
            }
            guard !Task.isCancelled else { return }
            reads[job] = nil
            if case .failed = reading, case .read? = before {
                placed.remove(job)
                return
            }
            logs[job] = reading
            // One that opened under your eyes would push down whatever is under it.
            if folds[job] == nil { folds[job] = !isInSight() }
            // The files can have come while it was being read.
            place()
        }
    }

    // MARK: - The lines

    package func shown(_ job: JobID, _ text: LogText) -> Range<Int> {
        text.shown(more: extra[job] ?? 0)
    }

    package func showMore(_ job: JobID) { extra[job, default: 0] += LogText.more }

    package func copy(_ job: JobID, _ text: LogText) {
        links.copy(text.lines[shown(job, text)].joined(separator: "\n"))
    }

    // MARK: - The file

    package enum Place: Equatable {
        case here(String, line: Int?)
        // The pull request doesn't change it.
        case elsewhere
        // The files aren't here yet, or it's only some of them that are up.
        case notKnown
    }

    package func place(_ reason: FailureReason) -> Place {
        guard let path = reason.file, files.changes == .shown else { return .notKnown }
        // Also one that Hide Viewed or the filter leaves out now.
        if files.allRows.contains(where: { $0.file.path == path }) {
            return .here(path, line: reason.line)
        }
        return files.comparison?.scope == .all ? .elsewhere : .notKnown
    }
}

extension ReviewPage {
    // Goes to the line in the code. false: its file isn't there.
    @discardableResult
    package func showInFiles(_ reason: FailureReason) -> Bool {
        guard case .here(let path, let line) = logs.place(reason) else { return false }
        section = .files
        if files.row(path) == nil { files.showAll() }
        if let line {
            files.go(to: FindingPlace(path: path, line: line, side: .right), takesFocus: true)
        } else {
            files.go(to: path)
        }
        return true
    }
}
