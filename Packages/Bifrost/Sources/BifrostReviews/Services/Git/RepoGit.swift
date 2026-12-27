// The git runner of Reviews (docs/behaviour/reviews.md, "Running git"). It runs only the cases of
// the closed GitCommand enum, at a GitPlace that pins the repository, each with the safe config
// items and the network items before it, in an env with no GIT_ variable that could point git at
// another repository, index or config.
import BifrostFoundation
import Foundation

package struct RepoGit: Sendable {
    // The -c items of each command. A repository cannot run a hook or a file monitor. Paths stay as
    // they are in the output. gh gives the credentials, and no other helper runs. A symbolic link
    // of a PR becomes a plain file that holds the link text, so a session that reads its worktree
    // cannot follow a link out of it. git does not go into submodules. The items apply to each
    // command, so they also apply to a clone that an earlier version made. git starts no clean-up
    // of its own in the background, as that would go on after a quit (GitCommand.maintain).
    package static let config = SafeGit.config + [
        "-c", "core.quotePath=false", "-c", "credential.helper=", "-c",
        "credential.helper=!gh auth git-credential", "-c", "advice.detachedHead=false", "-c",
        "core.symlinks=false", "-c", "submodule.recurse=false", "-c", "maintenance.auto=false",
    ]
    // The -c items for the network, also for each command. The clones are partial clones, so
    // each command that reads a file (a checkout, a reset, a diff, a merge) can download it from
    // origin. With no gh login, git runs the askpass program of core.askPass or SSH_ASKPASS,
    // although GIT_TERMINAL_PROMPT is 0: an empty core.askPass stops both. Only https is allowed,
    // so no remote address can run a program (ext::, a file:// address with an upload program) or
    // use an SSH agent or key, which can show a prompt.
    package static let networkConfig = [
        "-c", "core.askPass=", "-c", "protocol.ssh.allow=never", "-c", "protocol.allow=never",
        "-c", "protocol.https.allow=always",
    ]
    package static let timeout = Duration.seconds(120), downloadTimeout = Duration.seconds(900)
    // A big repository on a slow line can take most of an hour, and it shows how far it is and
    // can be cancelled. One that has stalled ends long before (GitCommand.clone).
    package static let cloneTimeout = Duration.seconds(3600)
    // The time from the SIGTERM of a stop to the SIGKILL of a git that still runs. It is shorter
    // than the wait of the quit (QuitWait.limit, 2 s), so a quit ends each git of Reviews.
    package static let stopGrace = Duration.seconds(1)
    // The limit of stdout and of stderr. The status of a worktree with many new files can be long.
    package static let outputLimit = 16 * 1_048_576
    // The limit of the two listings of the submodule check (the whole index and the whole tree of
    // HEAD) and of the review window's list of files. Their size grows with the number of files. A
    // listing that passes the limit would make each commit of a large repository refused as
    // unchecked, and a very large pull request unreadable.
    package static let listingLimit = 256 * 1_048_576

    // The folders of Reviews: each git folder and work tree comes from them.
    package let layout: ReviewsLayout
    private let path: String
    private let environment: [String: String]
    // The items of a test home. They come before the safe items, so they cannot undo them.
    private let testHomeConfig: [String]
    private let runner: any CommandRunner
    // Where each repository comes from, once a store has said so (RepoStore).
    var address: (@Sendable (RepoName) -> URL)?
    private let locks = StaleLocks()

    // path: the git program, a path or a name on the PATH of the env. environment: the env of the
    // claude runs (the login PATH). identity: only for a test home, which has no git config of
    // the user.
    package init(
        path: String, environment: [String: String], layout: ReviewsLayout,
        identity: CommitIdentity? = nil, runner: any CommandRunner
    ) {
        self.init(
            path: path, environment: environment, layout: layout,
            testHomeConfig: identity?.configItems ?? [], runner: runner)
    }

    #if DEBUG
    // The -c item of a test home whose source repositories are local folders. A protocol item
    // with a name wins over protocol.allow, also when it comes first. Only a Debug build has it,
    // so no Release build can reach a local remote.
    package static let localRemotesConfig = ["-c", "protocol.file.allow=always"]

    // What a git runner of a Debug test home puts before each command.
    package static func testHomeConfig(
        _ identity: CommitIdentity?, localRemotes: Bool
    ) -> [String] {
        (identity?.configItems ?? []) + (localRemotes ? localRemotesConfig : [])
    }

    // A git runner of a Debug test home whose source repositories are local folders.
    package init(
        path: String, environment: [String: String], layout: ReviewsLayout,
        identity: CommitIdentity? = nil, localRemotesForTestHome: Bool, runner: any CommandRunner
    ) {
        self.init(
            path: path, environment: environment, layout: layout,
            testHomeConfig: Self.testHomeConfig(identity, localRemotes: localRemotesForTestHome),
            runner: runner)
    }
    #endif

    private init(
        path: String, environment: [String: String], layout: ReviewsLayout,
        testHomeConfig: [String], runner: any CommandRunner
    ) {
        self.path = path
        self.environment = SafeGit.environment(
            from: environment, adding: ["GIT_LFS_SKIP_SMUDGE": "1", "GCM_INTERACTIVE": "never"])
        self.layout = layout
        self.testHomeConfig = testHomeConfig
        self.runner = runner
    }

    // The full argv of a command at a place: the items of a test home, config, networkConfig, the
    // address, the pin of the repository and the command.
    package func arguments(for command: GitCommand, in place: GitPlace) -> [String] {
        testHomeConfig + Self.config + Self.networkConfig + keepingAddress(command, place)
            + place.arguments(layout) + (command.downloads ? GitCommand.stallLimit : [])
            + command.arguments
    }

    // A git config can send all of GitHub to ssh with an insteadOf rule, which Bifrost never uses.
    // git takes the rule with the longest match, so one for the whole address of the repository
    // keeps that one as it is, for a fetch, a push and what a partial clone downloads on the way.
    private func keepingAddress(_ command: GitCommand, _ place: GitPlace) -> [String] {
        let url: URL?
        switch (command, place) {
        case (.clone(let source), _): url = source
        case (_, .newClone): url = nil
        case (_, .clone(let repo)): url = address?(repo)
        case (_, .worktree(let pr)), (_, .saved(let pr, _)): url = address?(pr.repo)
        }
        guard let text = url?.absoluteString else { return [] }
        return [
            "-c", "url.\(text).insteadOf=\(text)", "-c", "url.\(text).pushInsteadOf=\(text)",
        ]
    }

    // Run the command at the place. A refused command (GitCommand.isRefused), a command that the
    // place does not allow, a command in a worktree that does not belong to its clone, and an add
    // (a held one too) or a commit in a worktree with a submodule (holdsSubmodule) start no git. A
    // CommitProof stands in for the listings of that check (see CommitProof). What can download a
    // lot gets a longer limit. git gets SIGTERM at a limit or a cancel, so that it removes its lock
    // files, and SIGKILL when it still runs at the end of stopGrace, and so does everything it
    // started, such as the download of a checkout. After a cancel, the run ends only when git
    // ended, so no git outlives its caller, and the caller can remove the folder of a stopped
    // clone. within: a lower limit. priority: how much it matters. When nobody says, that goes by
    // the task, so what's read ahead of you gives way.
    @concurrent package func run(
        _ command: GitCommand, in place: GitPlace, proof: CommitProof? = nil,
        within most: Duration? = nil, priority: QualityOfService? = nil,
        onStderr: (@Sendable (Data) -> Void)? = nil
    ) async -> ExecResult {
        guard !command.isRefused else { return Self.notRun("Bifrost won't run this git command.") }
        guard place.allows(command) else {
            return Self.notRun("Bifrost won't run this git command in this folder.")
        }
        if let pair = Self.pair(place, layout), !Self.names(pair.record, pair.copy) {
            return Self.notRun("Bifrost won't run git in a worktree that isn't part of its clone.")
        }
        await locks.clear(place, layout)
        switch (command, place) {
        // A held add gets the same guard and the same proof as a fix's add.
        case (.add, .worktree(let pr)), (.addHeld, .worktree(let pr)), (.commit, .worktree(let pr)):
            let clear: Bool
            if let proof, proof.pr == pr {
                // The index and the head of the worktree held no submodule at the proof. Only
                // Bifrost runs git there, and the session cannot write the git folder, so
                // nothing changes them between the proof and the add. The add changes the index,
                // so the commit looks at the index again. The add cannot change the head.
                switch command {
                case .add, .addHeld: clear = true
                default: clear = await holdsSubmodule(pr, listing: [.lsFilesStage([])]) == false
                }
            } else {
                clear = await holdsSubmodule(pr) == false
            }
            if !clear {
                return Self.notRun("Bifrost won't commit in a repository that has a submodule.")
            }
        default:
            break
        }
        let limit: Duration
        switch command {
        case .clone: limit = Self.cloneTimeout
        case .maintain: limit = Self.downloadTimeout
        default: limit = command.downloads ? Self.downloadTimeout : Self.timeout
        }
        let keepsBytes =
            switch command {
            case .blob, .find: true
            default: false
            }
        let output =
            switch command {
            case .headTree, .lsFilesStage([]), .marks, .fileList: Self.listingLimit
            default: Self.outputLimit
            }
        let run = Command(
            path, arguments(for: command, in: place), directory: place.folder(layout),
            environment: environment, timeout: min(limit, most ?? limit), killSignal: .terminate,
            terminateGrace: Self.stopGrace, outputLimit: output, waitsForEnd: true,
            keepsStdoutBytes: keepsBytes,
            priority: priority ?? (Task.currentPriority <= .utility ? .utility : nil),
            ownsGroup: true)
        if let onStderr { return await runner.run(run, onStderr: onStderr) }
        return await runner.run(run)
    }

    // True when the index or the head of the worktree holds a submodule (a gitlink, mode
    // 160000); nil when git cannot list them. A session can write the folder of a submodule, and
    // git can run a program of that folder: a commit with nothing staged looks into it, as a
    // status with no --ignore-submodules does. So Bifrost never commits in such a worktree.
    package func holdsSubmodule(_ pr: PRKey) async -> Bool? {
        await holdsSubmodule(pr, listing: [.lsFilesStage([]), .headTree])
    }

    // The same check for the given listings: the index, the head tree, or both.
    private func holdsSubmodule(_ pr: PRKey, listing: [GitCommand]) async -> Bool? {
        for command in listing {
            let result = await run(command, in: .worktree(pr))
            guard result.succeeded, let modes = Self.entryModes(result.stdout) else { return nil }
            if modes.contains("160000") { return true }
        }
        return false
    }

    // The one check of the submodule of a commit flow: the answer of holdsSubmodule, and a proof
    // when the answer is false.
    package func submoduleCheck(_ pr: PRKey) async -> (holds: Bool?, proof: CommitProof?) {
        let holds = await holdsSubmodule(pr)
        return (holds, holds == false ? CommitProof(pr: pr) : nil)
    }

    // Why a round couldn't commit or push a fix on this Mac, whatever the agent writes, or nil. A
    // round asks before the agent starts, as else all its work would be for nothing.
    package func commitRefusal(in repo: RepoName) async -> String? {
        let version = await run(.version, in: .clone(repo))
        if let found = version.stdout.firstMatch(of: /([0-9]+)\.([0-9]+)[0-9.]*/),
            let major = Int(found.1), let minor = Int(found.2), (major, minor) < (2, 40)
        {
            return "\(Self.tooOld), and this Mac has \(found.0)."
        }
        let identity = await run(.identity, in: .clone(repo))
        if case .exited(let code) = identity.end, code != 0 { return identity.gitReason }
        return nil
    }

    // merge-tree has --merge-base from there on, and check-attr --source.
    static let tooOld = "Bifrost needs git 2.40 or newer"
    static let noIdentity =
        "git has no name or email for commits, so set user.name and user.email first."

    // The mode of each entry of a listing of ls-files --stage -z or ls-tree -z, in which each
    // entry is the mode, a space, more fields, a tab and the path. nil for an output that does
    // not have this form.
    static func entryModes(_ output: String) -> [Substring]? {
        var modes: [Substring] = []
        for entry in output.split(separator: "\0") {
            guard entry.contains("\t"), let mode = entry.split(separator: " ").first else {
                return nil
            }
            modes.append(mode)
        }
        return modes
    }

    private static func notRun(_ text: String) -> ExecResult {
        ExecResult(.notStarted, stderr: text)
    }

    // True when the admin folder of the worktree in the clone names the worktree of the PR: its
    // gitdir file holds the path of <worktree>/.git (absolute, or relative to the admin folder).
    // The admin folder is in the git folder of the clone, which a session cannot write.
    func belongsToClone(_ pr: PRKey) -> Bool {
        Self.names(GitPlace.adminFolder(pr, layout), GitPlace.worktree(pr, layout))
    }

    // The admin folder and the worktree of a place that has them.
    private static func pair(_ place: GitPlace, _ layout: ReviewsLayout)
        -> (record: String, copy: String)?
    {
        switch place {
        case .newClone, .clone: nil
        case .worktree(let pr): (GitPlace.adminFolder(pr, layout), GitPlace.worktree(pr, layout))
        case .saved(let pr, let id):
            (GitPlace.savedRecord(pr, id, layout), GitPlace.savedCopy(pr, id, layout))
        }
    }

    private static func names(_ admin: String, _ worktree: String) -> Bool {
        let file = admin + "/gitdir"
        var info = stat()
        guard lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size < 4096,
            let data = FileManager.default.contents(atPath: file)
        else { return false }
        let text = String(decoding: data, as: UTF8.self).trimmed()
        guard !text.isEmpty else { return false }
        let named = URL(
            fileURLWithPath: text, relativeTo: URL(fileURLWithPath: admin, isDirectory: true)
        ).standardizedFileURL
        guard named.lastPathComponent == ".git",
            let named = RealPath.of(named.deletingLastPathComponent().path(percentEncoded: false)),
            let expected = RealPath.of(worktree)
        else { return false }
        return named == expected
    }
}

// The proof of one submodule check (RepoGit.submoduleCheck) of the worktree of one PR. With it,
// RepoGit adds with no new listing, and lists only the index before the commit. A proof is for
// one commit flow: the caller makes it, uses it for the add and the commit that follow at once,
// and drops it. It is not a cache, and only a successful check makes one.
package struct CommitProof: Sendable, Equatable {
    fileprivate let pr: PRKey

    fileprivate init(pr: PRKey) { self.pr = pr }
}
