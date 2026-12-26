// The steps of a turn that the request round, the conflict round and the CI round share. The
// rounds run a turn in the one request session of a PR (docs/behaviour/reviews.md, "PR
// sessions"), and each must keep the work of the user. Each rule of that work lives here once:
// the check of the work of a person (the safety net before the round changes the worktree, and
// the check before a commit), the sandbox of the turn, the wait for the end of the turn with its
// record, and the reset after the turn (also for RoundWrites). A round keeps its own texts, its
// own result check and its own stops, and it passes them in.
import BifrostFoundation
import BifrostSessions
import Foundation
import OSLog

@MainActor
struct RequestSessionTurn {
    // How the wait for the end of a turn stopped before it gave an answer. The worktree is
    // already reset when it is timeout or sessionEnded.
    enum Stopped: Error {
        // The time limit passed. The session is stopped.
        case timeout
        // The session went, or the wait for it failed. Nobody stopped it: Stop session cancels the
        // task.
        case sessionEnded
        // The task was cancelled (a halt or a quit). The worktree is not reset.
        case halted
    }

    // The kind of the round. Each rule that differs between the rounds comes from it, with no
    // default: a new kind must name its rule in each switch.
    enum Kind {
        case request
        // The conflicted files of the merge. They count as the round's however its turn ends, as
        // the round made them on a merge of its own.
        case conflict(Set<String>)
        case ci
    }

    // The work of a person in the worktree of the PR (personWork).
    enum PersonWork: Equatable {
        case none
        // An own request file of the user waits.
        case ownRequest
        // Changes that no round made, sorted.
        case changes([String])
        // git did not show the changes.
        case unreadable
    }

    // How the reset finds out whether a person uses the session.
    enum SessionUse {
        // The session of the round, by its ID.
        case session(String)
        // The request session of the PR.
        case request
    }

    // What the end of a turn gave.
    struct TurnEnded<Answer: Sendable> {
        // The value of the last result that passed the check of the round, or nil.
        var accepted: Answer?
        // True when the session showed a prompt. The session is stopped.
        var blocked: Bool
        // True when an own request file of the user waited at the end of the turn.
        var ownRequest: Bool
    }

    private static let logger = Logger(bifrost: "reviews")

    let pr: PRKey
    let kind: Kind
    let repos: RepoStore
    let sessions: PRSessions
    let own: OwnRequests
    let skills: URL
    // The home of the user in the user database, which holds the secret paths of the sandbox.
    let userHome: URL
    let model: ModelChoice
    // A wait on the clock of the writes (RoundWrites.wait).
    let wait: (Duration) async -> Void

    func outgoing() -> OutgoingCheck { sessions.outgoing(home: userHome) }

    // MARK: - Before the turn

    // The one check of the work of a person in the worktree of the PR: an own request file of
    // the user that waits, else the changes that no round made (WorkingCopies.unknownChanges). Each
    // round maps it to its own stops, before it changes the worktree (checkWorktree) and before
    // it commits.
    func personWork() async -> PersonWork {
        if await own.waits(pr) { return .ownRequest }
        guard let unknown = await untilRead({ await repos.copies.unknownChanges(pr) })
        else { return .unreadable }
        return unknown.isEmpty ? .none : .changes(unknown)
    }

    // The safety net before the round changes the worktree: an own request of the user goes
    // first (ownRequestWaits), and changes that no round made stay (changesNotOnGitHub, with the
    // sorted files in onUnknown). In both cases the round changes nothing.
    func checkWorktree(onUnknown: ([String]) -> Void) async throws(RoundFailure) {
        switch await personWork() {
        case .none:
            return
        case .ownRequest:
            throw .ownRequestWaits
        case .unreadable:
            throw .prepareFailed(StepReason("git didn't show the changes in Bifrost's copy."))
        case .changes(let unknown):
            onUnknown(unknown)
            Self.logger.notice(
                """
                The copy of \(self.pr.text, privacy: .private) has \
                \(unknown.count, privacy: .public) changes that no round made, so the \
                \(self.noun, privacy: .public) does not start.
                """)
            throw .changesNotOnGitHub
        }
    }

    // The sandbox of the turn. Claude Code compares real paths, so the rules name the real paths
    // of the folders and --add-dir gets the real path of the input folder. With no real path or
    // no settings, a rule can miss its path, so the session does not start. A path that Claude
    // Code would read as a pattern leaves the home open, so the round says that instead. The
    // folders of the build tools come from the disk and the environment of the sessions of now.
    func sandboxTurn(
        worktree: WorktreePlace, resultFile: URL, prompt: String
    ) async throws(RoundFailure) -> MineTurn {
        let (clonePath, treePath, folderPath, reviewsPath, homePath) = (
            repos.layout.clone(pr.repo).plainPath, worktree.url.plainPath,
            resultFile.deletingLastPathComponent().plainPath,
            repos.layout.folder.plainPath, userHome.plainPath
        )
        let (environment, added) = (sessions.environment, sessions.addedFolders)
        let found = await BlockingExecutor.run { () -> (SessionPaths, RoundAccess)? in
            guard let clone = RealPath.of(clonePath), let tree = RealPath.of(treePath),
                let folder = RealPath.of(folderPath), let reviews = RealPath.of(reviewsPath),
                let home = RealPath.of(homePath)
            else { return nil }
            let paths = SessionPaths(
                clone: clone, worktree: tree, inputFolder: folder, reviews: reviews, home: home)
            let finder = RoundAccessFinder(home: home, environment: environment, added: added)
            return (paths, finder.find())
        }
        guard let (paths, access) = found else {
            throw .startFailed(StepReason("Bifrost couldn't find one of the session's folders."))
        }
        guard paths.canCloseHome else { throw .homeStaysOpen }
        guard let settings = RequestSandbox.settings(paths, access: access) else {
            throw .startFailed(StepReason("Bifrost couldn't write the settings of its sandbox."))
        }
        let turn = MineTurn(
            pr: pr, model: model,
            inputFolder: URL(filePath: paths.inputFolder, directoryHint: .isDirectory),
            skills: skills, settings: settings, prompt: prompt, worktree: worktree)
        // The session reads what it can't use before it runs a check. With other settings a place
        // that was refused may work, so the list starts again.
        let round = Self.roundID(resultFile)
        if sessions.hasOtherFlags(turn) { await sessions.forgetRefused(pr) }
        let before = sessions.refusedBefore(pr)
        guard let file = access.file(refusedBefore: before, home: paths.home) else {
            throw .inputFailed(StepReason("Bifrost couldn't write what the session can reach."))
        }
        do throws(RepoError) {
            try await repos.copies.writeInput(pr, [("access-\(round).json", file)])
        } catch {
            throw .inputFailed(StepReason(error.message))
        }
        return turn
    }

    // The turn in the one session of the PR. A prepared turn that waits again checks the worktree
    // again before its next send (checkWorktree, in recheck). answersYou: the round takes an
    // answer or notes of the user (PRSessions.beginTurn).
    func begin(
        answersYou: Bool,
        prepare: () async throws(RoundFailure) -> MineTurn,
        recheck: () async throws(RoundFailure) -> Void
    ) async throws(RoundFailure) -> BegunTurn {
        let worktree = repos.layout.worktree(pr.repo, number: pr.number)
        do throws(RoundFailure) {
            let begun = try await sessions.beginTurn(
                pr, worktree: worktree, answersYou: answersYou, prepare: prepare,
                recheck: recheck)
            own.turnBegan(pr)
            return begun
        } catch {
            switch error {
            // The round sent nothing, so what's in the copy or still runs is the user's.
            case .ownRequestWaits, .changesNotOnGitHub, .sessionBusy: break
            default: own.turnBegan(pr)
            }
            throw error
        }
    }

    // A step of the repo store in the preparation of the turn. A failure keeps its reason for the
    // row and the Event log.
    static func repoStep<Value>(_ step: () async throws(RepoError) -> Value)
        async throws(RoundFailure) -> Value
    {
        do throws(RepoError) {
            return try await step()
        } catch {
            throw .prepareFailed(StepReason(error.message))
        }
    }

    // The start of a turn on the clock of the sessions, for a round that went on after a restart.
    func resumedStart(since startedAt: Date, now: Date) -> Duration {
        sessions.time - Duration.seconds(max(now.timeIntervalSince(startedAt), 0))
    }

    // MARK: - The end of the turn

    // The wait for the end of the turn on the result file, then its record (afterTurn). A session
    // that shows a prompt is stopped, and its answer counts only when it is good. A cancel ends
    // the wait. The record runs in a task of its own, so git still runs, and the reset of the
    // stop can use it. A time out gets its record before the stop of the session, or after it
    // (a conflict round: Claude can still write until the stop). reset runs after a time out and
    // after a cancel that is not a halt (stoppedIt: true after a time out). listed: the files that
    // a good answer says the turn changed. With no good answer none are, so what the turn left
    // stays in the copy like the work of a person. refusal: why check refused a file, for the one
    // correction of a turn that began in this run of Bifrost (PRSessions.waitForTurnEnd).
    func waitForEnd<Answer: Sendable>(
        session: String, startedAt: Duration, resultFile: URL, begun: SessionRow?,
        check: @escaping @Sendable (Data) -> Answer?,
        refusal: @escaping @Sendable (Data) -> ResultRefusal?, listed: (Answer) -> Set<String>,
        reset: (_ stoppedIt: Bool) async -> Void
    ) async throws(Stopped) -> TurnEnded<Answer> {
        do throws(RoundFailure) {
            let end: TurnEnd<Answer>
            do throws(RoundFailure) {
                end = try await sessions.waitForTurnEnd(
                    id: session, startedAt: startedAt, resultFile: resultFile,
                    limit: ReviewRounds.limit, begun: begun, check: check,
                    refusal: begun == nil ? nil : refusal)
            } catch {
                if !(recordsAfterStop && error == .timeout) {
                    _ = await Task { await self.afterTurn(listed: []) }.value
                }
                throw error
            }
            let good =
                switch end {
                case .ended(let answer), .blocked(let answer): answer
                }
            let ownRequest = await afterTurn(listed: good.map(listed) ?? [])
            switch end {
            case .ended(let answer):
                if !ownRequest { own.isAtRest(pr) }
                // With an own request the command can be the user's.
                if answer != nil, !ownRequest { sessions.turnEnded(id: session) }
                if answer != nil { await noteChecks(session: session, resultFile: resultFile) }
                return TurnEnded(accepted: answer, blocked: false, ownRequest: ownRequest)
            case .blocked(let answer):
                // A session of a round must never ask. Its result counts only when it is good.
                await sessions.stop(id: session)
                if answer != nil { await noteChecks(session: session, resultFile: resultFile) }
                return TurnEnded(accepted: answer, blocked: true, ownRequest: ownRequest)
            }
        } catch .timeout {
            await sessions.stop(id: session)
            if recordsAfterStop { _ = await afterTurn(listed: []) }
            await reset(true)
            throw .timeout
        } catch {
            if Task.isCancelled { throw .halted }
            await reset(false)
            throw .sessionEnded
        }
    }

    // The most of Claude Code's record of a session that Bifrost reads for one turn, from its end.
    private static let recordLimit = 16 * 1024 * 1024

    // The ID of the round in the names of its files (RoundFiles).
    private static func roundID(_ resultFile: URL) -> String {
        String(resultFile.deletingPathExtension().lastPathComponent.dropFirst("result-".count))
    }

    // What the user should know about the checks of the turn (ChecksNote), from the result file and
    // from Claude Code's own record of the session. It reads the result again only for this note,
    // and nothing it finds changes what the round does with a fix.
    private func noteChecks(session: String, resultFile: URL) async {
        let limit = RequestResult.maxBytes
        guard case .data(let data) = await repos.copies.readResult(at: resultFile, limit: limit)
        else { return }
        let claim = ChecksClaim(data)
        let text = await record(of: session)
        let (environment, added) = (sessions.environment, sessions.addedFolders)
        let (homePath, marker) = (userHome.plainPath, "input-\(Self.roundID(resultFile)).json")
        let before = sessions.refusedBefore(pr)
        let note = await BlockingExecutor.run { () -> ChecksNote? in
            guard let home = RealPath.of(homePath) else { return nil }
            let access = RoundAccessFinder(home: home, environment: environment, added: added)
                .find()
            let record = text.flatMap {
                RoundRecord($0, marker: marker, access: access, home: home) {
                    FileManager.default.fileExists(atPath: $0)
                }
            }
            return ChecksNote(
                claim, record: record, access: access, home: home, before: before)
        }
        await sessions.keepNote(note, for: pr)
    }

    // The end of Claude Code's record of the session, or nil when Bifrost can't read it.
    private func record(of session: String) async -> String? {
        let projects = ClaudeFiles(home: userHome, environment: sessions.environment).projects
        guard let row = sessions.anyRow(id: session),
            let file = await TranscriptReader.transcript(of: row, projects: projects),
            let size = await TranscriptReader.size(of: file)
        else {
            Self.logger.notice("Bifrost couldn't find the record of a round's session.")
            return nil
        }
        // The file can grow a little between the two reads.
        let start = max(size - Self.recordLimit, 0)
        return try? await TranscriptReader.tail(of: file, after: start, limit: Self.recordLimit * 2)
            .text
    }

    // At the end of the turn, the files that the result lists (and the conflicted files, for a
    // conflict round) are changes of the round, so a reset can remove them
    // (WorkingCopies.markTurn). A reset never removes any other change, as a person may have saved
    // it while the turn ran. An own request file shows that a request of the user ran in the turn.
    // Then no change counts as a change of the round, no reset removes the changes of the user, and
    // the result is true. A request round and a CI round leave the file for after the round, when
    // its change waits for the user (a CI round then does not commit its fix). A conflict round
    // refuses the file itself.
    func afterTurn(listed: Set<String>) async -> Bool {
        guard await own.waits(pr) else {
            let files =
                switch kind {
                case .request, .ci: listed
                case .conflict(let conflicted): conflicted
                }
            await repos.copies.markTurn(pr, listed: files)
            return false
        }
        switch kind {
        case .conflict:
            Self.logger.notice(
                """
                The turn of a conflict round of \(self.pr.text, privacy: .private) left an own \
                request file, so Bifrost keeps the worktree.
                """)
        case .request:
            Self.logger.notice(
                """
                The turn of a round of \(self.pr.text, privacy: .private) left an own request \
                file, so Bifrost keeps the worktree.
                """)
        case .ci:
            Self.logger.notice(
                """
                The turn of a CI round of \(self.pr.text, privacy: .private) left an own request \
                file, so Bifrost keeps the worktree and doesn't push the fix.
                """)
        }
        return true
    }

    // MARK: - After the turn

    // The waits before the second and the third try of a step after the turn.
    private static let gaps: [Duration] = [.seconds(5), .seconds(20)]

    // A step after the turn that can fail for a moment, such as a read of GitHub. The work of the
    // whole turn hangs on it, so it gets two more tries before a reset takes that work away.
    func trying<Value, Failure: Error>(
        again passes: (Failure) -> Bool, _ step: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        for gap in Self.gaps {
            do throws(Failure) {
                return try await step()
            } catch {
                guard passes(error), !Task.isCancelled else { throw error }
            }
            await wait(gap)
        }
        return try await step()
    }

    // The same for a read of the copy, which is nil when git fails.
    func untilRead<Value>(_ read: () async -> Value?) async -> Value? {
        for gap in Self.gaps {
            if let value = await read() { return value }
            if Task.isCancelled { return nil }
            await wait(gap)
        }
        return await read()
    }

    // Reset the worktree, so the files of the session go. A person can use the session after its
    // turn: while its row works or shows a box (inUse), the reset does not run. The reset also
    // does not run while the worktree has a change that no round made (WorkingCopies.resetIfKnown).
    // stoppedIt: the round stopped the session (a time limit or a prompt), so no person uses it,
    // also while a list still shows its row. A session in a terminal didn't stop
    // (PRSessions.stop). The result is true when the reset ran.
    @discardableResult
    func reset(to commit: CommitID? = nil, use: SessionUse, stoppedIt: Bool) async -> Bool {
        let (inUse, inTerminal) =
            switch use {
            case .session(let id): (sessions.inUse(id: id), sessions.isInTerminal(id: id))
            case .request: (sessions.requestInUse(pr), sessions.isInTerminal(pr, .request))
            }
        return await Self.resetUnlessInUse(
            pr, to: commit, repos: repos, inUse: inUse, stoppedIt: stoppedIt && !inTerminal)
    }

    // The one reset rule of the rounds and of their writes (RoundWrites): while a person can use
    // the session (inUse) the worktree stays, unless the round stopped the session (stoppedIt).
    // Else the reset runs only when the worktree has no change that no round made
    // (WorkingCopies.resetIfKnown). The result is true when the reset ran.
    @discardableResult
    static func resetUnlessInUse(
        _ pr: PRKey, to commit: CommitID?, repos: RepoStore, inUse: Bool, stoppedIt: Bool
    ) async -> Bool {
        if !stoppedIt, inUse {
            logger.notice(
                """
                A person uses the session of \(pr.text, privacy: .private), so Bifrost keeps its \
                worktree as it is.
                """)
            return false
        }
        return await repos.copies.resetIfKnown(pr, to: commit)
    }

    // A conflict round records a timed-out turn after the stop of the session.
    private var recordsAfterStop: Bool {
        switch kind {
        case .request, .ci: false
        case .conflict: true
        }
    }

    private var noun: String {
        switch kind {
        case .request: "round"
        case .conflict: "conflict round"
        case .ci: "CI round"
        }
    }
}
