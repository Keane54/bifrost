// The file calls on the folders of the clones and the copies (docs/behaviour/reviews.md, "Clones
// and trust"). A call that makes, writes, moves or removes something first checks that its path is
// below the repos folder or the one of the saved copies, also after each link above it resolves.
// The last part of a path does not resolve: a removal deletes a link, never the folder that it
// names.
import BifrostFoundation
import Darwin
import Foundation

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

// The names in a folder. nil when it changed during the read, and an error when it can't be read.
package typealias FolderRead = @Sendable (String) throws(FileError) -> [String]?

// Each call runs on the thread of the caller, so the callers run them on the blocking executor.
struct RepoFolders: Sendable {
    // The repos folder and the folder of the saved copies, with no "/" at the end.
    let root: String
    let saved: String
    // Runs after each change of the disk. A test copies the disk there, to see what a stop at that
    // moment leaves.
    var changed: @Sendable () -> Void = {}
    // Says when a change begins (true) and when it's over, whether it worked or not (false). A
    // folder goes file by file, so a test that reads the disk meanwhile sees half of it.
    var changing: @Sendable (Bool) -> Void = { _ in }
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
    // missing item is no failure. A tool can make a folder read-only, as Go does with its modules,
    // so a removal that fails opens those up and tries once more.
    func remove(_ path: String) throws(FileError) {
        guard isOwned(path) else { throw Self.notOwned }
        guard exists(path) else { return }
        changing(true)
        defer { changing(false) }
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            guard Self.openUp(path) else { throw FileError(error, call: .remove, path: path) }
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                throw FileError(error, call: .remove, path: path)
            }
        }
        changed()
    }

    // Make each folder at and below the path that you can't change one that you can. False when
    // there was none. It follows no link, and the system refuses a folder of another user.
    private static func openUp(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        var isOpened = false
        if info.st_mode & S_IRWXU != S_IRWXU {
            isOpened = fchmodat(
                AT_FDCWD, path, info.st_mode & 0o7777 | S_IRWXU, AT_SYMLINK_NOFOLLOW) == 0
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        for name in names where openUp(path + "/" + name) { isOpened = true }
        return isOpened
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
        changing(true)
        defer { changing(false) }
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
        changing(true)
        defer { changing(false) }
        guard Darwin.rename(from, to) == 0 else {
            throw .system(.rename(to: to), path: from, code: errno)
        }
        changed()
    }

    // Write a new file with mode 0600. The write follows no link and never replaces an item.
    func writeNew(_ path: String, _ data: Data) throws(FileError) {
        guard isOwned(path) else { throw Self.notOwned }
        changing(true)
        defer { changing(false) }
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
        changing(true)
        defer { changing(false) }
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
    // missing or is a link gives nothing to remove. One owner that fails doesn't stop the next.
    func removeLeftovers(if isClear: (String) -> Bool) throws(FileError) {
        guard isFolder(root) else { return }
        var failure: FileError?
        for owner in try names(in: root) {
            do throws(FileError) {
                try removeLeftovers(of: owner, if: isClear)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    private func removeLeftovers(
        of owner: String, if isClear: (String) -> Bool
    ) throws(FileError) {
        let folder = root + "/" + owner
        if isLeftover(folder) { return try remove(folder) }
        guard isFolder(folder) else { return }
        for name in try names(in: folder) where isLeftover(folder + "/" + name) {
            let left = folder + "/" + name
            guard !name.hasSuffix(Self.deleting) || isLink(left) || isClear(left) else { continue }
            try remove(left)
        }
        rmdir(folder)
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

    // The names in the folder, sorted. A missing folder has none, and that's the only thing that
    // looks like an empty one. A folder that can't be read, isn't one (a link too), or keeps
    // changing throws, as something may be deleted because there's nothing in it.
    func names(in path: String) throws(FileError) -> [String] {
        for _ in 0..<3 {
            if let names = try list(path) { return names.sorted() }
        }
        throw .other("The folder at \(path) keeps changing, so Bifrost can't tell what's in it.")
    }

    // One read of the folder: every name in it, or nil when it changed in the meantime.
    // next is readdir. A test makes it fail halfway.
    static func read(
        _ path: String, next: (UnsafeMutablePointer<DIR>) -> UnsafeMutablePointer<dirent>? = {
            readdir($0)
        }
    ) throws(FileError) -> [String]? {
        func fail(_ code: Int32 = errno) -> FileError { .system(.read, path: path, code: code) }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            let error = fail()
            if isAbsent(path) { return [] }
            throw error
        }
        guard let folder = fdopendir(descriptor) else {
            let error = fail()
            close(descriptor)
            throw error
        }
        defer { closedir(folder) }
        var (before, after) = (stat(), stat())
        guard fstat(descriptor, &before) == 0 else { throw fail() }
        var names: [String] = []
        while true {
            // readdir gives nil at the end and for an error, and only errno tells them apart.
            errno = 0
            guard let entry = next(folder) else { break }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
        guard errno == 0, fstat(descriptor, &after) == 0 else { throw fail() }
        let same =
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
            && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        return same ? names : nil
    }

    // The text of a small regular file, or nil.
    func text(_ path: String) -> String? {
        guard case .data(let data) = Self.readRegular(path, limit: 4096) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // Write a file of git's record through a new file, so a stop never leaves half of it.
    func replace(_ path: String, _ text: String) throws(FileError) {
        let new = path + ".bifrost"
        try remove(new)
        try writeNew(new, Data(text.utf8))
        try rename(new, to: path)
    }

    // A rename that never replaces an item, also not an empty folder.
    func rename(_ from: String, to: String, exclusive: Bool) throws(FileError) {
        guard exclusive else { return try rename(from, to: to) }
        guard isOwned(from), isOwned(to) else { throw Self.notOwned }
        changing(true)
        defer { changing(false) }
        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else {
            throw .system(.rename(to: to), path: from, code: errno)
        }
        changed()
    }
}
