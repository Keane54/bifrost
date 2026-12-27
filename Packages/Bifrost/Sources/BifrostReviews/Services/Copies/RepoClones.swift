// Bifrost's own clone of each repository (docs/behaviour/reviews.md, "Clones and trust").
//
// - A clone is a partial clone with no checkout (GitCommand.clone), in lower case. It goes to a
//   new temporary folder first (<clone>~cloning-<random>) and moves to its place only when git
//   ends well, so a stop half way never leaves a folder that looks like a clone. Each clone has
//   its own temporary folder, so no two gits ever write into one folder; a clone removes the
//   temporary folders of its repository that an earlier run left. One worker (SerialWork) runs
//   the clones and the removals one at a time, in the order of the calls. A second call for a
//   clone that runs or waits waits for the same clone, and one that nobody waits for any more when
//   its turn comes isn't made. progress says how far each one is, and git is asked once more when
//   it fails.
// - cancelClones() stops each clone: git gets SIGTERM, then SIGKILL at the end of its grace, and
//   the call ends when each git ended and its temporary folder went. A stopped clone is no
//   failure. Reviews calls it at a turn-off and at a quit, so no git outlives Reviews.
// - A failed clone logs one line, and the repository counts as failed for retryAfter on the
//   clock (failedRecently). The set-up skips it until then; a click on Review tries at once.
// - One that's made before anybody needs it (cloneAhead) ends as soon as somebody wants another.
import BifrostFoundation
import Foundation
import OSLog
import Observation
import Synchronization

// A clone that somebody waits for.
@MainActor
private final class WantedClone {
    var waiters: [UUID: CheckedContinuation<Result<Void, RepoError>, Never>] = [:]
    var hasStarted = false
    // Nobody needs it yet, so it's in nobody's way.
    var isAhead = false
    // Its git, from when it runs.
    var git: Task<Result<Void, RepoError>, Never>?
}

@MainActor
@Observable
package final class RepoClones {
    // The wait after a failed clone before the set-up tries that clone again.
    package static let retryAfter = Duration.seconds(3600)
    static let maintainAfter = Duration.seconds(24 * 3600)

    private let layout: ReviewsLayout
    private let git: RepoGit
    private let cloneAddress: @Sendable (RepoName) -> URL
    private let timeline: Timeline
    private let log: any ReviewsLog
    private let folders: RepoFolders
    private let saved: SavedCopies
    // The one worker of the clones and the removals.
    private let work = SerialWork()
    // The clone of each repository that runs now or waits for its turn.
    private var wanted: [RepoName: WantedClone] = [:]
    // How far each clone is that runs now or waits for its turn.
    package private(set) var progress: [RepoName: CloneProgress] = [:]
    // The time of the last failed clone of each repository, on the timeline. A clone that works
    // clears it.
    private var failures: [RepoName: Duration] = [:]
    // The clones in which git forgets nothing by itself (GitExpiry). An earlier Bifrost made clones
    // without those settings, so each clone gets them once in each run.
    private var keepsForGood: Set<RepoName> = []
    // When git last tidied each clone, on the timeline, and the git that does it now.
    private var maintained: [RepoName: Duration] = [:]
    private var isMaintaining = false
    // Whether one may be made before anybody needs it.
    private var clonesAhead = true
    private var maintenance: Task<ExecResult, Never>?

    private static let logger = Logger(bifrost: "reviews")

    init(
        layout: ReviewsLayout, git: RepoGit, cloneAddress: @escaping @Sendable (RepoName) -> URL,
        clock: any Clock<Duration>, log: any ReviewsLog, folders: RepoFolders, saved: SavedCopies
    ) {
        self.layout = layout
        self.git = git
        self.cloneAddress = cloneAddress
        timeline = Timeline(clock)
        self.log = log
        self.folders = folders
        self.saved = saved
    }

    // The source of the clone of the repository: the only address that the push of a fix goes
    // to.
    package func address(of repo: RepoName) -> URL { cloneAddress(repo) }

    // True when the clone of the repository is in its place: its .git folder is there.
    package func hasClone(_ repo: RepoName) async -> Bool {
        let (folders, path) = (folders, layout.clone(repo).plainPath + "/.git")
        return await BlockingExecutor.run { folders.isFolder(path) }
    }

    // Who git commits as in each clone, "Name <address>", or "" where it has no name or address.
    // Each clone is asked, as an includeIf of the user's can give one another name than their home
    // folder has. A clone that git can't read isn't in it.
    package func identities() async -> [RepoName: String] {
        let (folders, layout) = (folders, layout)
        let repos = await BlockingExecutor.run {
            ((try? folders.clones()) ?? []).filter {
                folders.isFolder(layout.clone($0).plainPath + "/.git")
            }
        }
        var identities: [RepoName: String] = [:]
        for repo in repos {
            let answer = await git.run(.identity, in: .clone(repo))
            if answer.succeeded {
                // The time of now comes after the address.
                let end = answer.stdout.lastIndex(of: ">")
                identities[repo] = end.map { String(answer.stdout[...$0]) }
            } else if answer.gitReason == RepoGit.noIdentity {
                identities[repo] = ""
            }
        }
        return identities
    }

    // True for retryAfter after a failed clone of the repository.
    package func failedRecently(_ repo: RepoName) -> Bool {
        guard let failed = failures[repo] else { return false }
        return timeline.now() - failed < Self.retryAfter
    }

    // Make the clone of the repository when it's missing. Everybody who asks for the same one waits
    // for the same git. The clones and the removals run one at a time, in the order of the calls.
    // A caller that's cancelled before the clone's turn leaves, and one that nobody waits for any
    // more isn't made. One that runs goes on until it's done or cancelClone stops it.
    package func ensureClone(_ repo: RepoName) async throws(RepoError) {
        stopMaintenance()
        stopAhead(but: repo)
        try await clone(repo, isAhead: false)
    }

    // The clone of a repository that somebody may open next, which is only made while nobody waits
    // for another one. One that ends for that is no failure.
    package func cloneAhead(_ repo: RepoName) async throws(RepoError) {
        try await clone(repo, isAhead: true)
    }

    // One that failed waits its hour, as in the set-up.
    package func canCloneAhead(_ repo: RepoName) -> Bool {
        clonesAhead && wanted.isEmpty && !failedRecently(repo)
    }

    private func stopAhead(but repo: RepoName? = nil) {
        for (other, clone) in wanted where clone.isAhead && other != repo {
            clone.git?.cancel()
            end(clone, of: other, .failure(.cancelled))
        }
    }

    private func clone(_ repo: RepoName, isAhead: Bool) async throws(RepoError) {
        let clone: WantedClone
        if let wanted = wanted[repo] {
            clone = wanted
            if !isAhead { clone.isAhead = false }
        } else {
            clone = WantedClone()
            clone.isAhead = isAhead
            wanted[repo] = clone
            progress[repo] = .waiting
            work.add { [weak self] in await self?.make(clone, of: repo) }
        }
        let id = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { clone.waiters[id] = $0 }
        } onCancel: {
            Task { @MainActor in self.leave(clone, of: repo, id) }
        }
        try result.get()
    }

    private func leave(_ clone: WantedClone, of repo: RepoName, _ id: UUID) {
        guard !clone.hasStarted, let waiter = clone.waiters.removeValue(forKey: id) else { return }
        if clone.waiters.isEmpty, wanted[repo] === clone {
            wanted[repo] = nil
            progress[repo] = nil
        }
        waiter.resume(returning: .failure(.cancelled))
    }

    // The clone's turn. Once it's cancelled it isn't the wanted one any more, and whoever waited
    // has their answer.
    private func make(_ clone: WantedClone, of repo: RepoName) async {
        guard wanted[repo] === clone else { return }
        clone.hasStarted = true
        progress[repo] = .starting
        guard await clearBrokenClone(repo) else {
            let text =
                "Bifrost didn't copy \(repo) again, because there are files it can't check "
                + "in \(layout.clone(repo).plainPath)."
            guard wanted[repo] === clone else { return }
            record(repo, .failure(.git(text)))
            end(clone, of: repo, .failure(.git(text)))
            return
        }
        guard wanted[repo] === clone else { return }
        // Only the newest figure counts, and they show in the order git gave them.
        let (figures, say) = AsyncStream.makeStream(
            of: CloneProgress.self, bufferingPolicy: .bufferingNewest(1))
        let showing = Task {
            for await figure in figures where wanted[repo] === clone { progress[repo] = figure }
        }
        let (git, folders, layout) = (git, folders, layout)
        let address = cloneAddress(repo)
        let priority: QualityOfService? = clone.isAhead ? .utility : nil
        let running = Task {
            await Self.makeClone(
                repo, from: address, git: git, priority, folders: folders, layout: layout
            ) { say.yield($0) }
        }
        clone.git = running
        let result = await running.value
        say.finish()
        await showing.value
        guard wanted[repo] === clone else { return }
        record(repo, result)
        if case .success = result { await keepForGood(repo) }
        end(clone, of: repo, result)
    }

    // Everybody who waits gets the result. After this a new call makes a new clone.
    private func end(_ clone: WantedClone, of repo: RepoName, _ result: Result<Void, RepoError>) {
        guard wanted[repo] === clone else { return }
        wanted[repo] = nil
        progress[repo] = nil
        for waiter in clone.waiters.values { waiter.resume(returning: result) }
        clone.waiters = [:]
    }

    // Somebody pressed Cancel. It ends the clone that runs for everybody who waits for it, and its
    // folder goes. The set-up leaves the repository alone for a while, as after a failure, or the
    // next poll would bring the clone straight back.
    package func cancelClone(_ repo: RepoName) {
        guard let clone = wanted[repo], clone.hasStarted else { return }
        failures[repo] = timeline.now()
        clone.git?.cancel()
        end(clone, of: repo, .failure(.cancelled))
    }

    // True when nothing is in the way of a new clone. A folder with no .git folder is a clone that
    // got damaged, and its copies can still hold work, so they go to the saved ones first.
    private func clearBrokenClone(_ repo: RepoName) async -> Bool {
        let (folders, clone) = (folders, layout.clone(repo).plainPath)
        let isBroken = await BlockingExecutor.run {
            folders.exists(clone) && !folders.isLink(clone) && !folders.isFolder(clone + "/.git")
        }
        guard isBroken else { return true }
        return await saved.clearCopies(of: repo, busy: [])
    }

    // Without these settings git forgets an amended commit after a month, and the commits of a copy
    // that you deleted yourself after three. A round goes on when they can't be saved.
    private func keepForGood(_ repo: RepoName) async {
        guard !keepsForGood.contains(repo) else { return }
        for expiry in GitExpiry.allCases {
            let result = await git.run(.neverExpire(expiry), in: .clone(repo))
            guard result.succeeded else {
                Self.logger.error("\(result.gitReason, privacy: .private)")
                return
            }
        }
        keepsForGood.insert(repo)
    }

    // Let git tidy the next clone that it hasn't tidied for a day, as Bifrost's other commands
    // never start that (RepoGit.config). A clone that somebody asks for, a removal and a stop all
    // end it.
    package func maintain() {
        guard !isMaintaining, wanted.isEmpty else { return }
        isMaintaining = true
        work.add { [weak self] in await self?.maintainNext() }
    }

    private func maintainNext() async {
        let folders = folders
        let clones = await BlockingExecutor.run { (try? folders.clones()) ?? [] }
        for repo in clones where isMaintaining {
            if let last = maintained[repo], timeline.now() - last < Self.maintainAfter { continue }
            guard await hasClone(repo), isMaintaining else { continue }
            // A clone from an older Bifrost may not have these yet, and without them the tidying
            // drops commits.
            await keepForGood(repo)
            guard keepsForGood.contains(repo), isMaintaining else { continue }
            let running = Task { [git] in await git.run(.maintain, in: .clone(repo)) }
            maintenance = running
            let result = await running.value
            maintenance = nil
            guard isMaintaining else { return }
            maintained[repo] = timeline.now()
            if !result.succeeded {
                Self.logger.error("\(result.gitReason, privacy: .private)")
            }
            break
        }
        isMaintaining = false
    }

    // Wait until the work so far has ended. A test uses it.
    func idle() async { await work.idle() }

    private func stopMaintenance() {
        isMaintaining = false
        maintenance?.cancel()
    }

    // Stop each clone that runs or waits, and the delete of a finished copy. The call ends when
    // each git ended (SIGTERM, then SIGKILL at the end of its grace) and each temporary folder of a
    // stopped clone went. A stopped clone counts as no failure, and the next start goes on with the
    // copy.
    package func cancelClones() async {
        stopMaintenance()
        for (repo, clone) in wanted {
            clone.git?.cancel()
            end(clone, of: repo, .failure(.cancelled))
        }
        await saved.stop()
        await work.idle()
    }

    // Remove each clone with its worktrees and input folders. Each copy first goes the way of a
    // finished one, so work in it ends up with the saved copies, and a clone stays when there's
    // something saved from it or anything Bifrost can't tell (SavedCopies.clearClone). One that
    // fails doesn't stop the others. The result is the clones that stay. busy: the PRs whose
    // session may still run, so their clones stay. The removal waits for the clone that runs, and a
    // later clone waits for the removal. None is made ahead any more until the next start, or
    // they'd all be back at once. Each folder first moves to <name>~deleting and gets one more look
    // there, so a removal that stops half way never leaves a folder that looks like a clone.
    func removeAll(busy: Set<PRKey>) async throws(RepoError) -> KeptClones {
        let (folders, saved) = (folders, saved)
        failures = [:]
        keepsForGood = []
        clonesAhead = false
        stopMaintenance()
        stopAhead()
        let removal = await work.run { () -> Result<KeptClones, FileError> in
            let all: [RepoName]
            do throws(FileError) {
                all = try await BlockingExecutor.run { () throws(FileError) in
                    try folders.clones()
                }
            } catch {
                return .failure(error)
            }
            var kept = KeptClones()
            // One after the other, so nothing has long to land in a clone after its look.
            for repo in all {
                do throws(FileError) {
                    switch await saved.clearClone(repo, busy: busy) {
                    case .clear:
                        if try await !saved.removeClone(repo) { kept.repos.append(repo) }
                    case .holdsWork: kept.repos.append(repo)
                    case .unreadable: kept.unreadable.append(repo)
                    }
                } catch {
                    kept.failure = kept.failure ?? error
                }
            }
            do throws(FileError) {
                try await saved.removeLeftovers()
            } catch {
                kept.failure = kept.failure ?? error
            }
            return .success(kept)
        }
        switch removal {
        case .success(let kept): return kept
        case .failure(let failure): throw .files(failure)
        }
    }

    // MARK: - The steps

    // Keep the result of a clone: a failure logs one line for the first failure of a row of
    // failures and starts the wait; a clone that works ends the row, and the log hears of each one,
    // as the failure can be of an earlier run.
    private func record(_ repo: RepoName, _ result: Result<Void, RepoError>) {
        switch result {
        case .success:
            if failures.removeValue(forKey: repo) != nil { log.record(.clonedAgain(repo)) }
            log.worked(.cloning(repo))
        case .failure(.cancelled):
            break
        case .failure(let failure):
            if failures[repo] == nil { log.record(.cloneFailed(repo, failure)) }
            failures[repo] = timeline.now()
        }
    }

    // The clone of the repository into a new temporary folder, then the move to its place. A
    // clone that is already in its place gives success. A folder at the place with no .git folder
    // goes first, and by now there's nothing of a person in it (clearBrokenClone). A stop before
    // git starts runs no git, and a stop during git ends git, then the temporary folder goes. When
    // git fails it's asked once more, as a line that dropped or a server that went quiet for a
    // moment is the usual reason.
    @concurrent private static func makeClone(
        _ repo: RepoName, from address: URL, git: RepoGit, _ priority: QualityOfService?,
        folders: RepoFolders, layout: ReviewsLayout,
        say: @escaping @Sendable (CloneProgress) -> Void
    ) async -> Result<Void, RepoError> {
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let clone = layout.clone(repo).plainPath
        let temp = clone + RepoFolders.cloning + UInt32.random(in: .min ... .max).hexText
        let prepared = await BlockingExecutor.run { () -> Result<Bool, FileError> in
            Result { () throws(FileError) -> Bool in
                if folders.isFolder(clone + "/.git") { return true }
                try folders.makeFolder((clone as NSString).deletingLastPathComponent)
                // An earlier run can stop during a clone and leave a temporary folder.
                try folders.removeTemporaryFolders(of: clone)
                try folders.makeFolder(temp)
                return false
            }
        }
        switch prepared {
        case .success(true): return .success(())
        case .success(false): break
        case .failure(let failure): return .failure(.files(failure))
        }
        var result = ExecResult(.cancelled)
        for isLast in [false, true] where !Task.isCancelled {
            say(.starting)
            let reader = Mutex(CloneProgressReader())
            result = await git.run(
                .clone(address), in: .newClone(URL(filePath: temp, directoryHint: .isDirectory)),
                priority: priority,
                onStderr: { piece in
                    if let figure = reader.withLock({ $0.read(piece) }) { say(figure) }
                })
            guard !isLast, case .exited = result.end, !result.succeeded else { break }
            let isEmpty = await BlockingExecutor.run {
                (try? folders.remove(temp)) != nil && (try? folders.makeFolder(temp)) != nil
            }
            guard isEmpty else { break }
        }
        let isDone = result.succeeded
        let moved = await BlockingExecutor.run { () -> Result<Void, FileError> in
            Result { () throws(FileError) in
                guard isDone else {
                    try folders.remove(temp)
                    return
                }
                try folders.remove(clone)
                try folders.rename(temp, to: clone)
            }
        }
        if result.end == .cancelled || (Task.isCancelled && !isDone) { return .failure(.cancelled) }
        guard isDone else { return .failure(.git(cloneFailure(repo, result))) }
        return moved.mapError { .files($0) }
    }

    // Why a clone failed. GitHub says that a repository isn't there when your account can't see it.
    nonisolated static func cloneFailure(_ repo: RepoName, _ result: ExecResult) -> String {
        if result.stderr.contains("Operation too slow") {
            return "GitHub stopped answering while Bifrost copied \(repo)."
        }
        if result.stderr.contains("not found") {
            return "Bifrost couldn't open \(repo) with your GitHub account."
        }
        return "Bifrost couldn't copy \(repo): \(result.gitReason)"
    }
}

extension UInt32 {
    // The 8 hex digits of the number, in lower case.
    fileprivate var hexText: String {
        let digits = String(self, radix: 16)
        return String(repeating: "0", count: 8 - digits.count) + digits
    }
}

extension KeptClones {
    // What stays and why, or nil when nothing does.
    package func text(_ layout: ReviewsLayout) -> String? {
        let texts = [
            failure.map { RepoError.files($0).message }, CopyTexts.kept(repos),
            CopyTexts.unreadable(unreadable, layout),
        ].compactMap { $0 }
        return texts.isEmpty ? nil : texts.joined(separator: " ")
    }
}
