// The look at a finished copy of a PR: everything in it that isn't on GitHub, or that Bifrost can't
// tell (docs/behaviour/reviews.md, "When a copy is finished"). Bifrost deletes a copy only when
// this finds nothing, so each doubt is a reason and a read that fails counts as one.
//
// git status isn't enough for that. It leaves out ignored files, edits in files marked
// assume-unchanged or skip-worktree, submodules, a rebase that stopped, and commits, and a filter
// can hide a change from it, so each of those is asked for on its own.
//
// Two things that look odd are in every copy of some repositories, and don't count. The folder of a
// submodule is empty until somebody checks it out. And git compares a file that goes through LFS by
// its content, whether the copy has the file or its pointer, while the LFS objects of a commit are
// in the clone, next to git's own.
import BifrostFoundation
import Foundation

struct CopyLook: Sendable {
    let git: RepoGit
    let folders: RepoFolders

    // What an idle checkout has in git's record of it. Any other name means that something isn't
    // finished, or that it's a setting nobody expected.
    private static let idleRecord: Set = [
        "HEAD", "ORIG_HEAD", "FETCH_HEAD", "COMMIT_EDITMSG", "commondir", "gitdir", "index",
        "logs", "refs",
    ]

    // What a look found. commits: each one that needs a ref, whatever happens to the copy.
    struct Found: Sendable {
        var reasons: [CopyReason] = []
        var commits: [CommitID] = []
    }

    // The files come first and the commits last, so a commit made in between counts as one or the
    // other.
    func look(_ pr: PRKey, in place: GitPlace, copy: String, record: String) async -> Found {
        let folders = folders
        // git never lists what's in a .git folder. So a .git that isn't the file Bifrost knows can
        // be a repository of somebody's own, with commits that nothing here would find.
        let isOurs = await BlockingExecutor.run {
            folders.text(copy + "/.git")?.trimmed() == "gitdir: " + record
        }
        let work = isOurs ? await work(pr, in: place, copy: copy, record: record) : nil
        var found = await commits(pr, record: record)
        if let work, found.reasons.first?.kind != .unreadable {
            found.reasons = work + found.reasons
        } else {
            found.reasons = [CopyReason(.unreadable)]
        }
        return found
    }

    private func work(_ pr: PRKey, in place: GitPlace, copy: String, record: String) async
        -> [CopyReason]?
    {
        guard let status = await read(.status, place), let ignored = await read(.ignored, place),
            let marks = await read(.marks, place), let tree = await read(.headTree, place),
            let filtered = await read(.filtered, place)
        else { return nil }
        var found: [CopyReason] = []
        func add(_ kind: CopyReason.Kind, _ names: [String]) {
            if !names.isEmpty { found.append(CopyReason(kind, names)) }
        }
        add(.files, RepoStore.statusPaths(status).sorted())
        add(.ignored, Self.entries(ignored))
        // "<mark> <mode> <object> <stage>\t<path>", and "<mode> <type> <object>\t<path>".
        let files = Self.entries(marks).map(Self.fields)
        let submodules = Self.objects(files.filter { $0.has("160000", at: 1) }, at: 2)
        let committed = Self.objects(
            Self.entries(tree).map(Self.fields).filter { $0.has("160000", at: 0) }, at: 2)
        // A conflict ("M") is a changed file as well, so status has it.
        add(.hidden, files.filter { !$0.has("H", at: 0) && !$0.has("M", at: 0) }.map(\.path))
        let folders = folders
        let (names, used) = await BlockingExecutor.run {
            (
                // A ref of the worktree's own, as git bisect makes, is in refs.
                folders.names(in: record)
                    + folders.names(in: record + "/refs").map { "refs/" + $0 },
                submodules.keys.filter { path in
                    let folder = copy + "/" + path
                    return folders.exists(folder)
                        && !(folders.isFolder(folder) && folders.names(in: folder).isEmpty)
                }
            )
        }
        let odd = names.filter { !Self.idleRecord.contains($0) && $0 != "modules" }
        if !odd.isEmpty { found.append(CopyReason(.unfinished, odd)) }
        // git keeps the repository of a submodule that was checked out in modules, also after its
        // folder was emptied again.
        if submodules != committed || !used.isEmpty || names.contains("modules") {
            found.append(CopyReason(.submodule, used.sorted()))
        }
        if !filtered.isEmpty { found.append(CopyReason(.filter)) }
        return found
    }

    private struct Fields {
        let values: [Substring]
        let path: String
        func has(_ value: String, at index: Int) -> Bool {
            values.indices.contains(index) && values[index] == value
        }
    }

    private static func fields(_ entry: String) -> Fields {
        let parts = entry.split(separator: "\t", maxSplits: 1)
        return Fields(
            values: parts.first?.split(separator: " ") ?? [], path: String(parts.last ?? ""))
    }

    // The object of each path.
    private static func objects(_ entries: [Fields], at index: Int) -> [String: String] {
        Dictionary(entries.map { ($0.path, String($0.values[index])) }) { $1 }
    }

    private func read(_ command: GitCommand, _ place: GitPlace) async -> String? {
        let result = await git.run(command, in: place)
        return result.succeeded ? result.stdout : nil
    }

    private static func entries(_ output: String) -> [String] {
        output.utf8.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: - The commits

    // The commits only this copy knows: the one it's at, when GitHub lacks it, and the ones it was
    // at before. A record that's damaged still gives the ones that can be read.
    func commits(_ pr: PRKey, record: String) async -> Found {
        let folders = folders
        let read = await BlockingExecutor.run { Self.known(record, folders) }
        let known = read ?? []
        let head = await head(of: record, pr)
        let unread = Found(reasons: [CopyReason(.unreadable)], commits: known)
        guard let now = await onlyHere(head.map { [$0] } ?? [], pr),
            let all = await onlyHere(known, pr)
        else { return unread }
        let earlier = known.filter { all.contains($0) && !now.contains($0) }
        var found = Found(commits: (now.isEmpty ? [] : head.map { [$0] } ?? []) + earlier)
        guard head != nil, read != nil else {
            found.reasons = unread.reasons
            return found
        }
        if !now.isEmpty { found.reasons.append(CopyReason(.commits, now.map(\.hex))) }
        if !earlier.isEmpty {
            found.reasons.append(CopyReason(.earlierCommits, earlier.map(\.hex)))
        }
        return found
    }

    // The commits that lead to these and that GitHub doesn't have, newest first. Bifrost's own
    // don't count: where it put the copy itself, and a fix that GitHub signed as a commit of its
    // own. nil when git fails.
    func onlyHere(_ commits: [CommitID], _ pr: PRKey) async -> [CommitID]? {
        guard !commits.isEmpty else { return [] }
        let listed = await git.run(.onlyHere(commits, number: pr.number), in: .clone(pr.repo))
        guard listed.succeeded else { return nil }
        var found: [CommitID] = []
        for id in listed.stdout.split(whereSeparator: \.isNewline).compactMap({
            CommitID(String($0))
        }) where await !hasTwin(id, pr) {
            found.append(id)
        }
        return found
    }

    // True when GitHub has a commit with the same tree and parents. GitHub makes one like that when
    // it signs a fix, and the worktree stays on the commit Bifrost made.
    private func hasTwin(_ commit: CommitID, _ pr: PRKey) async -> Bool {
        let read = await git.run(.catFile(commit.hex), in: .clone(pr.repo))
        guard read.succeeded, let object = CommitObject(read.stdout),
            let parent = object.parents.first
        else { return false }
        let listed = await git.run(
            .published(after: parent, number: pr.number), in: .clone(pr.repo))
        let twin = object.tree + " " + object.parents.map(\.hex).joined(separator: " ")
        return listed.succeeded
            && listed.stdout.split(whereSeparator: \.isNewline).contains { $0 == twin }
    }

    // The commit in the HEAD of a record. git reads the record itself, as HEAD can name a branch.
    private func head(of record: String, _ pr: PRKey) async -> CommitID? {
        let folders = folders
        guard let text = await BlockingExecutor.run({ folders.text(record + "/HEAD")?.trimmed() })
        else { return nil }
        if let commit = CommitID(text) { return commit }
        guard text.hasPrefix("ref: refs/heads/") else { return nil }
        let result = await git.run(
            .revParse(text.dropFirst(5) + "^{commit}"), in: .clone(pr.repo))
        return result.succeeded ? CommitID(result.stdout.trimmed()) : nil
    }

    // Every commit that the reflog of a record names, newest first, read from the file itself, so a
    // damaged record still gives what it has. nil when the file is there and can't be read.
    private static func known(_ record: String, _ folders: RepoFolders) -> [CommitID]? {
        let log = record + "/logs/HEAD"
        var ids: [CommitID] = []
        if folders.exists(log) {
            guard let data = FileManager.default.contents(atPath: log) else { return nil }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                .reversed()
            {
                let fields = line.split(separator: " ", maxSplits: 2).prefix(2)
                ids += fields.reversed().compactMap { CommitID(String($0)) }
            }
        }
        // A reset leaves the commit it moved away from here too.
        if let text = folders.text(record + "/ORIG_HEAD"), let id = CommitID(text.trimmed()) {
            ids.append(id)
        }
        return unique(ids.filter { id in id.hex.contains { $0 != "0" } })
    }

    static func unique(_ ids: [CommitID]) -> [CommitID] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0.hex).inserted }
    }
}
