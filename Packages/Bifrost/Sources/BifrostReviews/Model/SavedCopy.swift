// What Bifrost keeps of a finished copy of a pull request (docs/behaviour/reviews.md, "When a copy
// is finished"): the note beside it on the disk, the reasons it was kept, and the words for them.
import BifrostFoundation
import Foundation

// One thing in a copy that isn't on GitHub, or that Bifrost can't tell. A copy with none of these
// is deleted, so anything new that somebody could want back needs a kind here and a line in
// CopyLook.
package struct CopyReason: Codable, Sendable, Equatable {
    package enum Kind: String, Codable, Sendable {
        // Changed, new and deleted files, whoever made them.
        case files
        // Commits up to the one the copy is at, which GitHub lacks.
        case commits
        // Commits it was at before, amended or reset away. They have a ref in the clone, so they
        // don't need the copy.
        case earlierCommits
        // A change somebody asked the session for that hasn't gone to GitHub.
        case ownRequest
        // Files in the session's input folder that Bifrost didn't put there.
        case input
        case ignored
        // Files marked assume-unchanged or skip-worktree, as git status doesn't show their edits.
        case hidden
        // A merge, a rebase or anything else in git's record that an idle checkout doesn't have.
        case unfinished
        // A submodule that was checked out here, has files in its folder or is at another commit.
        // git status shows none of that.
        case submodule
        // A file that goes through a git filter, such as an LFS file, and isn't on the disk as it
        // is in the repository. The filter can hide a change of it from git status.
        case filter
        case unreadable
    }

    package let kind: Kind
    // The first few names, or commit IDs, and how many there are.
    package let names: [String]
    package let count: Int

    static let maxNames = 20

    init(_ kind: Kind, _ names: [String] = []) {
        self.kind = kind
        self.names = Array(names.prefix(Self.maxNames))
        count = names.count
    }

    var needsCopy: Bool { kind != .earlierCommits }

    // True when git's record of the copy has to stay, with or without the copy: it couldn't be
    // read, or it has something in it that nothing else names, such as the changes a rebase put
    // aside.
    var needsRecord: Bool { [.unreadable, .unfinished, .submodule].contains(kind) }

    // True for what somebody did in the copy. A filter such as git-crypt's changes the files of
    // every new copy, so only a delete minds that one.
    var isWork: Bool { kind != .filter }

    // True when the copy isn't what the next review of the same commit needs. Files that git
    // ignores and commits it left behind don't matter there, and nothing happens to them.
    var changesCheckout: Bool { isWork && kind != .ignored && kind != .earlierCommits }
}

// saved.json beside a copy in the storage of the saved ones. It's written before anything moves, so
// a start of Bifrost can tell from it how far a stop got.
struct CopyNote: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable {
        // On its way out of its place. A copy that's still there never left it.
        case moving
        // Moved, and it looked as if there's nothing in it. It gets one more look.
        case clearing
        // git deletes it. What's gone from it is only what git has.
        case removing
        case saved
        // Somebody chose Delete.
        case deleting
    }

    let id: String
    let pr: PRKey
    let date: Date
    var state: State
    var reasons: [CopyReason]
    // What moves with it: the copy itself, and the session's input folder.
    let hasCopy: Bool
    let takesInput: Bool

    // "7-20261222-163214-0f8a2c1e". It names the folder, git's record and the refs, so it holds
    // only what a ref name can.
    static func newID(_ pr: PRKey, at date: Date) -> String {
        let format = Date.VerbatimFormatStyle(
            format: """
                \(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\
                \(minute: .twoDigits)\(second: .twoDigits)
                """,
            timeZone: .current, calendar: Calendar(identifier: .gregorian))
        let random = String(UInt32.random(in: 0x1000_0000 ... .max), radix: 16)
        return "\(pr.number)-\(date.formatted(format))-\(random)"
    }
}

// A copy that Settings lists.
package struct SavedCopy: Sendable, Equatable, Identifiable {
    package let id: String
    // nil when its note can't be read.
    package let pr: PRKey?
    package let reasons: [CopyReason]
    // A program has it open, so Bifrost hasn't decided yet.
    package let isWaiting: Bool
    // The copy, or the files made for you. nil when only commits are left.
    package let folder: URL?
    // The clone with those commits, where git finds them by their ID.
    package let clone: URL?

    package init(
        id: String, pr: PRKey?, reasons: [CopyReason], isWaiting: Bool = false, folder: URL?,
        clone: URL? = nil
    ) {
        self.id = id
        self.pr = pr
        self.reasons = reasons
        self.isWaiting = isWaiting
        self.folder = folder
        self.clone = clone
    }

    // What Show in Finder shows.
    package var shown: URL? { folder ?? clone }
    package var title: String { pr?.text ?? id }
    package var why: String {
        guard !isWaiting else { return CopyTexts.waiting }
        guard !reasons.isEmpty else { return CopyTexts.noNote }
        let why = CopyTexts.why(reasons, hasFolder: folder != nil)
        return why.prefix(1).uppercased() + why.dropFirst()
    }
}

// What clearClone found in a clone.
enum ClearedClone {
    // Nothing that isn't on GitHub, so it can go.
    case clear
    // Something of a person's, or that Bifrost can't tell.
    case holdsWork
    // Nothing is saved from it, and git can't read it, as after a full disk.
    case unreadable
}

// The clones that Remove all copies left.
package struct KeptClones: Sendable, Equatable {
    // There's work in them, or something Bifrost couldn't check.
    package var repos: [RepoName] = []
    // git couldn't read them.
    package var unreadable: [RepoName] = []
    // The first delete that failed.
    package var failure: FileError?
}

package enum CopyTexts {
    static let waiting = "A program still has it open, so Bifrost will check it again later"
    static let noNote = "Bifrost can't read its note about it"

    // "2 files that aren't on GitHub (a.swift, b.swift) and 1 commit that isn't on GitHub"
    static func why(_ reasons: [CopyReason], hasFolder: Bool) -> String {
        let parts = reasons.map { part($0, hasFolder: hasFolder) }
        guard let last = parts.last else { return "" }
        guard parts.count > 1 else { return last }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func part(_ reason: CopyReason, hasFolder: Bool) -> String {
        let one = reason.count == 1
        switch reason.kind {
        case .files:
            return (one ? "1 file that isn't" : "\(reason.count) files that aren't")
                + " on GitHub (\(names(reason)))"
        case .commits:
            return (one ? "1 commit that isn't" : "\(reason.count) commits that aren't")
                + " on GitHub"
        case .earlierCommits:
            let what = one ? "1 commit that was" : "\(reason.count) commits that were"
            // With no folder to show, the ID is the only way to find it.
            let ids = reason.names.prefix(3).map { $0.prefix(8) }.joined(separator: ", ")
            let more = reason.count > 3 ? " and more" : ""
            return what + " amended or left behind"
                + (hasFolder ? "" : " (\(ids)\(more), kept in Bifrost's copy of the repository)")
        case .ownRequest: return "a change you asked for that hasn't gone to GitHub"
        case .input: return "files made for you (\(names(reason)))"
        case .ignored: return "files that git ignores (\(names(reason)))"
        case .hidden: return "files that git was told not to check (\(names(reason)))"
        case .unfinished: return "a merge, rebase or other git step that isn't finished"
        case .submodule: return "a submodule that was checked out or changed"
        case .filter: return "files that a git filter changed, such as LFS (\(names(reason)))"
        case .unreadable: return "something that Bifrost couldn't check"
        }
    }

    private static func names(_ reason: CopyReason) -> String {
        reason.names.prefix(3).joined(separator: ", ") + (reason.count > 3 ? " and more" : "")
    }

    // The line of the Event log. Nothing else tells you that a copy was saved.
    static func saved(_ pr: PRKey, _ reasons: [CopyReason], hasFolder: Bool) -> String {
        "Reviews: Bifrost saved its old copy of \(pr.text). It has "
            + "\(why(reasons, hasFolder: hasFolder)). You'll find it in Settings > Pull requests, "
            + "under Saved copies."
    }

    // A round needed the copy at another commit.
    static func leftBehind(_ pr: PRKey, _ commit: CommitID) -> String {
        "Reviews: Bifrost moved its copy of \(pr.text) to another commit. The one it was at "
            + "(\(commit.hex.prefix(8))) isn't on GitHub, so Bifrost kept it. You'll find it in "
            + "Settings > Pull requests, under Saved copies."
    }

    static let locked = "it's locked with git worktree lock"

    // git can't read these, so only you can say whether they can go.
    static func unreadable(_ repos: [RepoName], _ layout: ReviewsLayout) -> String? {
        guard !repos.isEmpty else { return nil }
        let folders = repos.map {
            (layout.clone($0).plainPath as NSString).abbreviatingWithTildeInPath
        }
        return "git couldn't read \(folders.joined(separator: ", ")), so Bifrost left "
            + (repos.count == 1 ? "that folder" : "those folders")
            + " alone. Delete by hand to have the repository copied again."
    }

    // Remove all clones left these.
    package static func kept(_ repos: [RepoName]) -> String? {
        guard !repos.isEmpty else { return nil }
        let names = repos.prefix(3).map(\.description).joined(separator: ", ")
            + (repos.count > 3 ? " and \(repos.count - 3) more" : "")
        return "Bifrost kept \(repos.count == 1 ? "its copy" : "its copies") of \(names), because "
            + "there's saved work or a waiting change in it, or something Bifrost couldn't "
            + "check. Look under Saved copies first."
    }
}
