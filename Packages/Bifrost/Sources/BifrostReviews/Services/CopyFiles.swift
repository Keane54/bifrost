// The folders of a finished copy of a PR and the steps that move it (docs/behaviour/reviews.md,
// "When a copy is finished"). A copy and git's record of it, the admin folder of the worktree, move
// together, so git still works in the copy and its place is free for a new one:
//
//   <clone>/.bifrost-worktrees/<number>  ->  saved/<id>/<repository>-<number>
//   <clone>/.git/worktrees/<number>      ->  <clone>/.git/worktrees/<id>
//   <clone>/.bifrost-io/<number>         ->  saved/<id>/input, when there's a file of yours in it
//
// Each step looks at what's there first, so after a stop at any point the same call goes on from
// there. Every call here blocks, so it runs on the blocking executor.
import BifrostFoundation
import Darwin
import Foundation

struct CopyFiles: Sendable {
    let layout: ReviewsLayout
    let folders: RepoFolders

    var root: String { layout.savedRoot.plainPath }
    func item(_ id: String) -> String { root + "/" + id }
    func note(_ id: String) -> String { item(id) + "/saved.json" }
    func input(_ id: String) -> String { item(id) + "/input" }

    static func copy(_ pr: PRKey, _ id: String, _ layout: ReviewsLayout) -> String {
        layout.savedRoot.plainPath + "/\(id)/\(pr.repo.name)-\(pr.number)"
    }
    static func record(_ pr: PRKey, _ id: String, _ layout: ReviewsLayout) -> String {
        GitPlace.gitFolder(pr.repo, layout) + "/worktrees/" + id
    }

    func copy(_ note: CopyNote) -> String { Self.copy(note.pr, note.id, layout) }
    func record(_ note: CopyNote) -> String { Self.record(note.pr, note.id, layout) }
    func place(_ pr: PRKey) -> String { GitPlace.worktree(pr, layout) }
    func placeRecord(_ pr: PRKey) -> String { GitPlace.adminFolder(pr, layout) }
    func placeInput(_ pr: PRKey) -> String {
        layout.inputFolder(pr.repo, number: pr.number).plainPath
    }

    // MARK: - The notes

    func save(_ note: CopyNote) throws(FileError) {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let path = self.note(note.id)
            guard folders.isOwned(path) else { throw RepoFolders.notOwned }
            // A move comes right after it, so the note has to be on the disk before that is.
            try JSONFile.write(
                try encoder.encode(note), to: URL(filePath: path, directoryHint: .notDirectory),
                steps: WriteSteps.system.syncingFolder())
        } catch {
            throw FileError(error, call: .save, path: self.note(note.id))
        }
        folders.changed()
    }

    // nil when it's missing or damaged. Such an item only shows in Settings, and nothing else
    // touches it.
    func read(_ id: String) -> CopyNote? {
        guard case .data(let data) = RepoFolders.readRegular(note(id), limit: 1_048_576) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let note = try? decoder.decode(CopyNote.self, from: data), note.id == id else {
            return nil
        }
        return note
    }

    // The items. A name with a dot first is the Finder's.
    func ids() throws(FileError) -> [String] {
        try folders.names(in: root).filter { !$0.hasPrefix(".") && folders.isFolder(item($0)) }
    }

    func notes() throws(FileError) -> [CopyNote] { try ids().compactMap(read) }

    // MARK: - What's in a place

    // True when git's record at the place of the PR is the one of this copy, which is in its place
    // or moved. A record that names nothing, or a folder that's gone, is damaged and still its own.
    // One that names a worktree somewhere else isn't.
    func hasRecord(_ pr: PRKey, movedTo copy: String? = nil) -> Bool {
        let record = placeRecord(pr)
        guard folders.isFolder(record) else { return false }
        guard let named = folders.text(record + "/gitdir")?.trimmed(), named.hasPrefix("/"),
            folders.exists(named)
        else { return true }
        let folder = (named as NSString).deletingLastPathComponent
        return RealPath.of(folder) == RealPath.of(copy ?? place(pr))
    }

    // True when somebody locked the copy with git worktree lock. git locks a new one itself while
    // it makes it, and a stop then leaves that lock.
    func isLocked(_ pr: PRKey) -> Bool {
        let lock = placeRecord(pr) + "/locked"
        return folders.exists(lock) && folders.text(lock)?.trimmed() != "initializing"
    }

    // The items in the input folder of the PR that aren't Bifrost's or a round's own. nil when
    // Bifrost can't tell, which counts as something of yours: a folder it can't read, or a link or
    // a file in its place.
    func ownInput(_ pr: PRKey) -> [String]? {
        let place = placeInput(pr)
        return try? folders.names(in: place).filter { !isBifrosts($0, in: place) }
    }

    // A round's files by name, the build folder that Bifrost gave its Swift builds, and the
    // Finder's own file, which is nobody's work. A link with the folder's name isn't Bifrost's.
    private func isBifrosts(_ name: String, in place: String) -> Bool {
        let isFolder = folders.isFolder(place + "/" + name)
        if name == ReviewsLayout.buildFolder { return isFolder }
        return (RoundFiles.isOwn(name) || name == ".DS_Store") && !isFolder
    }

    // MARK: - The move

    // Move what the note names to its item. True once the copy, its record and the input folder are
    // all there, as far as they exist.
    func move(_ note: CopyNote) throws(FileError) {
        let (copy, record) = (copy(note), record(note))
        if note.hasCopy, !folders.exists(copy), folders.exists(place(note.pr)) {
            try folders.rename(place(note.pr), to: copy, exclusive: true)
        }
        if !folders.exists(record), hasRecord(note.pr, movedTo: copy) {
            try folders.replace(placeRecord(note.pr) + "/gitdir", copy + "/.git\n")
            try folders.rename(placeRecord(note.pr), to: record, exclusive: true)
        }
        try pointBack(note)
        if note.takesInput, !folders.exists(input(note.id)) { try moveInput(note) }
    }

    // Point the .git file of the copy at its record. With no record git then refuses to run in
    // there, and never takes the record of the next copy for it. A .git folder is a repository of
    // somebody's own, so it stays.
    func pointBack(_ note: CopyNote) throws(FileError) {
        let copy = copy(note)
        guard folders.isFolder(copy), !folders.isFolder(copy + "/.git") else { return }
        let file = "gitdir: " + record(note)
        guard folders.text(copy + "/.git")?.trimmed() != file else { return }
        try folders.writeGitFile(worktree: copy, admin: record(note))
    }

    // A file of the user's keeps the whole folder. Bifrost's own go by name.
    func moveInput(_ note: CopyNote) throws(FileError) {
        let place = placeInput(note.pr)
        guard folders.exists(place) else { return }
        guard folders.isFolder(place) else {
            try folders.rename(place, to: input(note.id), exclusive: true)
            return
        }
        // It's Bifrost's own folder, so Bifrost may open it up again. When it still can't be read,
        // it stays whole.
        chmod(place, 0o700)
        for name in (try? folders.names(in: place)) ?? [] where isBifrosts(name, in: place) {
            try folders.remove(place + "/" + name)
        }
        // rmdir refuses a folder with anything in it, and that one is worth keeping.
        if rmdir(place) != 0 { try folders.rename(place, to: input(note.id), exclusive: true) }
        folders.changed()
    }

    // MARK: - What's in an item

    // True when nothing that the note names has moved yet.
    func neverLeft(_ note: CopyNote) -> Bool {
        let moved = [copy(note), record(note), input(note.id)].contains(where: folders.exists)
        guard !moved else { return false }
        return folders.exists(place(note.pr))
            || !note.hasCopy
                && [placeRecord(note.pr), placeInput(note.pr)].contains(where: folders.exists)
    }

    // What Show in Finder shows: the copy, or else the files made for you.
    func shown(_ note: CopyNote) -> String? {
        [copy(note), input(note.id)].first(where: folders.exists)
    }

    // Nothing but the note is in the item. Only a folder that could be read is empty.
    func isEmpty(_ id: String) -> Bool {
        guard let names = try? folders.names(in: item(id)) else { return false }
        return names.allSatisfy { $0 == "saved.json" || Self.isLeftover($0) }
    }

    // Not even a note is in the item: Bifrost stopped, or the disk was full, right after it made
    // the folder, and nothing had moved yet.
    func isUnused(_ id: String) -> Bool {
        guard let names = try? folders.names(in: item(id)) else { return false }
        return names.allSatisfy(Self.isLeftover)
    }

    // The Finder's file, and half a note.
    private static func isLeftover(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("saved.json.") && name.hasSuffix(".tmp")
    }

    func removeUnused() throws(FileError) {
        for id in try ids() where isUnused(id) { try folders.remove(item(id)) }
    }

    // MARK: - Before the delete

    // Take away or give back the owner's right to write each file of the copy. A program that opens
    // a file by its number while the folder goes can't change it then, so its edit fails
    // where somebody sees it. A file with another name elsewhere on the disk stays as it is: its
    // text outlives the copy, and the mode belongs to both names.
    func setWritable(_ writable: Bool, _ note: CopyNote) throws(FileError) {
        let folder = copy(note)
        guard folders.isOwned(folder) else { throw RepoFolders.notOwned }
        var unread: FileError?
        guard
            let walk = FileManager.default.enumerator(
                at: URL(filePath: folder, directoryHint: .isDirectory),
                includingPropertiesForKeys: nil, options: [],
                errorHandler: { file, error in
                    unread = FileError(error, call: .read, path: file.plainPath)
                    return true
                })
        else { return }
        for case let file as URL in walk {
            let path = file.path(percentEncoded: false)
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno != ENOENT {
                    unread = .system(.read, path: path, code: errno)
                }
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { continue }
            let mode = writable ? info.st_mode | S_IWUSR : info.st_mode & ~S_IWUSR
            guard mode != info.st_mode else { continue }
            guard fchmodat(AT_FDCWD, path, mode & 0o7777, AT_SYMLINK_NOFOLLOW) == 0
                || errno == ENOENT
            else { throw .system(.setPermissions, path: path, code: errno) }
        }
        if let unread { throw unread }
        folders.changed()
    }

    // MARK: - The delete

    // Delete the copy, one item after the other: a file only while it's the one that the last look
    // saw, and a folder only once it's empty. Whatever came or changed since stays, and so does
    // every folder above it. git's own delete takes such a file with it. True when all of it went.
    func delete(_ items: [CopyItem], of note: CopyNote) -> Bool {
        let place = copy(note)
        guard folders.isOwned(place), let copy = RealPath.of(place) else { return false }
        for item in items {
            let path = copy + "/" + item.path
            if let stamp = item.stamp {
                guard PathStamp(path) == stamp else { continue }
                // Never through a link, for a folder that was moved out and linked back.
                unlinkat(AT_FDCWD, path, AT_SYMLINK_NOFOLLOW_ANY)
            } else {
                Self.removeEmpty(path)
            }
            folders.changed()
        }
        Self.removeEmpty(copy)
        folders.changed()
        return !folders.exists(copy)
    }

    // The Finder's own file doesn't count. rmdir refuses anything else.
    private static func removeEmpty(_ folder: String) {
        guard rmdir(folder) != 0, errno == ENOTEMPTY else { return }
        unlink(folder + "/.DS_Store")
        rmdir(folder)
    }

    // MARK: - A clone

    // True when only git's own folder is left in the clone, wherever the clone is.
    func isBare(_ clone: String) -> Bool {
        func holds(_ folder: String, only names: Set<String>) -> Bool {
            guard let found = try? folders.names(in: folder) else { return false }
            return found.allSatisfy { names.contains($0) || $0 == ".DS_Store" }
        }
        let (copies, inputs) = (ReviewsLayout.worktreesFolder, ReviewsLayout.ioFolder)
        return holds(clone, only: [".git", copies, inputs])
            && holds(clone + "/" + copies, only: []) && holds(clone + "/" + inputs, only: [])
    }

    // True when git has no record of a copy in the clone either.
    func isEmptyClone(_ clone: String) -> Bool {
        isBare(clone) && (try? folders.names(in: clone + "/.git/worktrees")) == []
    }
}

// One thing in a copy, by its path from the top.
struct CopyItem: Sendable, Equatable {
    let path: String
    // nil for a folder.
    let stamp: PathStamp?
}

// What's in a copy, each item before the folder it's in. others: what git's index doesn't have.
struct CopyWalk: Sendable {
    var items: [CopyItem] = []
    var others: [String] = []
}

extension RepoFolders {
    // Every file of the index that's in the copy, with its stamp, and every folder that leads to
    // one or has nothing in it. It never goes into any other folder, as node_modules can be big.
    // The names compare without their case, since a Mac disk finds a file by either. .DS_Store is
    // the Finder's and counts for nothing.
    func walk(_ copy: String, index: [String], submodules: Set<String>) throws(FileError)
        -> CopyWalk
    {
        let files = Set((index + [".git"]).map { $0.lowercased() })
        var parents: Set<String> = []
        for path in index + submodules {
            var folder = Substring(path.lowercased())
            while let slash = folder.lastIndex(of: "/") {
                folder = folder[..<slash]
                guard parents.insert(String(folder)).inserted else { break }
            }
        }
        var walk = CopyWalk()
        func visit(_ folder: String?) throws(FileError) {
            for name in try names(in: folder.map { copy + "/" + $0 } ?? copy) {
                let path = folder.map { $0 + "/" + name } ?? name
                let key = path.lowercased()
                if isFolder(copy + "/" + path) {
                    if parents.contains(key), !submodules.contains(path) {
                        try visit(path)
                        walk.items.append(CopyItem(path: path, stamp: nil))
                    } else if let hollow = try hollow(path, in: copy) {
                        walk.items += hollow
                    } else {
                        walk.others.append(path)
                    }
                } else if files.contains(key) {
                    walk.items.append(CopyItem(path: path, stamp: PathStamp(copy + "/" + path)))
                } else if name != ".DS_Store" {
                    walk.others.append(path)
                }
            }
        }
        try visit(nil)
        return walk
    }

    // The folder with the folders in it, when there's nothing else in any of them. nil when there
    // is.
    private func hollow(_ path: String, in copy: String) throws(FileError) -> [CopyItem]? {
        var found: [CopyItem] = []
        for name in try names(in: copy + "/" + path) where name != ".DS_Store" {
            let inner = path + "/" + name
            guard isFolder(copy + "/" + inner), let more = try hollow(inner, in: copy) else {
                return nil
            }
            found += more
        }
        return found + [CopyItem(path: path, stamp: nil)]
    }
}

extension RepoFolders {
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
        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else {
            throw .system(.rename(to: to), path: from, code: errno)
        }
        changed()
    }
}
