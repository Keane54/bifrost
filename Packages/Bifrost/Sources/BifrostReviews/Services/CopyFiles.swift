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

    // The items, oldest first. A name with a dot first is the Finder's.
    func ids() -> [String] {
        folders.names(in: root).filter { !$0.hasPrefix(".") && folders.isFolder(item($0)) }
    }

    func notes() -> [CopyNote] { ids().compactMap(read) }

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

    // The items in the input folder of the PR that aren't Bifrost's or a round's own.
    func ownInput(_ pr: PRKey) -> [String] {
        let place = placeInput(pr)
        return folders.names(in: place).filter { !isBifrosts($0, in: place) }
    }

    // A round's files by name, and the build folder that Bifrost gave its Swift builds. A link with
    // that name isn't Bifrost's.
    private func isBifrosts(_ name: String, in place: String) -> Bool {
        let isFolder = folders.isFolder(place + "/" + name)
        return name == ReviewsLayout.buildFolder ? isFolder : RoundFiles.isOwn(name) && !isFolder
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
        for name in folders.names(in: place) where isBifrosts(name, in: place) {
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

    func isEmpty(_ id: String) -> Bool {
        folders.names(in: item(id)).allSatisfy { $0 == "saved.json" || $0 == ".DS_Store" }
    }

    // MARK: - Before the delete

    // Take away or give back the owner's right to write each file of the copy. A program that opens
    // a file by its number while git deletes the folder can't change it then, so its edit fails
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
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
            else { continue }
            let mode = writable ? info.st_mode | S_IWUSR : info.st_mode & ~S_IWUSR
            guard mode != info.st_mode else { continue }
            guard fchmodat(AT_FDCWD, path, mode & 0o7777, AT_SYMLINK_NOFOLLOW) == 0
                || errno == ENOENT
            else { throw .system(.setPermissions, path: path, code: errno) }
        }
        // git status only warns about a folder it can't read, so nobody would know what's in it.
        if let unread { throw unread }
        folders.changed()
    }
}

extension RepoFolders {
    // The names in the folder, sorted. A missing folder has none.
    func names(in path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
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
