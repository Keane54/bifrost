// A git that remembers. Tests that tell a story many times, each time cut off somewhere else, ask
// git the same questions over and over, and starting git is most of what they cost. So real git
// answers each different question once in a test run: the same command on folders with the same
// bytes. After that the answer comes from here, with the files that git changed. Anything else, a
// file that differs by a byte included, is another question and goes to real git.
//
// Looking at every file before each command costs nearly as much as git does. So it keeps its own
// list of them, which git's answers change, and a test that writes a file itself says so (touched).
// It looks for real around each command that may change something, when real git has to run it, and
// whenever check is called. A file that something else wrote shows then (surprises), so a world
// that checks at its end can't pass on an answer for the wrong files.
//
// Bifrost clears a finished copy in the background, also while a story runs git, and says when each
// change of the files begins and ends (changing). What a look or an answer saw meanwhile may be
// half of it, so that counts for nothing.
import BifrostFoundation
import CryptoKit
import Foundation
import Synchronization

final class KnownGit: CommandRunner {
    private struct Question: Hashable {
        var files: SHA256.Digest
        var command: [String]
        var input: Data?
    }
    // A file as it was, with a mark for the root of its world.
    private struct File: Sendable {
        var path: String
        var data: Data
        var known: Known
    }
    private struct Known: Sendable, Equatable {
        var hash: SHA256.Digest, mode: mode_t
    }
    private struct Answer: Sendable {
        var result: ExecResult
        var wrote: [File]
        var removed: [String]
    }
    // Changes with every write of the file, whatever its size and time say.
    private struct Stamp: Equatable {
        var inode: UInt64, size: Int64, mode: mode_t, changed: [Int]
    }
    private struct State {
        // The files as they should be, and the stamp of each that a look has read since.
        var files: [String: Known] = [:]
        var stamps: [String: Stamp] = [:]
        // Something may have changed them that git's answers don't tell, so only a look can.
        var isStale = true
        var surprises: Set<String> = []
        // How many changes go on now that git's answers don't tell, and how many there have been.
        var changing = 0, changes = 0
        // How many commands run now, and whether any two of these did at once. What each of them
        // changed can't be told then, so none of that is remembered.
        var running = 0, isMixed = false
    }

    // The commands that change no file. One that did would show as a surprise.
    private static let reads: Set<String> = [
        "cat-file", "rev-parse", "rev-list", "log", "for-each-ref", "merge-base", "ls-files",
        "ls-tree", "check-attr", "diff", "diff-tree", "--get-all", "var", "version",
    ]
    private static let answers = Mutex<[Question: Answer]>([:])
    private static let mark = "\u{1}root\u{1}"
    private let root: String
    // The folders whose own files git never reads, as Bifrost keeps what it knows there.
    private let skipped: Set<String>
    // A folder that Bifrost clears in the background, at any moment, so nothing about it is
    // remembered.
    private let apart: String
    private let state = Mutex(State())

    init(root: String, skipping folders: Set<String>, apart: String) {
        (self.root, skipped, self.apart) = (root, folders, apart)
    }

    // The files that something changed without git and without saying so.
    var surprises: [String] { state.withLock { $0.surprises.sorted() } }

    // The test has changed a file itself.
    func touched() { changes(by: 0) }

    // Bifrost begins to change a file itself, or it's done.
    func changing(_ isOn: Bool) { changes(by: isOn ? 1 : -1) }

    private func changes(by more: Int) {
        state.withLock {
            $0.isStale = true
            $0.changes += 1
            $0.changing += more
        }
    }

    // Nothing but git has changed a file since then.
    private func isQuiet(since changes: Int) -> Bool {
        state.withLock { $0.changing == 0 && $0.changes == changes }
    }

    // Look at every file, and give one word for all of them as they are.
    func check() -> String { look().map { "\($0.digest)" } ?? "unread \(UUID())" }

    func run(_ command: Command) async -> ExecResult {
        state.withLock {
            $0.running += 1
            if $0.running > 1 { $0.isMixed = true }
        }
        defer {
            state.withLock {
                $0.running -= 1
                if $0.running == 0 { $0.isMixed = false }
            }
        }
        // These may read the folder apart: by its name, or as git looks for each worktree.
        if ([command.directory ?? ""] + command.arguments).contains(where: {
            $0.contains(apart) || ["worktree", "gc"].contains($0)
        }) {
            defer { touched() }
            return await ProcessRunner().run(command)
        }
        // A stopped Bifrost gets what the real runner gives it.
        let changes = state.withLock { $0.changes }
        guard !Task.isCancelled, !isMixed, let files = known ?? look()?.digest,
            isQuiet(since: changes)
        else {
            touched()
            return await ProcessRunner().run(command)
        }
        var question = Question(files: files, command: words(command), input: command.input)
        if let answer = Self.answers.withLock({ $0[question] }), replay(answer) {
            return named(answer.result, Self.mark, root)
        }
        let isRead = !Self.reads.isDisjoint(with: command.arguments)
        if !isRead {
            guard let before = look() else {
                touched()
                return await ProcessRunner().run(command)
            }
            question.files = before.digest
            state.withLock { $0.isStale = true }
        }
        let result = await ProcessRunner().run(command)
        guard case .exited(let code) = result.end, code < 128, !Task.isCancelled, !isMixed,
            let after = isRead ? (files, [], []) : look(), isQuiet(since: changes)
        else {
            touched()
            return result
        }
        let answer = Answer(
            result: named(result, root, Self.mark), wrote: after.wrote, removed: after.removed)
        Self.answers.withLock { $0[question] = answer }
        return result
    }

    private var isMixed: Bool { state.withLock { $0.isMixed } }
    private var known: SHA256.Digest? {
        state.withLock { $0.isStale ? nil : Self.digest($0.files) }
    }

    private func words(_ command: Command) -> [String] {
        let environment = (command.environment ?? [:]).sorted { $0.key < $1.key }
        return
            ([command.executable, command.directory ?? "", "\(command.keepsStdoutBytes)"]
            + command.arguments + environment.map { "\($0.key)=\($0.value)" })
            .map { $0.replacing(root, with: Self.mark) }
    }

    private func named(_ result: ExecResult, _ old: String, _ new: String) -> ExecResult {
        var result = result
        result.stdout = result.stdout.replacing(old, with: new)
        result.stderr = result.stderr.replacing(old, with: new)
        result.stdoutBytes = result.stdoutBytes?.replacing(Data(old.utf8), with: Data(new.utf8))
        return result
    }

    // MARK: - The folders

    // Every file below the root as it is now, and what changed since the last look. nil when one
    // can't be read, for example as git is still at it.
    private func look() -> (digest: SHA256.Digest, wrote: [File], removed: [String])? {
        let changes = state.withLock { $0.changes }
        guard let now = stamps() else { return nil }
        return state.withLock { state in
            var wrote: [File] = []
            for (path, stamp) in now where state.stamps[path] != stamp {
                guard var data = FileManager.default.contents(atPath: root + "/" + path) else {
                    return nil
                }
                data.replace(Data(root.utf8), with: Data(Self.mark.utf8))
                state.stamps[path] = stamp
                let known = Known(hash: SHA256.hash(data: data), mode: stamp.mode)
                if state.files[path] == known { continue }
                state.files[path] = known
                wrote.append(File(path: path, data: data, known: known))
            }
            let removed = state.files.keys.filter { now[$0] == nil }
            for path in removed { (state.files[path], state.stamps[path]) = (nil, nil) }
            if !state.isStale {
                state.surprises.formUnion(wrote.map(\.path) + removed.map { "\($0) is gone" })
            }
            state.isStale = state.changing > 0 || state.changes != changes
            return (Self.digest(state.files), wrote, removed)
        }
    }

    private static func digest(_ files: [String: Known]) -> SHA256.Digest {
        var all = SHA256()
        for (path, file) in files.sorted(by: { $0.key < $1.key }) {
            all.update(data: Data("\(path)\0\(file.mode)\0".utf8))
            file.hash.withUnsafeBytes { all.update(bufferPointer: $0) }
        }
        return all.finalize()
    }

    private func stamps() -> [String: Stamp]? {
        guard let name = strdup(root) else { return nil }
        defer { free(name) }
        var names: [UnsafeMutablePointer<CChar>?] = [name, nil]
        guard let walk = fts_open(&names, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(walk) }
        var stamps: [String: Stamp] = [:]
        while let entry = fts_read(walk) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_F, FTS_SL, FTS_DEFAULT:
                let path = String(cString: entry.pointee.fts_path)
                if skipped.contains((path as NSString).deletingLastPathComponent) { continue }
                let info = entry.pointee.fts_statp.pointee
                stamps[String(path.dropFirst(root.count + 1))] = Stamp(
                    inode: info.st_ino, size: info.st_size, mode: info.st_mode,
                    changed: [
                        info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec,
                        info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec,
                    ])
            case FTS_D where String(cString: entry.pointee.fts_path) == apart:
                fts_set(walk, entry, FTS_SKIP)
            case FTS_NS, FTS_ERR, FTS_DNR: return nil
            default: break
            }
        }
        return stamps
    }

    // Change the files as git did. false: that didn't work, so real git has to.
    private func replay(_ answer: Answer) -> Bool {
        state.withLock {
            for file in answer.wrote {
                ($0.files[file.path], $0.stamps[file.path]) = (file.known, nil)
            }
            for path in answer.removed { ($0.files[path], $0.stamps[path]) = (nil, nil) }
        }
        let fm = FileManager.default
        for file in answer.wrote {
            let path = root + "/" + file.path
            let data = file.data.replacing(Data(Self.mark.utf8), with: Data(root.utf8))
            try? fm.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            unlink(path)
            guard fm.createFile(atPath: path, contents: data),
                chmod(path, file.known.mode & 0o7777) == 0
            else { return false }
        }
        for path in answer.removed { unlink(root + "/" + path) }
        return true
    }
}
