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
        // From a git status that somebody ran there with core.fsmonitor on.
        "fsmonitor--daemon", "fsmonitor--daemon.ipc",
    ]

    // What a look found. commits: each one that needs a ref, whatever happens to the copy.
    struct Found: Sendable {
        var reasons: [CopyReason] = []
        var commits: [CommitID] = []
        // Everything in the copy, when there's no reason to keep it.
        var items: [CopyItem] = []
        // Everything that git ignores in it. A reason only has the first few names.
        var ignored: [String] = []
        // True when the copy has settings of a program that the commit doesn't have (isSettings).
        var hasSettings = false
    }

    // The files come first and the commits last, so a commit made in between counts as one or the
    // other. isFinished: false for a copy that may be used again, whose caches count like any other
    // ignored file. moved: when the copy left its place, if it has.
    func look(
        _ pr: PRKey, in place: GitPlace, copy: String, record: String, isFinished: Bool = true,
        moved: Date? = nil
    ) async -> Found {
        var work = await ownWork(in: place, copy: copy, record: record)
        if isFinished, let found = work {
            work = await withoutCaches(found, copy: copy, moved: moved)
        }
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

    // True when the next round or review can use the copy where it is: its files are as the commit
    // has them, nothing is unfinished, and no program's settings are in it (isSettings). Other
    // files that git ignores don't matter, and neither do the commits it was at before. known:
    // files that git lists as changed right after it wrote them.
    func isReady(in place: GitPlace, copy: String, record: String, known: Set<String>) async
        -> Bool
    {
        let folders = folders
        guard let work = await ownWork(in: place, copy: copy, record: record), !work.hasSettings,
            let names = await BlockingExecutor.run({ Self.names(record, folders) }),
            names.allSatisfy(Self.idleRecord.contains)
        else { return false }
        return work.reasons.allSatisfy {
            !$0.changesCheckout || $0.kind == .files && known.isSuperset(of: $0.names)
        }
    }

    // The same without the ignored folders that a tool can make again (cache).
    private func withoutCaches(_ found: Found, copy: String, moved: Date?) async -> Found {
        guard let index = found.reasons.firstIndex(where: { $0.kind == .ignored }) else {
            return found
        }
        let folders = folders
        let (names, items) = await BlockingExecutor.run {
            var (kept, items): ([String], [CopyItem]) = ([], [])
            for name in found.ignored {
                if let cache = Self.cache(name, in: copy, folders, moved: moved) {
                    items += cache
                } else {
                    kept.append(name)
                }
            }
            return (kept, items)
        }
        var found = found
        if names.isEmpty {
            found.reasons.remove(at: index)
        } else {
            found.reasons[index] = CopyReason(.ignored, names)
        }
        // Before the folders they're in.
        found.items = items + found.items
        return found
    }

    // git never lists what's in a .git folder. So a .git that isn't the file Bifrost knows can be a
    // repository of somebody's own, with commits that nothing here would find, and gives nil.
    private func ownWork(in place: GitPlace, copy: String, record: String) async -> Found? {
        let folders = folders
        let isOurs = await BlockingExecutor.run {
            folders.text(copy + "/.git")?.trimmed() == "gitdir: " + record
        }
        return isOurs ? await work(in: place, copy: copy) : nil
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
        let same = await unchanged(status: status, tree: tree, copy: copy, place)
        let changed = GitStatus.paths(status).filter { !Self.isFinders($0) && !same.contains($0) }
        let hidden = Self.entries(ignored).filter { !Self.isFinders($0) && !empty.contains($0) }
        let known = changed.union(hidden)
        // git says nothing about a repository in a folder of the PR.
        let others = walk.others.filter { path in
            submodules[path] == nil && !known.contains(path)
                && !known.contains { $0.hasPrefix(path + "/") }
        }
        var found = Found(
            items: walk.items, ignored: hidden,
            hasSettings: walk.others.contains(where: Self.isSettings))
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

    // True for the settings of a program outside the sandbox: an agent that somebody starts in the
    // copy, an editor, direnv, git and mise. A round can leave one there that git ignores, and it
    // could run something later, so no copy with one is used for another round. .env isn't on the
    // list (user decision, 2026-12-23), and what's inside a folder like node_modules isn't looked
    // at.
    static func isSettings(_ path: String) -> Bool {
        let settings: Set<Substring> = [
            ".claude", ".mcp.json", ".vscode", ".idea", ".envrc", ".gitattributes",
            ".tool-versions", ".mise", "mise", "mise.toml", ".mise.toml", "mise.local.toml",
            ".mise.local.toml",
        ]
        return path.lowercased().split(separator: "/").contains(where: settings.contains)
    }

    // Everything in an ignored folder that a tool can make again, each item before the folder it's
    // in. nil when it isn't one, or when something in it could be somebody's own, and then it
    // counts like any other ignored file. entry: as git gives it, with a slash after a folder. git
    // names a folder only when nothing in it is tracked. What counts:
    //
    // - a folder with a valid CACHEDIR.TAG. SwiftPM puts one in each .build, so a .build without
    //   it isn't SwiftPM's alone
    // - __pycache__, with nothing but .pyc files in it
    // - node_modules beside a package.json, with the file that npm, pnpm or Yarn writes last, and
    //   no file that's newer than it, as an edit is. Tools do write in .cache and .vite later
    //
    // A repository inside, such as the checkout of a dependency, can have changes and commits of
    // its own. A link that leads out of the copy can be a package somebody works on. A file with a
    // second name changes when the other name goes, so the delete would stop halfway. And nothing
    // writes in a copy once it moved, except somebody who's saving a file.
    static func cache(_ entry: String, in copy: String, _ folders: RepoFolders, moved: Date?)
        -> [CopyItem]?
    {
        guard entry.hasSuffix("/") else { return nil }
        let top = String(entry.dropLast())
        let (parent, name) = (
            (top as NSString).deletingLastPathComponent, (top as NSString).lastPathComponent
        )
        // The files that show what the folder is. They go last, so what's left after a stop is
        // still a cache.
        var marks: Set<String> = []
        var isPython = false
        var installed: Date?
        if isTagged(copy + "/" + top) {
            marks = [top + "/CACHEDIR.TAG"]
        } else if name == "__pycache__" {
            isPython = true
        } else if name == "node_modules" {
            let manifest = parent.isEmpty ? "package.json" : parent + "/package.json"
            guard PathStamp(copy + "/" + manifest).isFile else { return nil }
            let stamps = installRecords.map { (top + "/" + $0, PathStamp(copy + "/\(top)/\($0)")) }
                .filter(\.1.isFile)
            marks = Set(stamps.map(\.0))
            installed = stamps.map(\.1.written).max()
            guard installed != nil else { return nil }
        } else {
            return nil
        }
        var (items, last): ([CopyItem], [CopyItem]) = ([], [])
        // False for something that has to stay.
        func visit(_ folder: String, isLater: Bool) throws(FileError) -> Bool {
            for name in try folders.names(in: copy + "/" + folder) where name != ".DS_Store" {
                let path = folder + "/" + name
                guard name.lowercased() != ".git" else { return false }
                if folders.isFolder(copy + "/" + path) {
                    let isLater = isLater || folder == top && [".cache", ".vite"].contains(name)
                    guard !isPython, try visit(path, isLater: isLater) else { return false }
                    items.append(CopyItem(path: path, stamp: nil))
                    continue
                }
                let stamp = PathStamp(copy + "/" + path)
                guard stamp.isFile || leadsInside(path, in: copy),
                    !isPython || stamp.isFile && name.hasSuffix(".pyc"),
                    folders.hasOneName(copy + "/" + path),
                    isLater || installed.map({ stamp.written <= $0 }) ?? true,
                    moved.map({ stamp.written <= $0 }) ?? true
                else { return false }
                let item = CopyItem(path: path, stamp: stamp)
                if marks.contains(path) { last.append(item) } else { items.append(item) }
            }
            return true
        }
        guard (try? visit(top, isLater: false)) == true else { return nil }
        return items + last + [CopyItem(path: top, stamp: nil)]
    }

    // What each package manager writes at the end of an install.
    private static let installRecords = [
        ".package-lock.json", ".modules.yaml", ".pnpm-workspace-state-v1.json", ".yarn-integrity",
    ]

    // The text that a tag has to start with (https://bford.info/cachedir/).
    private static func isTagged(_ folder: String) -> Bool {
        guard
            case .data(let data) = RepoFolders.readRegular(folder + "/CACHEDIR.TAG", limit: 4096)
        else { return false }
        return data.starts(with: Data("Signature: 8a477f597d28d172789f06886806bc55".utf8))
    }

    // True for a link to something in the copy, going by its text.
    private static func leadsInside(_ link: String, in copy: String) -> Bool {
        guard
            let text = try? FileManager.default.destinationOfSymbolicLink(
                atPath: copy + "/" + link), !text.hasPrefix("/")
        else { return false }
        var depth = link.split(separator: "/").count - 1
        for part in text.split(separator: "/") where part != "." {
            depth += part == ".." ? -1 : 1
            if depth < 0 { return false }
        }
        return true
    }

    // The files that git lists as changed and that have the very bytes of the head all the same.
    // git goes on listing a file with old line ends when .gitattributes asks for others, and one of
    // two names that differ only in case, as the disk has room for one of them. A new mode counts
    // as a change, and so does anything staged.
    func unchanged(in place: GitPlace, copy: String) async -> Set<String> {
        guard let status = await read(.status, place), !GitStatus.edited(status).isEmpty,
            let tree = await read(.headTree, place)
        else { return [] }
        return await unchanged(status: status, tree: tree, copy: copy, place)
    }

    // status and tree: what git gave for the two commands.
    private func unchanged(status: String, tree: String, copy: String, _ place: GitPlace) async
        -> Set<String>
    {
        let edited = GitStatus.edited(status)
        guard !edited.isEmpty, let entries = TreeEntry.listing(tree) else { return [] }
        let names = Set(edited.map { $0.lowercased() })
        let twins = Dictionary(
            grouping: entries.filter { names.contains($0.key.lowercased()) }
        ) { $0.key.lowercased() }
        let modes = await BlockingExecutor.run {
            Dictionary(
                edited.compactMap { path in
                    PathStamp(copy + "/" + path).gitMode.map { (path, $0) }
                }
            ) { first, _ in first }
        }
        let files = edited.filter { modes[$0] != nil }
        guard let hashes = await git.hashes(of: files, in: place) else { return [] }
        return Set(
            files.filter { path in
                twins[path.lowercased(), default: []].contains {
                    $0.value.object == hashes[path] && $0.value.mode == modes[path]
                }
            })
    }

    static func isFinders(_ path: String) -> Bool {
        path == ".DS_Store" || path.hasSuffix("/.DS_Store")
    }

    // The files that aren't byte for byte what the index has. nil when git fails.
    private func differing(_ paths: [String], _ files: [String: Fields], _ place: GitPlace) async
        -> [String]?
    {
        guard let hashes = await git.hashes(of: paths, in: place) else { return nil }
        return paths.filter { path in
            hashes[path].map { files[path]?.has($0, at: 2) != true } ?? true
        }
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
        let known = read.commits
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
        guard head != nil, read.isWhole, let names else {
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
    // damaged record still gives what it has. isWhole is false when a file is there and can't be
    // read, or has a line without its two commits.
    private static func known(_ record: String, _ folders: RepoFolders)
        -> (commits: [CommitID], isWhole: Bool)
    {
        let log = record + "/logs/HEAD"
        var (ids, isWhole): ([CommitID], Bool) = ([], true)
        if folders.exists(log) {
            let data = FileManager.default.contents(atPath: log)
            isWhole = data != nil
            for line in String(decoding: data ?? Data(), as: UTF8.self)
                .split(whereSeparator: \.isNewline).reversed()
            {
                let pair = line.split(separator: " ", maxSplits: 2).prefix(2)
                    .compactMap { CommitID(String($0)) }
                isWhole = isWhole && pair.count == 2
                ids += pair.reversed()
            }
        }
        // A reset leaves the commit it moved away from here too.
        if folders.exists(record + "/ORIG_HEAD") {
            let id = folders.text(record + "/ORIG_HEAD").flatMap { CommitID($0.trimmed()) }
            isWhole = isWhole && id != nil
            if let id { ids.append(id) }
        }
        return (unique(ids.filter { id in id.hex.contains { $0 != "0" } }), isWhole)
    }

    static func unique(_ ids: [CommitID]) -> [CommitID] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0.hex).inserted }
    }
}
