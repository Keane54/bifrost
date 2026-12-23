// The look at a finished copy of a PR: everything in it that isn't on GitHub, or that Bifrost can't
// tell (docs/behaviour/reviews.md, "When a copy is finished"). Bifrost deletes a copy only when
// this finds nothing, so each doubt is a reason and a read that fails counts as one.
//
// git status isn't enough for that. It leaves out ignored files, edits in files marked
// assume-unchanged or skip-worktree, submodules, a repository made in a folder of the PR, a rebase
// that stopped, and commits, and a filter can hide a change from it, so each of those is asked for
// on its own. The look also lists each file and folder it saw (CopyFiles.delete).
//
// Two things that look odd are in every copy of some repositories, and don't count. The folder of a
// submodule is empty until somebody checks it out. And a file with a filter, such as an LFS file,
// is one that git can give again as long as it has the very bytes of the repository, as an LFS
// pointer has.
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
        // Everything in the copy, when there's no reason to keep it.
        var items: [CopyItem] = []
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
        let work = isOurs ? await work(in: place, copy: copy) : nil
        var found = await commits(pr, record: record)
        guard let work, !found.reasons.contains(where: { $0.kind == .unreadable }) else {
            found.reasons = [CopyReason(.unreadable)]
            return found
        }
        // The submodule can have a reason in the folder and in the record.
        found.reasons =
            work.reasons
            + found.reasons.filter { reason in !work.reasons.contains { $0.kind == reason.kind } }
        found.items = work.items
        return found
    }

    // The files are listed before git looks at them. So one that changes after that has another
    // stamp than here, and the delete leaves it alone.
    private func work(in place: GitPlace, copy: String) async -> Found? {
        guard let marks = await read(.marks, place) else { return nil }
        // "<mark> <mode> <object> <stage>\t<path>", and "<mode> <type> <object>\t<path>".
        let files = Self.entries(marks).map(Self.fields)
        let submodules = Self.objects(files.filter { $0.has("160000", at: 1) }, at: 2)
        let folders = folders
        let walk = await BlockingExecutor.run { () -> CopyWalk? in
            try? folders.walk(
                copy, index: files.map(\.path).filter { submodules[$0] == nil },
                submodules: Set(submodules.keys))
        }
        // A folder that can't be read isn't an empty one.
        guard let walk, let status = await read(.status, place),
            let ignored = await read(.ignored, place), let tree = await read(.headTree, place),
            let filtered = await read(.filtered, place)
        else { return nil }
        let committed = Self.objects(
            Self.entries(tree).map(Self.fields).filter { $0.has("160000", at: 0) }, at: 2)
        // A folder with only the Finder's file in it is an ignored one to git.
        let empty = Set(walk.items.filter { $0.stamp == nil }.map { $0.path + "/" })
        let changed = RepoStore.statusPaths(status).filter { !Self.isFinders($0) }
        let hidden = Self.entries(ignored).filter { !Self.isFinders($0) && !empty.contains($0) }
        let known = changed.union(hidden)
        // git says nothing about a repository in a folder of the PR.
        let others = walk.others.filter { path in
            submodules[path] == nil && !known.contains(path)
                && !known.contains { $0.hasPrefix(path + "/") }
        }
        var found = Found(items: walk.items)
        func add(_ kind: CopyReason.Kind, _ names: [String]) {
            if !names.isEmpty { found.reasons.append(CopyReason(kind, names)) }
        }
        add(.files, (changed + others).sorted())
        add(.ignored, hidden)
        // A conflict ("M") is a changed file as well, so status has it.
        add(.hidden, files.filter { !$0.has("H", at: 0) && !$0.has("M", at: 0) }.map(\.path))
        let used = walk.others.filter { submodules[$0] != nil }
        if submodules != committed || !used.isEmpty {
            found.reasons.append(CopyReason(.submodule, used))
        }
        let objects = Dictionary(files.map { ($0.path, $0) }) { $1 }
        // git puts no link through a filter, and hash-object would follow it.
        let raw = Self.entries(filtered).filter {
            !changed.contains($0) && objects[$0]?.has("120000", at: 1) != true
        }
        guard let differing = await differing(raw, objects, place) else { return nil }
        add(.filter, differing)
        return found
    }

    private static func isFinders(_ path: String) -> Bool {
        path == ".DS_Store" || path.hasSuffix("/.DS_Store")
    }

    // The files that aren't byte for byte what the index has. nil when git fails.
    private func differing(_ paths: [String], _ files: [String: Fields], _ place: GitPlace) async
        -> [String]?
    {
        var found: [String] = []
        // A long list of paths doesn't fit in one command.
        for start in stride(from: 0, to: paths.count, by: 200) {
            let some = Array(paths[start..<min(start + 200, paths.count)])
            guard let hashes = await read(.hashObjects(some), place)?
                .split(whereSeparator: \.isNewline), hashes.count == some.count
            else { return nil }
            for (path, hash) in zip(some, hashes) where files[path]?.has(hash, at: 2) != true {
                found.append(path)
            }
        }
        return found
    }

    private struct Fields {
        let values: [Substring]
        let path: String
        func has(_ value: some StringProtocol, at index: Int) -> Bool {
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

    // What only git's record of the copy knows: the commit it's at, when GitHub lacks it, the ones
    // it was at before, and anything an idle record doesn't have (CopyReason.needsRecord). A record
    // that's damaged still gives the commits that can be read.
    func commits(_ pr: PRKey, record: String) async -> Found {
        let folders = folders
        let (read, names) = await BlockingExecutor.run {
            (Self.known(record, folders), Self.names(record, folders))
        }
        let known = read ?? []
        let head = await head(of: record, pr)
        let unread = Found(reasons: [CopyReason(.unreadable)], commits: known)
        guard let now = await onlyHere(head.map { [$0] } ?? [], pr),
            let all = await onlyHere(known, pr), let refs = await savedRefs(pr.repo)
        else { return unread }
        // One that a round left behind has a row of its own already (SavedCopies.keepHead). The
        // record of a saved copy has its ID as its name.
        let id = (record as NSString).lastPathComponent
        let elsewhere = Set(refs.filter { $0.id != id }.map(\.commit))
        let earlier = known.filter {
            all.contains($0) && !now.contains($0) && !elsewhere.contains($0)
        }
        var found = Found(commits: (now.isEmpty ? [] : head.map { [$0] } ?? []) + earlier)
        guard head != nil, read != nil, let names else {
            found.reasons = unread.reasons
            return found
        }
        let odd = names.filter { !Self.idleRecord.contains($0) && $0 != "modules" }
        if !odd.isEmpty { found.reasons.append(CopyReason(.unfinished, odd)) }
        // git keeps the repository of a submodule that was checked out in modules, also after its
        // folder was emptied again.
        if names.contains("modules") { found.reasons.append(CopyReason(.submodule)) }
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

    // Every saved ref of the clone. nil when git fails.
    func savedRefs(_ repo: RepoName) async -> [(id: String, commit: CommitID)]? {
        let listed = await git.run(.savedRefs, in: .clone(repo))
        guard listed.succeeded else { return nil }
        return listed.stdout.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "/")
            guard parts.count == 2, let commit = CommitID(String(parts[1])) else { return nil }
            return (String(parts[0]), commit)
        }
    }

    // True when a ref of Bifrost's own is at the commit, as a held change has one. nil when git
    // fails.
    func hasRef(_ commit: CommitID, _ repo: RepoName) async -> Bool? {
        let listed = await git.run(.ownRefs(commit), in: .clone(repo))
        return listed.succeeded ? !listed.stdout.trimmed().isEmpty : nil
    }

    // The commit in the HEAD of a record. git reads the record itself, as HEAD can name a branch.
    func head(of record: String, _ pr: PRKey) async -> CommitID? {
        let folders = folders
        guard let text = await BlockingExecutor.run({ folders.text(record + "/HEAD")?.trimmed() })
        else { return nil }
        if let commit = CommitID(text) { return commit }
        guard text.hasPrefix("ref: refs/heads/") else { return nil }
        let result = await git.run(
            .revParse(text.dropFirst(5) + "^{commit}"), in: .clone(pr.repo))
        return result.succeeded ? CommitID(result.stdout.trimmed()) : nil
    }

    // The names in the record. A ref of the worktree's own, as git bisect makes, is in refs. nil
    // when it can't be read.
    private static func names(_ record: String, _ folders: RepoFolders) -> [String]? {
        guard let names = try? folders.names(in: record),
            let refs = try? folders.names(in: record + "/refs")
        else { return nil }
        return names + refs.map { "refs/" + $0 }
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
        if folders.exists(record + "/ORIG_HEAD") {
            guard let text = folders.text(record + "/ORIG_HEAD") else { return nil }
            if let id = CommitID(text.trimmed()) { ids.append(id) }
        }
        return unique(ids.filter { id in id.hex.contains { $0 != "0" } })
    }

    static func unique(_ ids: [CommitID]) -> [CommitID] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0.hex).inserted }
    }
}
