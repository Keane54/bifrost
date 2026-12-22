// The move of a copy of a PR out of its place (docs/behaviour/reviews.md, "Moving a copy away").
// Bifrost never deletes a copy, because a file or a commit can arrive after its last look. It moves
// the folder and git's record of it (the admin folder of the worktree) to a new name instead, so a
// program that stands in the copy writes on in there, git still works in it, and the record keeps
// each commit that HEAD was at.
//
// The steps are the lock, the folder, the path in the record, the record and the .git file. The
// lock is git's own "locked" file: git never prunes a locked record. Its text says how far the move
// is, so finish can end a move that a stop of Bifrost cut off:
// - moving: the copy is on its way out. With the folder at its new name, finish puts it back, or
//   leaves it there when something else took its place. With the folder gone, it's in the Trash.
// - returning: the copy is on its way back, and finish goes on with that.
// - moved: the move is done. Only this text stays, also for a copy that Put Back brings back from
//   the Trash, so Bifrost leaves that one alone.
import BifrostFoundation
import Darwin
import Foundation

// Where a copy goes that Bifrost cleans up. The app gives the Trash of the user.
package struct CopyTrash: Sendable {
    // Move the folder, and give the name that it has there.
    let take: @Sendable (_ folder: URL) throws -> String

    package static let system = CopyTrash { folder in
        var placed: NSURL?
        try FileManager.default.trashItem(at: folder, resultingItemURL: &placed)
        return placed?.lastPathComponent ?? folder.lastPathComponent
    }

    #if DEBUG
    // A folder that stands in for the Trash, for the tests and a test home.
    package static func folder(_ trash: URL) -> CopyTrash {
        CopyTrash { folder in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let place = trash.appending(
                path: folder.lastPathComponent, directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: folder, to: place)
            return place.lastPathComponent
        }
    }
    #endif
}

// The work in a copy that is nowhere else, so the copy stays.
package enum CopyWork: Sendable, Equatable {
    // Changed and new files, sorted. Nobody can tell a file of the user from one of the agent.
    case files([String])
    // HEAD is at a commit of the user that GitHub lacks.
    case commit
    // The user asked for a change that Bifrost hasn't sent yet.
    case ownRequest
    // git can't read the copy, so nobody knows.
    case unreadable
}

struct CopyMove: Sendable {
    enum Phase: String { case moving, returning, moved }

    // What finish found, for the Event log.
    enum Finished: Sendable, Equatable {
        // The copy stays at this path, because something else is in its place.
        case aside(String)
        // The copy went to the Trash with this name before Bifrost stopped.
        case trashed(String)
    }

    let folders: RepoFolders
    let pr: PRKey
    // <clone>/.bifrost-worktrees and <clone>/.git/worktrees
    private let copies: String
    private let records: String

    init(_ pr: PRKey, layout: ReviewsLayout, folders: RepoFolders) {
        self.folders = folders
        self.pr = pr
        copies = (GitPlace.worktree(pr, layout) as NSString).deletingLastPathComponent
        records = (GitPlace.adminFolder(pr, layout) as NSString).deletingLastPathComponent
    }

    // The place of the copy, and of its record: both are named after the number of the PR.
    private var own: String { String(pr.number) }
    func copy(_ name: String) -> String { copies + "/" + name }
    // git builds ref names from the name of a record, and those can't hold "~".
    private func record(_ name: String) -> String {
        records + "/" + name.replacing("~", with: "-")
    }

    // The folders of a copy at another name: git's record of it, and the copy.
    static func paths(_ pr: PRKey, _ name: String, _ layout: ReviewsLayout)
        -> (record: String, copy: String)
    {
        let move = CopyMove(pr, layout: layout, folders: RepoFolders(root: ""))
        return (move.record(name), move.copy(name))
    }

    // The name of a copy with nothing in it, as the user finds it in the Trash.
    static func trashName(_ pr: PRKey, at time: Date) -> String {
        let format = Date.VerbatimFormatStyle(
            format: """
                \(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\
                \(minute: .twoDigits)\(second: .twoDigits)-\(secondFraction: .fractional(3))
                """,
            timeZone: .current, calendar: Calendar(identifier: .gregorian))
        return "\(pr.repo.owner)-\(pr.repo.name)-\(pr.number)-\(time.formatted(format))"
    }

    // The name of a copy or a folder with work in it, beside the place that it had.
    static func keptName(_ pr: PRKey, at time: Date) -> String {
        "\(pr.number)~kept-\(Int(time.timeIntervalSince1970 * 1000))"
    }

    // MARK: - Out and back

    // Move the copy and its record to the name. The record says moving until settle. A folder that
    // has no record moves alone.
    func out(to name: String) throws(FileError) {
        if folders.isFolder(record(own)) { try mark(own, .moving, name) }
        try folders.rename(copy(own), to: copy(name))
        try point(to: name)
    }

    // The steps of a move after the folder is at its name, each done again when it was done.
    private func point(to name: String) throws(FileError) {
        if folders.isFolder(record(own)), !folders.exists(record(name)) {
            try folders.replace(record(own) + "/gitdir", copy(name) + "/.git\n")
            try folders.rename(record(own), to: record(name))
        }
        // With no record the file names nothing, so git refuses to run in there. Without the file,
        // git would find the clone above it, or the copy that takes the place next. A .git folder
        // is a repository of the user's own.
        if !folders.isFolder(copy(name) + "/.git") {
            try folders.writeGitFile(worktree: copy(name), admin: record(name))
        }
    }

    // The move is done: the copy stays at its name, or went to the Trash.
    func settle(_ name: String) throws(FileError) {
        if folders.isFolder(record(name)) { try mark(name, .moved, name) }
    }

    // Put the copy back in its place. False when something else is there by now: the copy then
    // stays at its name.
    func back(from name: String) throws(FileError) -> Bool {
        let at = folders.isFolder(record(name)) ? name : own
        try mark(at, .returning, name)
        if folders.isFolder(copy(name)) {
            guard at == own || !folders.exists(record(own)), folders.isFree(copy(own)) else {
                try point(to: name)
                try settle(name)
                return false
            }
            do throws(FileError) {
                try folders.rename(copy(name), to: copy(own), exclusive: true)
            } catch {
                try settle(name)
                return false
            }
        }
        try folders.replace(record(at) + "/gitdir", copy(own) + "/.git\n")
        if at != own { try folders.rename(record(at), to: record(own)) }
        try folders.writeGitFile(worktree: copy(own), admin: record(own))
        try folders.remove(record(own) + "/locked")
        return true
    }

    // End each move of the PR that a stop of Bifrost cut off.
    func finish() throws(FileError) -> [Finished] {
        var finished: [Finished] = []
        for (at, phase, name) in marks() where phase != .moved {
            if phase == .moving, !folders.isFolder(copy(name)) {
                if at == own {
                    // The folder never moved.
                    try folders.remove(record(own) + "/locked")
                } else {
                    try settle(name)
                    finished.append(.trashed(name))
                }
                continue
            }
            if phase == .moving { try point(to: name) }
            let isBack = try back(from: name)
            if !isBack { finished.append(.aside(copy(name))) }
        }
        return finished
    }

    // A record whose copy is gone, or that git gave another name, blocks a new copy in the place.
    // It moves to the name too, as it can hold commits.
    func retireRecords(to name: String) throws(FileError) {
        let place = "/" + (copies as NSString).lastPathComponent + "/" + own + "/.git"
        var name = name
        for at in folders.names(in: records) {
            let named = folders.text(record(at) + "/gitdir")?.trimmed()
            guard at == own || named?.hasSuffix(place) == true else { continue }
            try mark(at, .moved, name)
            try folders.replace(record(at) + "/gitdir", copy(name) + "/.git\n")
            try folders.rename(record(at), to: record(name))
            name += "-more"
        }
    }

    // MARK: - The lock

    // Each record of the PR that has a lock of Bifrost.
    private func marks() -> [(at: String, phase: Phase, name: String)] {
        folders.names(in: records).compactMap { at in
            let words = folders.text(record(at) + "/locked")?.trimmed().split(separator: " ") ?? []
            guard words.count == 4, words[0] == "bifrost", words[2] == own,
                let phase = Phase(rawValue: String(words[1]))
            else { return nil }
            return (at, phase, String(words[3]))
        }
    }

    private func mark(_ at: String, _ phase: Phase, _ name: String) throws(FileError) {
        try folders.replace(
            record(at) + "/locked", "bifrost \(phase.rawValue) \(own) \(name)\n")
    }
}

extension RepoFolders {
    // True when nothing is at the path.
    func isFree(_ path: String) -> Bool { !exists(path) }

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
    }
}

// The programs that stand in a folder.
enum StandingPrograms {
    // True when the current folder of a program of this user is the folder, or one below it. It
    // can't see an editor that has files of the folder open but stands elsewhere.
    static func any(in folder: String) -> Bool {
        guard let folder = RealPath.of(folder) else { return false }
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 256)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        return pids.prefix(Int(max(count, 0))).contains { pid in
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else {
                return false
            }
            let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            return path == folder || path.hasPrefix(folder + "/")
        }
    }
}
