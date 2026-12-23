// The repo store of Reviews (docs/behaviour/reviews.md, "Clones and trust"): Bifrost's own clone
// of each repository, one detached worktree and one input folder for each PR, all below
// ReviewsLayout.reposRoot. Bifrost never uses a checkout of the user.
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
// - Bifrost owns these folders, but not what somebody saves in one. It puts back only the files a
//   round made (putBack), never resets or cleans a worktree, and never deletes one itself:
//   SavedCopies moves it out of its place, and keeps it when there's anything in it that
//   isn't on GitHub. Each file call first checks that the path is below the repos folder or the one
//   of the saved copies, also after each link above it resolves.
//   The last part of a path does not resolve: a removal deletes a link, never the folder that it
//   names.
// - Each git command runs through RepoGit at a GitPlace, so git never reads the .git file of a
//   worktree, which a session can write. An old worktree moves away with its admin folder first,
//   so git gives the admin folder of the new one the name that GitPlace.adminFolder pins.
// - The file work runs on the blocking executor, because a slow disk can hold it.
// - The one session of a PR keeps its working folders from round to round
//   (docs/behaviour/reviews.md, "PR sessions"): placeWorktree keeps the worktree and moves it to
//   the new head (move), with the files git ignores in it, such as node_modules. A worktree that
//   isn't as the head has it after that moves aside whole, and placeWorktree makes a new one.
// - Nothing that a round clears away is lost: roundFolder saves a file that isn't Bifrost's, and a
//   move first gives a ref to a commit that only this Mac has.
// - The safety net of the worktree (docs/behaviour/reviews.md, "Your own requests"): at the end
//   of the turn of a round, markTurn keeps each change that its result lists with the stamp of its
//   file. unknownChanges gives each change that is not in
//   that record: one after the turn, or one in it that the result doesn't list, which a person may
//   have made. A file that git ignores isn't one, as nothing here deletes it. The record is in
//   memory only, so after a restart each change counts as a change of a person.
// - An own request of the user: the file in the input folder (OwnRequestFile), and uncommit, which
//   makes a commit that did not reach GitHub changes in the worktree again.
import BifrostFoundation
import Darwin
import Foundation
import OSLog
import Observation
import Synchronization

// The commits of a PR after its fetch: the head, the tip of the base branch, and their merge
// bases. The full diff of the PR starts at the first one.
package struct FetchedPR: Sendable, Equatable {
    package var head: CommitID
    package var base: CommitID
    package var mergeBase: CommitID
    package var mergeBases: [CommitID]

    init(head: CommitID, base: CommitID, mergeBase: CommitID, mergeBases: [CommitID]) {
        self.head = head
        self.base = base
        self.mergeBase = mergeBase
        self.mergeBases = mergeBases
    }
}

// The worktree of a PR for a round: kept is the worktree of the last round at the new head, made
// is a new worktree.
package enum WorktreePlace: Sendable, Equatable {
    case kept(URL), made(URL)

    package var url: URL {
        switch self {
        case .kept(let url), .made(let url): url
        }
    }

    package var isKept: Bool {
        if case .kept = self { true } else { false }
    }
}

// What the read of the result file of a round gives. Only a regular file within the limit gives
// its bytes: a link, a folder or another special item is not a regular file.
package enum ResultRead: Sendable, Equatable {
    case missing, notRegular, tooLarge
    case data(Data)

    // Why the read gave no good result of a round, for the text of the failure only. refusal
    // gives the reason of the check of the round for the bytes, or nil when they pass now: the
    // turn ended with no good result, so a later good file does not count.
    func failure(limit: Int, refusal: (Data) -> ResultRefusal?) -> RoundFailure {
        switch self {
        case .data(let data):
            refusal(data).map(RoundFailure.badResult) ?? .noResult
        case .missing:
            .noResult
        case .notRegular:
            .badResult(ResultRefusal("the result is not a regular file"))
        case .tooLarge:
            .badResult(
                ResultRefusal("the result is larger than \(ReviewResult.count(limit)) bytes"))
        }
    }
}

// A failure of the repo store. message is its text for the user and the log.
package enum RepoError: Error, Sendable, Equatable {
    // A git command failed. The text says what Bifrost tried and the first line of the error
    // of git.
    case git(String)
    // A file call on the folders of the clones failed.
    case files(FileError)
    // Somebody cancelled the clone, or a stop of Reviews ended it (RepoStore.cancelClones).
    case cancelled

    package var message: String {
        switch self {
        case .git(let text): text
        case .cancelled: "Bifrost stopped the copy of the repository."
        case .files(let failure):
            "Bifrost couldn't change its copy of the repository. \(failure.message)"
        }
    }
}

// A clone that somebody waits for.
@MainActor
private final class WantedClone {
    var waiters: [UUID: CheckedContinuation<Result<Void, RepoError>, Never>] = [:]
    var hasStarted = false
    // Its git, from when it runs.
    var git: Task<Result<Void, RepoError>, Never>?
}

@MainActor
@Observable
package final class RepoStore {
    // The wait after a failed clone before the set-up tries that clone again.
    package static let retryAfter = Duration.seconds(3600)

    package let layout: ReviewsLayout
    // The git runner of the clones. The fix commit and the push of a request round use it too.
    package let git: RepoGit
    private let cloneAddress: @Sendable (RepoName) -> URL
    private let timeline: Timeline
    private let log: any ReviewsLog
    let folders: RepoFolders
    // The one worker of the clones and the removals.
    private let work = SerialWork()
    // The clone of each repository that runs now or waits for its turn.
    private var wanted: [RepoName: WantedClone] = [:]
    // How far each clone is that runs now.
    package private(set) var progress: [RepoName: CloneProgress] = [:]
    // The time of the last failed clone of each repository, on the timeline. A clone that works
    // clears it.
    private var failures: [RepoName: Duration] = [:]
    // The head of the worktree of each PR, from its prepare or its last move.
    private var heads: [PRKey: CommitID] = [:]
    // The changes of the worktree of each PR that Bifrost knows: what the result of a round listed
    // at the end of its turn, or what git lists right after it wrote it. Each path has the stamp of
    // its file.
    private var known: [PRKey: [String: PathStamp]] = [:]
    // The finished copies.
    package let saved: SavedCopies
    // The clones in which git forgets nothing by itself (GitExpiry). An earlier Bifrost made clones
    // without those settings, so each clone gets them once in each run.
    private var keepsForGood: Set<RepoName> = []

    private static let logger = Logger(bifrost: "reviews")

    // cloneAddress gives the source of a clone: in the app, https://github.com/<owner>/<repo>.git.
    // A test gives a local bare repository. clock runs the wait after a failed clone.
    // diskChanged runs after each change of a copy's folders, so a test can stop there. list reads
    // a folder, so a test can make a read fail.
    package init(
        layout: ReviewsLayout, git: RepoGit, cloneAddress: @escaping @Sendable (RepoName) -> URL,
        clock: any Clock<Duration>, log: any ReviewsLog,
        diskChanged: @escaping @Sendable () -> Void = {},
        list: FolderRead? = nil
    ) {
        self.layout = layout
        self.git = git
        self.cloneAddress = cloneAddress
        timeline = Timeline(clock)
        self.log = log
        var folders = RepoFolders(
            root: layout.reposRoot.plainPath, saved: layout.savedRoot.plainPath,
            changed: diskChanged)
        if let list { folders.list = list }
        self.folders = folders
        saved = SavedCopies(layout: layout, git: git, folders: folders)
    }

    // MARK: - The clones

    // The source of the clone of the repository: the only address that the push of a fix goes
    // to.
    package func address(of repo: RepoName) -> URL { cloneAddress(repo) }

    // True when the clone of the repository is in its place: its .git folder is there.
    package func hasClone(_ repo: RepoName) async -> Bool {
        let (folders, path) = (folders, layout.clone(repo).plainPath + "/.git")
        return await BlockingExecutor.run { folders.isFolder(path) }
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
        let clone: WantedClone
        if let wanted = wanted[repo] {
            clone = wanted
        } else {
            clone = WantedClone()
            wanted[repo] = clone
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
        if clone.waiters.isEmpty, wanted[repo] === clone { wanted[repo] = nil }
        waiter.resume(returning: .failure(.cancelled))
    }

    // The clone's turn. Once it's cancelled it isn't the wanted one any more, and whoever waited
    // has their answer.
    private func make(_ clone: WantedClone, of repo: RepoName) async {
        guard wanted[repo] === clone else { return }
        clone.hasStarted = true
        progress[repo] = .starting
        defer { progress[repo] = nil }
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
        let showing = Task { for await figure in figures { progress[repo] = figure } }
        let (git, folders, layout) = (git, folders, layout)
        let address = cloneAddress(repo)
        let running = Task {
            await Self.makeClone(repo, from: address, git: git, folders: folders, layout: layout) {
                say.yield($0)
            }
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
                Self.logger.error("\(Self.reason(result), privacy: .private)")
                return
            }
        }
        keepsForGood.insert(repo)
    }

    // Stop each clone that runs or waits, and the delete of a finished copy. The call ends when
    // each git ended (SIGTERM, then SIGKILL at the end of its grace) and each temporary folder of a
    // stopped clone went. A stopped clone counts as no failure, and the next start goes on with the
    // copy.
    package func cancelClones() async {
        for (repo, clone) in wanted {
            clone.git?.cancel()
            end(clone, of: repo, .failure(.cancelled))
        }
        await saved.stop()
        await work.idle()
    }

    // Remove each clone with its worktrees and input folders. Each copy first goes the way of a
    // finished one, so work in it ends up with the saved copies, and a clone stays when there's
    // something saved from it or anything Bifrost can't tell (SavedCopies.clearClone). The result
    // is the clones that stay. busy: the PRs whose session may still run, so their clones stay.
    // The removal waits for the clone that runs, and a later clone waits for the removal. Each
    // folder first moves to <name>~deleting and gets one more look there, so a removal that stops
    // half way never leaves a folder that looks like a clone.
    package func removeAllClones(busy: Set<PRKey> = []) async throws(RepoError) -> [RepoName] {
        let (folders, saved) = (folders, saved)
        heads = [:]
        failures = [:]
        keepsForGood = []
        let removal = await work.run { () -> Result<[RepoName], FileError> in
            let clones = await BlockingExecutor.run { () -> Result<[RepoName], FileError> in
                Result { () throws(FileError) in try folders.clones() }
            }
            guard case .success(let all) = clones else { return clones }
            var kept: [RepoName] = []
            // One after the other, so nothing has long to land in a clone after its look.
            do throws(FileError) {
                for repo in all {
                    if await saved.clearClone(repo, busy: busy), try await saved.removeClone(repo) {
                        continue
                    }
                    kept.append(repo)
                }
                try await saved.removeLeftovers()
            } catch {
                return .failure(error)
            }
            return .success(kept)
        }
        switch removal {
        case .success(let kept): return kept
        case .failure(let failure): throw .files(failure)
        }
    }

    // MARK: - The folders of a PR

    // Make the worktree of the PR again, detached at the head, with mode 0700. An old worktree of
    // the PR moves out of its place first with its admin folder (SavedCopies.setAside), so the new
    // admin folder gets the name that RepoGit pins.
    package func prepareWorktree(_ pr: PRKey, head: CommitID) async throws(RepoError) -> URL {
        let worktree = layout.worktree(pr.repo, number: pr.number)
        let path = worktree.plainPath
        let (folders, git) = (folders, git)
        try await clearPlace(pr)
        try await files { () throws(FileError) in
            try folders.makeFolder((path as NSString).deletingLastPathComponent)
        }
        try await mustRun(.worktreeAdd(worktree, head), pr.repo)
        guard await BlockingExecutor.run({ git.belongsToClone(pr) }) else {
            try await clearPlace(pr)
            throw .git(Self.prepareFailed + "git didn't link the worktree to its admin folder.")
        }
        try await files { () throws(FileError) in try folders.setPrivate(path) }
        heads[pr] = head
        // Line ends, or two names that differ only in case, can make git list a file that it has
        // just written itself.
        known[pr] = await stamps(pr) ?? [:]
        await markPlaced(pr, head)
        return worktree
    }

    // The worktree of a review of the PR at the head. One that is at this commit with no change in
    // it is used as it is. Any other one moves away whole, and prepareWorktree makes a new one.
    package func reviewWorktree(_ pr: PRKey, head: CommitID) async throws(RepoError) -> URL {
        if await hasWorktree(pr), await worktreeHead(pr) == head, await saved.isReady(pr) {
            let (path, folders) = (
                layout.worktree(pr.repo, number: pr.number).plainPath, folders
            )
            try await files { () throws(FileError) in try folders.setPrivate(path) }
            heads[pr] = head
            return layout.worktree(pr.repo, number: pr.number)
        }
        return try await prepareWorktree(pr, head: head)
    }

    // The worktree of the PR at the head. The worktree of the last round stays when its folder
    // (not a link) is in its place and belongs to the clone: it moves to the head (move), with what
    // git ignores in it, and it gets mode 0700 again. Anything in it after that which the head
    // doesn't have, or that Bifrost can't tell, sends it aside whole (SavedCopies.isReady). Then
    // prepareWorktree makes a new one, with a line in the log, because the next turn starts a new
    // session.
    package func placeWorktree(_ pr: PRKey, head: CommitID) async throws(RepoError)
        -> WorktreePlace
    {
        let worktree = layout.worktree(pr.repo, number: pr.number)
        let (path, folders, git) = (worktree.plainPath, folders, git)
        let found = await BlockingExecutor.run { () -> (there: Bool, inPlace: Bool) in
            (folders.exists(path), folders.isFolder(path) && git.belongsToClone(pr))
        }
        if found.inPlace, await move(pr, to: head) {
            try await files { () throws(FileError) in try folders.setPrivate(path) }
            await markPlaced(pr, head)
            if await saved.isReady(pr, known: Set((known[pr] ?? [:]).keys)),
                await unknownChanges(pr) == []
            {
                return .kept(worktree)
            }
        }
        if found.there { log.record(.worktreeMadeAgain(pr)) }
        return .made(try await prepareWorktree(pr, head: head))
    }

    // The round folder of the PR: its input folder for a new round, empty and with mode 0700. The
    // files of an earlier round go by name, with its build folder (ReviewsLayout.buildFolder),
    // which Bifrost 2.1 wants to keep. Anything else in there can be a file that somebody asked the
    // session for, so the folder then goes to the saved copies and a new one takes its place.
    package func roundFolder(_ pr: PRKey) async throws(RepoError) -> URL {
        if case .stays(let why) = await saved.setInputAside(pr) {
            throw .git(Self.prepareFailed + "the files of the last round are still there, \(why).")
        }
        let folder = layout.inputFolder(pr.repo, number: pr.number)
        let (path, folders) = (folder.plainPath, folders)
        try await files { () throws(FileError) in
            try folders.makeFolder(path)
            try folders.setPrivate(path)
        }
        return folder
    }

    // Move the worktree of the PR to the commit, or to its head with none. The files a round made
    // go back first, each only while its stamp is the one of the record (putBack). git then changes
    // the rest and refuses to write over anything else. A stop in between leaves changes nobody
    // knows, so the next round asks. The .git file is written again, as a session can change it.
    // True when the worktree is at the commit. Files of a person can still be in it then.
    private func move(_ pr: PRKey, to commit: CommitID?) async -> Bool {
        let worktree = layout.worktree(pr.repo, number: pr.number).plainPath
        let folders = folders
        // A .git folder can be a repository of somebody's own, and git doesn't look into it.
        let isOurs = await BlockingExecutor.run {
            folders.isFolder(worktree) && !folders.isFolder(worktree + "/.git")
        }
        guard isOurs, let now = await worktreeHead(pr) else { return false }
        let target = commit ?? heads[pr] ?? now
        // A commit that only this copy has needs its ref before the copy leaves it.
        guard await saved.keepHead(pr, movingTo: target) else { return false }
        let listed = (await changedPaths(pr) ?? []).intersection((known[pr] ?? [:]).keys)
        var made: Set<String> = []
        if !listed.isEmpty {
            // A commit that failed can have left them in the index.
            guard await git.run(.resetIndex(now), in: .worktree(pr)).succeeded else { return false }
            let result = await putBackEach(pr, paths: listed.sorted(), to: now)
            guard result.failed.isEmpty else { return false }
            made = result.done
        }
        if now != target {
            let result = await git.run(.checkout(target), in: .worktree(pr))
            guard result.succeeded else {
                Self.logger.notice(
                    """
                    git didn't move the copy of \(pr.text, privacy: .private) to its new commit. \
                    \(Self.reason(result), privacy: .private)
                    """)
                return false
            }
        }
        let admin = GitPlace.adminFolder(pr, layout)
        _ = try? await files { () throws(FileError) in
            try folders.writeGitFile(worktree: worktree, admin: admin)
        }
        heads[pr] = target
        // One that git still lists right after it wrote it is no change of a person.
        known[pr] = await stamps(of: (changedPaths(pr) ?? []).intersection(made), in: pr)
        log.record(.worktreeReset(pr, changes: listed.count))
        return true
    }

    // The paths that the session changed in the worktree of the PR (each changed, new or deleted
    // file), relative to the root of the worktree, from git status. nil when git fails. The ignored
    // files are not listed, so the commit of a request round can never hold one.
    package func changedPaths(_ pr: PRKey) async -> Set<String>? {
        let status = await git.run(.status, in: .worktree(pr))
        guard status.succeeded else { return nil }
        return Self.statusPaths(status.stdout)
    }

    // The path of each entry of the output of git status (GitCommand.status). Each entry is
    // "XY <path>": two letters of state, a space and the path. The prefix is three bytes. It is
    // not three Characters: a combining mark at the start of a path joins the space in one
    // Character.
    nonisolated static func statusPaths(_ output: String) -> Set<String> {
        let entries = output.utf8.split(separator: 0).filter { $0.count > 3 }
        return Set(entries.map { String(decoding: $0.dropFirst(3), as: UTF8.self) })
    }

    // MARK: - The safety net and the own requests

    // The reset after a round, only when the worktree of the PR has no change that no round made
    // (unknownChanges): a change of a person stays, and the next round stops with Needs you. A
    // failed read of the changes keeps the worktree too. The files that git ignores stay for the
    // next round. The result is true when the worktree is at the head.
    @discardableResult
    package func resetIfKnown(_ pr: PRKey, to newHead: CommitID? = nil) async -> Bool {
        guard let unknown = await unknownChanges(pr), unknown.isEmpty else {
            Self.logger.notice(
                """
                The copy of \(pr.text, privacy: .private) has changes that no round made, so \
                Bifrost keeps it as it is.
                """)
            return false
        }
        guard await move(pr, to: newHead) else { return false }
        if let newHead { await markReset(pr, newHead) }
        return true
    }

    // At the end of the turn of a round: the changes that its result lists are the round's. Any
    // other one stays unknown, as a person may have saved it while the turn ran. A failed read adds
    // nothing, so each change counts as a person's.
    package func markTurn(_ pr: PRKey, listed: Set<String>) async {
        await add((await changedPaths(pr) ?? []).intersection(listed), to: pr)
    }

    // The changes of the paths are changes of the round.
    package func markLeftovers(_ pr: PRKey, only paths: Set<String>) async {
        guard let changed = await changedPaths(pr) else { return }
        await add(changed.intersection(paths), to: pr)
    }

    // The changes of the paths don't count as the round's any more, for a fix that Bifrost couldn't
    // keep or commit: they stay in the copy, no reset takes them, and the row offers to discard
    // them.
    package func forget(_ pr: PRKey, paths: some Sequence<String>) {
        for path in paths { known[pr]?[path] = nil }
    }

    // A turn that something else stopped has no record: nobody can tell what the agent left from
    // what a person saved in the meantime, so each change counts as a change of a person.
    package func forgetLeftovers(_ pr: PRKey) { known[pr] = [:] }

    // Add the paths to the record of the PR, with their stamps now. Its other entries stay.
    private func add(_ paths: Set<String>, to pr: PRKey) async {
        let now = await stamps(of: paths, in: pr)
        known[pr] = (known[pr] ?? [:]).merging(now) { _, new in new }
    }

    // A fix of a round that doesn't go to GitHub, in a copy that has to stay as it is: HEAD and the
    // index go back to the head, and so do the files of the fix that nobody edited since. Left
    // where it is, the next own request would sit on top of the fix and push it too.
    package func takeBack(_ pr: PRKey, _ fix: CommitID, paths: [String], to head: CommitID) async {
        guard fix != head, await worktreeHead(pr) == fix, await uncommit(pr, to: head)
        else { return }
        _ = await putBack(pr, paths: paths, to: head)
    }

    // The changes in the worktree of the PR that no round made, sorted: each changed path that
    // Bifrost does not know (markTurn), or whose file changed since then. Finder's own files don't
    // count. None when the worktree is
    // not in its place. nil when git fails.
    package func unknownChanges(_ pr: PRKey) async -> [String]? {
        guard await hasWorktree(pr) else { return [] }
        guard let now = await stamps(pr) else { return nil }
        let before = known[pr] ?? [:]
        return now.filter { before[$0.key] != $0.value && !CopyLook.isFinders($0.key) }
            .map(\.key).sorted()
    }

    // The stamp of the file of each path in the worktree of the PR, changed or not. Callers keep
    // them and ask pathsChanged later.
    package func pathStamps(_ pr: PRKey, _ paths: [String]) async -> [String: PathStamp] {
        let root = layout.worktree(pr.repo, number: pr.number).plainPath
        return await BlockingExecutor.run {
            Dictionary(paths.map { ($0, PathStamp(root + "/" + $0)) }) { first, _ in first }
        }
    }

    // The paths whose file has another stamp now than in before (pathStamps): a write, a new
    // file or a delete of a person or of Claude after the stamps were kept. Sorted.
    package func pathsChanged(
        _ pr: PRKey, _ paths: [String], since before: [String: PathStamp]
    ) async -> [String] {
        let now = await pathStamps(pr, paths)
        return now.filter { before[$0.key] != $0.value }.map(\.key).sorted()
    }

    // The stamp that the record of the PR holds for each of the paths (markTurn), as the
    // round saves it with its outbox at the end of the turn. A path with no entry in the record
    // gets none, so it counts as changed at the later compare. nil when the PR has no record.
    package func recordedStamps(_ pr: PRKey, _ paths: [String]) -> [String: PathStamp]? {
        guard let record = known[pr] else { return nil }
        return record.filter { paths.contains($0.key) }
    }

    // True when the PR has a record of its worktree (markTurn, a move).
    package func hasRecord(_ pr: PRKey) -> Bool { known[pr] != nil }

    // Each change of the worktree of the PR with the stamp of its file, or nil when git fails.
    package func stamps(_ pr: PRKey) async -> [String: PathStamp]? {
        guard let paths = await changedPaths(pr) else { return nil }
        return await stamps(of: paths, in: pr)
    }

    private func stamps(of paths: Set<String>, in pr: PRKey) async -> [String: PathStamp] {
        let root = layout.worktree(pr.repo, number: pr.number).plainPath
        return await BlockingExecutor.run {
            Dictionary(uniqueKeysWithValues: paths.map { ($0, PathStamp(root + "/" + $0)) })
        }
    }

    // True when the worktree of the PR is in its place.
    package func hasWorktree(_ pr: PRKey) async -> Bool {
        let (path, folders, git) = (
            layout.worktree(pr.repo, number: pr.number).plainPath, folders, git
        )
        return await BlockingExecutor.run { folders.isFolder(path) && git.belongsToClone(pr) }
    }

    // The work in the copy of the PR that is nowhere else, for one that may stay in its place.
    package func hasWork(_ pr: PRKey) async -> Bool {
        if await hasOwnRequest(pr) { return true }
        return await saved.reasons(pr).contains(where: \.isWork)
    }

    // Bifrost pushed the commit. When the worktree is at it, it's one of Bifrost's own from now on,
    // also when a rebase takes it off the branch later.
    package func markPushed(_ pr: PRKey, _ commit: CommitID) async {
        if await worktreeHead(pr) == commit { await markPlaced(pr, commit) }
    }

    // A reset gave the worktree a new head. The head of an own request can be a commit of a person,
    // so only a commit that GitHub has, or one of Bifrost's own, is noted.
    private func markReset(_ pr: PRKey, _ commit: CommitID) async {
        guard await saved.look.onlyHere([commit], pr) == [] else { return }
        await markPlaced(pr, commit)
    }

    // Keep the commit where Bifrost put the worktree. With no ref the commit only looks like one of
    // a person, so the copy stays.
    private func markPlaced(_ pr: PRKey, _ commit: CommitID) async {
        let result = await git.run(.place(number: pr.number, commit), in: .clone(pr.repo))
        guard !result.succeeded else { return }
        Self.logger.error(
            """
            Bifrost couldn't note where it put the copy of \(pr.text, privacy: .private). \
            \(Self.reason(result), privacy: .private)
            """)
    }

    // The commit that the worktree of the PR is at, or nil when git fails.
    package func worktreeHead(_ pr: PRKey) async -> CommitID? {
        let parsed = await git.run(.revParse("HEAD^{commit}"), in: .worktree(pr))
        return parsed.succeeded ? CommitID(parsed.stdout.trimmed()) : nil
    }

    // The commit that the worktree of the PR is at, and the head of the PR when that commit is
    // the merge with the markers of a conflict round (ConflictMerge.autoMessage, with the head and
    // the base as its parents): only the clone of Bifrost holds that merge. nil when git fails.
    package func worktreeCommit(_ pr: PRKey) async -> (commit: CommitID, conflictHead: CommitID?)? {
        guard let head = await worktreeHead(pr) else { return nil }
        let read = await git.run(.catFile(head.hex), in: .clone(pr.repo))
        guard read.succeeded, let object = CommitObject(read.stdout) else { return nil }
        let merge =
            object.parents.count == 2 && object.message.trimmed() == ConflictMerge.autoMessage
        return (head, merge ? object.parents.first : nil)
    }

    // Discard these changes: the files that the question named go back to the head, each only while
    // its stamp is the one it had then. A file that changed or came since stays, and so do the ones
    // git ignores. The result is false when the worktree couldn't go to the head.
    package func discard(_ pr: PRKey, _ asked: [String: PathStamp], to head: CommitID) async -> Bool
    {
        let before = known[pr]
        known[pr] = asked
        if await move(pr, to: head) { return true }
        // What's still there is a person's, as it was before.
        known[pr] = before
        return false
    }

    // Put these paths of the worktree of the PR back as they are at the head: a path the head has
    // comes back from it, and one it doesn't have (a new file) goes. A round calls it for the files
    // of its held changes, which sit in commits of their own by then, so only its fix stays in the
    // worktree. Each path's file is checked against the turn's record (markTurn) right before
    // it goes back, so a file a person edited since then stays as it is, and with no record, or a
    // worktree that isn't on the head, nothing changes. One path that fails doesn't stop the rest,
    // and the record keeps the failed ones as the round's. The result is the failed paths, for the
    // Event log, and the log says why.
    package func putBack(_ pr: PRKey, paths: [String], to head: CommitID) async -> [String] {
        await putBackEach(pr, paths: paths, to: head).failed
    }

    // done: the paths that went back.
    private func putBackEach(_ pr: PRKey, paths: [String], to head: CommitID) async
        -> (done: Set<String>, failed: [String])
    {
        guard !paths.isEmpty, known[pr] != nil, await worktreeHead(pr) == head else {
            return ([], [])
        }
        let listed = await git.run(.treeEntries(head, paths), in: .clone(pr.repo))
        guard listed.succeeded, let entries = TreeEntry.listing(listed.stdout) else {
            Self.logger.error(
                """
                Bifrost couldn't read the head of \(pr.text, privacy: .private) to put held files \
                back. \(Self.reason(listed), privacy: .private)
                """)
            return ([], paths)
        }
        let worktree = layout.worktree(pr.repo, number: pr.number).plainPath
        let folders = folders
        var (done, failed): (Set<String>, [String]) = ([], [])
        for path in paths {
            // A person's edit since the turn stays, also one that came during this loop.
            let stamp = await stamps(of: [path], in: pr)[path]
            guard let recorded = known[pr]?[path], stamp == recorded else { continue }
            if entries[path] != nil {
                let result = await git.run(.checkoutPaths(head, [path]), in: .worktree(pr))
                guard !result.succeeded else {
                    done.insert(path)
                    continue
                }
                Self.logger.error(
                    """
                    Bifrost couldn't put a held file of \(pr.text, privacy: .private) back. \
                    \(Self.reason(result), privacy: .private)
                    """)
            } else {
                let file = worktree + "/" + path
                let failure = await BlockingExecutor.run { () -> FileError? in
                    do throws(FileError) {
                        try folders.remove(file)
                    } catch {
                        return error
                    }
                    return nil
                }
                guard let failure else {
                    done.insert(path)
                    continue
                }
                Self.logger.error("\(failure.message, privacy: .private)")
            }
            failed.append(path)
        }
        if !failed.isEmpty { await markLeftovers(pr, only: Set(failed)) }
        return (done, failed)
    }

    // A commit of an own request that did not reach GitHub: HEAD and the index of the worktree go
    // back to the head, and the files stay, so the change of the user is in the worktree as
    // changes again. A worktree at the head stays as it is, unless git may have stopped between the
    // add and the commit (staged), which leaves the files in the index. The commit gets no ref
    // here, as an own request tries again and makes a new one each time: the reflog of the copy
    // keeps it, and it gets its ref when the copy goes (CopyLook).
    // The result is false when git could not move it.
    @discardableResult
    package func uncommit(_ pr: PRKey, to head: CommitID, staged: Bool = false) async -> Bool {
        guard let now = await worktreeHead(pr), staged || now != head else { return true }
        let result = await git.run(.resetIndex(head), in: .worktree(pr))
        guard result.succeeded else {
            Self.logger.error(
                """
                Bifrost couldn't move the copy of \(pr.text, privacy: .private) back to its head. \
                \(Self.reason(result), privacy: .private)
                """)
            return false
        }
        heads[pr] = head
        return true
    }

    // The own request file of the PR in its input folder (OwnRequestFile).
    package func ownRequestFile(_ pr: PRKey) -> URL {
        layout.inputFolder(pr.repo, number: pr.number).appending(
            path: OwnRequestFile.name, directoryHint: .notDirectory)
    }

    // True when an item is at the path of the own request file of the PR.
    package func hasOwnRequest(_ pr: PRKey) async -> Bool {
        let (path, folders) = (ownRequestFile(pr).plainPath, folders)
        return await BlockingExecutor.run { folders.exists(path) }
    }

    // Read the own request file of the PR, at most RequestResult.maxBytes. The read follows no
    // link.
    package func readOwnRequest(_ pr: PRKey) async -> ResultRead {
        await readResult(at: ownRequestFile(pr), limit: RequestResult.maxBytes)
    }

    // Remove the own request file of the PR. A link goes as a link. The result is true when an
    // item was there.
    @discardableResult
    package func removeOwnRequest(_ pr: PRKey) async -> Bool {
        let (path, folders) = (ownRequestFile(pr).plainPath, folders)
        let removed = await BlockingExecutor.run { () -> (there: Bool, failure: FileError?) in
            guard folders.exists(path) else { return (false, nil) }
            do throws(FileError) {
                try folders.remove(path)
            } catch {
                return (true, error)
            }
            return (true, nil)
        }
        if let failure = removed.failure {
            Self.logger.error("\(failure.message, privacy: .private)")
        }
        return removed.there
    }

    // Fetch the head of the PR (refs/pull/<n>/head) and its base branch into refs of Bifrost,
    // then read their commits and their merge base.
    package func fetchPR(_ pr: PRKey, base: BranchName) async throws(RepoError) -> FetchedPR {
        let head = "refs/bifrost/pr/\(pr.number)"
        let tip = "refs/bifrost/base/\(pr.number)"
        try await mustRun(.fetch(refspec: "+refs/pull/\(pr.number)/head:\(head)"), pr.repo)
        try await mustRun(.fetch(refspec: "+refs/heads/\(base.text):\(tip)"), pr.repo)
        let headCommit = try await commit(head + "^{commit}", pr.repo)
        let tipCommit = try await commit(tip + "^{commit}", pr.repo)
        let (first, all) = try await mergeBases(pr.repo, headCommit, tipCommit)
        return FetchedPR(head: headCommit, base: tipCommit, mergeBase: first, mergeBases: all)
    }

    // The merge base of two commits of the clone.
    package func mergeBase(_ repo: RepoName, _ first: CommitID, _ second: CommitID)
        async throws(RepoError) -> CommitID
    {
        try await mergeBases(repo, first, second).first
    }

    // The merge base that git gives when it's asked for one, and all of them.
    private func mergeBases(_ repo: RepoName, _ first: CommitID, _ second: CommitID)
        async throws(RepoError) -> (first: CommitID, all: [CommitID])
    {
        let found = await git.run(.mergeBase(first, second), in: .clone(repo))
        let all = found.stdout.split(whereSeparator: \.isNewline).compactMap {
            CommitID(String($0).trimmed())
        }
        guard found.succeeded, let best = all.first else {
            throw .git(Self.prepareFailed + Self.reason(found))
        }
        return (best, all)
    }

    // True when git finds the commit and it is an ancestor of the head (or the head). A commit
    // that git cannot find gives false.
    package func isAncestor(_ commit: CommitID, of head: CommitID, in repo: RepoName) async
        -> Bool
    {
        await git.run(.isAncestor(commit, of: head), in: .clone(repo)).succeeded
    }

    // The target of the PR as it is now, for an approval whose comparison had the tip before
    // (Submitter), or nil when git can't tell.
    package func target(_ now: PRNow, since tip: CommitID?) async -> TargetNow? {
        guard let branch = BranchName(now.target),
            (try? await fetchPR(now.key, base: branch)) != nil,
            let bases = try? await CloneReader(git: git, repo: now.key.repo).fullBases(now)
        else { return nil }
        guard let tip else { return TargetNow(bases: bases, isOnTop: nil) }
        let isOnTop = await isAncestor(tip, of: now.tip, in: now.key.repo)
        return TargetNow(bases: bases, isOnTop: isOnTop)
    }

    // The text of the diff between the two commits in the clone, or nil when it is longer than
    // the output limit of git.
    package func diff(_ repo: RepoName, from: CommitID, to: CommitID) async throws(RepoError)
        -> String?
    {
        let result = await git.run(.diff(from, to), in: .clone(repo))
        if result.end == .overflow { return nil }
        guard result.succeeded else { throw .git(Self.prepareFailed + Self.reason(result)) }
        return result.stdout
    }

    // The text of the diff between the two commits in the clone, only for the paths, or nil when
    // it is longer than the output limit of git.
    package func diff(_ repo: RepoName, from: CommitID, to: CommitID, paths: [String])
        async throws(RepoError) -> String?
    {
        let result = await git.run(.pathDiff(from, to, paths), in: .clone(repo))
        if result.end == .overflow { return nil }
        guard result.succeeded else { throw .git(Self.prepareFailed + Self.reason(result)) }
        return result.stdout
    }

    // Write the files in the input folder of the PR, each a new file with mode 0600.
    package func writeInput(_ pr: PRKey, _ files: [(name: String, data: Data)])
        async throws(RepoError)
    {
        let folder = layout.inputFolder(pr.repo, number: pr.number).plainPath
        let folders = folders
        try await self.files { () throws(FileError) in
            for file in files { try folders.writeNew(folder + "/" + file.name, file.data) }
        }
    }

    // Read the result file of the PR, at most limit bytes.
    package func readResult(_ pr: PRKey, limit: Int) async -> ResultRead {
        await readResult(
            at: layout.inputFolder(pr.repo, number: pr.number).appending(
                path: "result.json", directoryHint: .notDirectory),
            limit: limit)
    }

    // Read the result file of a round, at most limit bytes.
    package func readResult(at file: URL, limit: Int) async -> ResultRead {
        let path = file.plainPath
        return await BlockingExecutor.run { RepoFolders.readRegular(path, limit: limit) }
    }

    // MARK: - The steps

    nonisolated private static let prepareFailed =
        "Bifrost couldn't prepare its copy of the pull request: "

    // Clear the place of the worktree of the PR for a new one. Nothing in the old one is lost
    // (SavedCopies). A copy that can't leave its place throws, and stays as it was.
    private func clearPlace(_ pr: PRKey) async throws(RepoError) {
        if case .stays(let why) = await saved.setAside(pr, withInput: false) {
            throw .git(Self.prepareFailed + "the old copy is still there, \(why).")
        }
        heads[pr] = nil
        known[pr] = nil
    }

    // The commit of the revision in the clone.
    private func commit(_ revision: String, _ repo: RepoName) async throws(RepoError) -> CommitID {
        let result = await git.run(.revParse(revision), in: .clone(repo))
        guard result.succeeded, let commit = CommitID(result.stdout.trimmed()) else {
            throw .git(Self.prepareFailed + Self.reason(result))
        }
        return commit
    }

    // Run the command in the clone of the repository. A failure throws its reason.
    private func mustRun(_ command: GitCommand, _ repo: RepoName) async throws(RepoError) {
        let result = await git.run(command, in: .clone(repo))
        guard result.succeeded else { throw .git(Self.prepareFailed + Self.reason(result)) }
    }

    // Run the file work on the blocking executor.
    private func files(_ work: @escaping @Sendable () throws(FileError) -> Void)
        async throws(RepoError)
    {
        do throws(FileError) {
            try await BlockingExecutor.run(work)
        } catch {
            throw .files(error)
        }
    }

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
        _ repo: RepoName, from address: URL, git: RepoGit, folders: RepoFolders,
        layout: ReviewsLayout, say: @escaping @Sendable (CloneProgress) -> Void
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
        var said = result
        let errors = CloneProgressReader.errors(in: result.stderr)
        if !errors.isEmpty { said.stderr = errors }
        return "Bifrost couldn't copy \(repo): \(reason(said))"
    }

    // The reason of a failed git command: the first line of its error, at most 200 characters.
    nonisolated static func reason(_ result: ExecResult) -> String {
        switch result.end {
        case .timedOut: return "git took too long."
        case .overflow: return "git gave too much output."
        case .cancelled: return "Bifrost stopped git."
        case .exited, .notStarted, .signal: break
        }
        let line = result.stderr.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmed() }.first { !$0.isEmpty }
        if let line { return String(line.prefix(200)) }
        if case .exited(let code) = result.end { return "git stopped with exit code \(code)." }
        return "git didn't finish."
    }
}

// MARK: - The file calls

// The names in a folder. nil when it changed during the read, and an error when it can't be read.
package typealias FolderRead = @Sendable (String) throws(FileError) -> [String]?

// The file calls of the repo store on the folders below the repos folder. Each call runs on the
// thread of the caller, so the store runs them on the blocking executor.
struct RepoFolders: Sendable {
    // The repos folder and the folder of the saved copies, with no "/" at the end.
    let root: String
    let saved: String
    // Runs after each change of the disk. A test copies the disk there, to see what a stop at that
    // moment leaves.
    var changed: @Sendable () -> Void = {}
    // One read of a folder (read). A test makes it fail.
    var list: FolderRead = { path throws(FileError) in try RepoFolders.read(path) }

    static let notOwned = FileError.other(
        "That folder isn't in Bifrost's reviews folder, so Bifrost left it alone.")
    private static let deleting = "~deleting"
    // The start of the end of the name of a temporary folder of a clone: <clone>~cloning-<hex>.
    // A repository name cannot hold "~", so this folder is never the clone of a repository.
    static let cloning = "~cloning-"

    // True when a folder (not a link) is at the path.
    func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    // True when the system says that nothing is at the path. A path it can't look at isn't absent.
    static func isAbsent(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && [ENOENT, ENOTDIR].contains(errno)
    }

    // False for a file with a second name somewhere (a hard link), or when nothing's there.
    func hasOneName(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_nlink == 1
    }

    // True when a link is at the path.
    func isLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    // True when an item is at the path, or may be. A link counts as an item, also when its target
    // is gone.
    func exists(_ path: String) -> Bool { !Self.isAbsent(path) }

    // True when the path is below one of the two folders, before and after each link above its last
    // part resolves.
    func isOwned(_ path: String) -> Bool {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let root = [root, saved].first(where: { path.hasPrefix($0 + "/") }),
            !path.split(separator: "/").contains("..")
        else { return false }
        let parent = (path as NSString).deletingLastPathComponent
        let real = Self.realOf(parent) + "/" + (path as NSString).lastPathComponent
        return real.hasPrefix(Self.realOf(root) + "/")
    }

    // Remove the item at the path and its content. A link goes, not the folder that it names. A
    // missing item is no failure.
    func remove(_ path: String) throws(FileError) {
        guard isOwned(path) else { throw Self.notOwned }
        guard exists(path) else { return }
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            throw FileError(error, call: .remove, path: path)
        }
        changed()
    }

    // Remove each temporary folder of the clone (<clone>~cloning-...) and the folder
    // <clone>~cloning of an earlier version.
    func removeTemporaryFolders(of clone: String) throws(FileError) {
        let parent = (clone as NSString).deletingLastPathComponent
        let name = (clone as NSString).lastPathComponent
        guard isFolder(parent) else { return }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: parent)
        } catch {
            throw FileError(error, call: .read, path: parent)
        }
        let old = name + "~cloning"
        for entry in names where entry == old || entry.hasPrefix(name + Self.cloning) {
            try remove(parent + "/" + entry)
        }
    }

    // Make the folder and each missing folder above it, with mode 0700.
    func makeFolder(_ path: String) throws(FileError) {
        guard isOwned(path) || path == root else { throw Self.notOwned }
        do {
            try FileManager.default.createDirectory(
                atPath: path, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw FileError(error, call: .createFolder, path: path)
        }
        changed()
    }

    // Give the folder mode 0700.
    func setPrivate(_ path: String) throws(FileError) {
        guard chmod(path, 0o700) == 0 else {
            throw .system(.setPermissions, path: path, code: errno)
        }
    }

    func rename(_ from: String, to: String) throws(FileError) {
        guard isOwned(from), isOwned(to) else { throw Self.notOwned }
        guard Darwin.rename(from, to) == 0 else {
            throw .system(.rename(to: to), path: from, code: errno)
        }
        changed()
    }

    // Write a new file with mode 0600. The write follows no link and never replaces an item.
    func writeNew(_ path: String, _ data: Data) throws(FileError) {
        guard isOwned(path) else { throw Self.notOwned }
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .system(.save, path: path, code: errno) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw FileError(error, call: .save, path: path)
        }
        changed()
    }

    // The bytes of a regular file of at most limit bytes. The path can change after the lstat,
    // so the open follows no link and does not wait on a pipe, and the checks of the open file see
    // the real file. A file that grew past the limit is too large.
    static func readRegular(_ path: String, limit: Int) -> ResultRead {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        guard info.st_mode & S_IFMT == S_IFREG else { return .notRegular }
        guard info.st_size <= limit else { return .tooLarge }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return errno == ENOENT ? .missing : .notRegular }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return .notRegular
        }
        let data: Data
        do {
            // nil: the file is empty.
            data = try handle.read(upToCount: limit + 1) ?? Data()
        } catch {
            return .missing
        }
        return data.count > limit ? .tooLarge : .data(data)
    }

    // Write the .git file of the worktree again: "gitdir: <admin folder>". A link or another
    // file at its path goes first, and the write makes a new file, so it follows no link. A .git
    // folder is a repository of somebody's own: unlink refuses it, and so does the write.
    func writeGitFile(worktree: String, admin: String) throws(FileError) {
        guard isOwned(worktree + "/.git") else { throw Self.notOwned }
        unlink(worktree + "/.git")
        try writeNew(worktree + "/.git", Data("gitdir: \(admin)\n".utf8))
    }

    // The repositories with a folder in the repos folder, whether or not git is in it. A link isn't
    // one of Bifrost's clones.
    func clones() throws(FileError) -> [RepoName] {
        guard isFolder(root) else { return [] }
        var found: [RepoName] = []
        for owner in try names(in: root) where isFolder(root + "/" + owner) {
            for name in try names(in: root + "/" + owner)
            where isFolder(root + "/" + owner + "/" + name) {
                if let repo = RepoName(owner: owner, name: name) { found.append(repo) }
            }
        }
        return found
    }

    // Remove a clone. It first moves to <name>~deleting, and goes only when it's still clear there.
    // Else it moves back, and the result is false.
    func removeClone(_ clone: String, if isClear: (String) -> Bool) throws(FileError) -> Bool {
        let gone = clone + Self.deleting
        // What a removal that stopped left.
        if exists(gone) {
            guard isClear(gone) else { return false }
            try remove(gone)
        }
        try rename(clone, to: gone, exclusive: true)
        guard isClear(gone) else {
            try rename(gone, to: clone, exclusive: true)
            return false
        }
        try remove(gone)
        return true
    }

    // Remove what a clone or a removal that stopped left, and each owner with nothing in it. A
    // removal can have stopped before its last look, so what it left has to be clear too. A link
    // goes, never what it names. Anything else in the repos folder stays. A repos folder that is
    // missing or is a link gives nothing to remove.
    func removeLeftovers(if isClear: (String) -> Bool) throws(FileError) {
        guard isFolder(root) else { return }
        for owner in try names(in: root) {
            let folder = root + "/" + owner
            if isLeftover(folder) {
                try remove(folder)
                continue
            }
            guard isFolder(folder) else { continue }
            for name in try names(in: folder) where isLeftover(folder + "/" + name) {
                let left = folder + "/" + name
                guard !name.hasSuffix(Self.deleting) || isLink(left) || isClear(left) else {
                    continue
                }
                try remove(left)
            }
            rmdir(folder)
        }
    }

    // A link, the note of the Finder, or a folder that a clone or a removal didn't finish. No
    // repository has "~" in its name.
    private func isLeftover(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return isLink(path) || name == ".DS_Store" || name.hasSuffix(Self.deleting)
            || name.contains("~cloning")
    }

    // The real path of the path: the real path of its longest part that is there, with the rest
    // of the path after it.
    private static func realOf(_ path: String) -> String {
        var rest: [String] = []
        var at = path
        while true {
            if let real = RealPath.of(at) {
                return ([real] + rest).joined(separator: "/")
            }
            let up = (at as NSString).deletingLastPathComponent
            if up == at || up.isEmpty { return path }
            rest.insert((at as NSString).lastPathComponent, at: 0)
            at = up
        }
    }
}

// The identity, the size and the change times of the item at a path (lstat), or a missing item.
// A write, a new file or a delete at the path gives another stamp. The safety net of the worktree
// compares them (RepoStore.unknownChanges).
package struct PathStamp: Sendable, Equatable {
    // The device is not in the compare: a volume can get another number after a reboot, and the
    // inode and the times tell a changed file.
    package static func == (left: PathStamp, right: PathStamp) -> Bool {
        left.exists == right.exists && left.mode == right.mode && left.inode == right.inode
            && left.size == right.size && left.modified == right.modified
            && left.modifiedNanoseconds == right.modifiedNanoseconds
            && left.changed == right.changed
            && left.changedNanoseconds == right.changedNanoseconds
    }

    let exists: Bool
    let mode: UInt16
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modified: Int
    let modifiedNanoseconds: Int
    let changed: Int
    let changedNanoseconds: Int

    var isFile: Bool { exists && mode & UInt16(S_IFMT) == UInt16(S_IFREG) }

    // When its content was last written.
    var written: Date {
        Date(timeIntervalSince1970: Double(modified) + Double(modifiedNanoseconds) / 1e9)
    }

    // The stored form: nine whole numbers (a list). nil when the list is not one stamp. A stamp
    // keeps its meaning after a restart of Bifrost: the device, the inode and the times are
    // those of the file system.
    package var stored: JSONValue {
        .array([
            .int(exists ? 1 : 0), .int(Int(mode)), .int(Int(device)),
            .int(Int(bitPattern: UInt(inode))), .int(Int(size)), .int(modified),
            .int(modifiedNanoseconds), .int(changed), .int(changedNanoseconds),
        ])
    }

    package init?(stored value: JSONValue) {
        guard let list = value.array, list.count == 9 else { return nil }
        let numbers = list.compactMap(\.wholeNumber)
        guard numbers.count == 9, let mode = UInt16(exactly: numbers[1]) else { return nil }
        exists = numbers[0] == 1
        self.mode = mode
        device = Int64(numbers[2])
        inode = UInt64(UInt(bitPattern: numbers[3]))
        size = Int64(numbers[4])
        modified = numbers[5]
        modifiedNanoseconds = numbers[6]
        changed = numbers[7]
        changedNanoseconds = numbers[8]
    }

    package init(_ path: String) {
        var info = stat()
        exists = lstat(path, &info) == 0
        if !exists { info = stat() }
        mode = UInt16(info.st_mode)
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modified = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}

extension UInt32 {
    // The 8 hex digits of the number, in lower case.
    fileprivate var hexText: String {
        let digits = String(self, radix: 16)
        return String(repeating: "0", count: 8 - digits.count) + digits
    }
}
