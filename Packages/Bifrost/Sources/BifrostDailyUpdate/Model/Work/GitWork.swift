import Foundation

// The user's own commits in a repository, worked out from what git printed (WorkGit runs it).

// One commit of git log.
struct LogCommit: Sendable, Equatable {
    var hash: String
    var parents: [String]
    var email: String
    // When it was committed. A rebase or an amend gives a new time.
    var at: Date
    // When it was first written, which a rebase keeps.
    var authored: Date
    var subject: String
    // The addresses of its Co-authored-by lines.
    var others: [String]

    // NUL ends a commit, and U+001F a field, as neither can be in one.
    static let format = "--format=%H%x1f%P%x1f%ae%x1f%ct%x1f%at%x1f%s%x1f"
        + "%(trailers:key=Co-authored-by,valueonly,separator=%x2C)"

    static func parse(_ output: String) -> [LogCommit] {
        output.split(separator: "\0").compactMap { record in
            let parts = record.split(separator: "\u{1f}", omittingEmptySubsequences: false)
                .map(String.init)
            guard parts.count == 7, let at = Double(parts[3]), let authored = Double(parts[4])
            else { return nil }
            return LogCommit(
                hash: parts[0].trimmingCharacters(in: .whitespacesAndNewlines),
                parents: parts[1].split(separator: " ").map(String.init),
                email: parts[2].lowercased(), at: Date(timeIntervalSince1970: at),
                authored: Date(timeIntervalSince1970: authored), subject: parts[5],
                others: parts[6].matches(of: /<([^<>\s]+@[^<>\s]+)>/).map {
                    $0.output.1.lowercased()
                })
        }
    }
}

// One branch, local or as this Mac last saw it on a remote.
struct GitRef: Sendable, Equatable {
    var name: String
    var hash: String
    // What a symbolic ref such as origin/HEAD points to.
    var target: String?
    // The remote branch that a local one follows.
    var upstream: String?

    static let format = "--format=%(refname)%1f%(objectname)%1f%(symref)%1f%(upstream)"

    static func parse(_ output: String) -> [GitRef] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false)
                .map(String.init)
            guard parts.count == 4 else { return nil }
            return GitRef(
                name: parts[0], hash: parts[1], target: parts[2].isEmpty ? nil : parts[2],
                upstream: parts[3].isEmpty ? nil : parts[3])
        }
    }

    var isRemote: Bool { name.hasPrefix("refs/remotes/") }

    // The branch without refs/heads/ or refs/remotes/<remote>/.
    var branch: String {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.dropFirst(isRemote ? 3 : 2).joined(separator: "/")
    }
}

// The address of a remote that has the form host, owner and name.
struct GitRemote: Sendable, Equatable {
    var name: String
    var host: String
    // owner/name.
    var repo: String
    var isSSH: Bool

    // GitHub answers SSH on the port of HTTPS under a name of its own.
    static func isGitHub(_ host: String) -> Bool {
        ["github.com", "www.github.com", "ssh.github.com"].contains(host.lowercased())
    }

    // A host that can be a name of the user's SSH config, such as gh-work or github.com-work.
    var alias: String? { isSSH && !Self.isGitHub(host) ? host : nil }

    // The output of git remote -v: the name, a tab, the address, and what it's for.
    static func parse(_ output: String) -> [GitRemote] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let end = parts[1].range(of: " (fetch)") else { return nil }
            let url = parts[1][..<end.lowerBound]
            // https://host/owner/name and ssh://git@host:22/owner/name, or git@host:owner/name.
            let full = /(https?|ssh):\/\/(?:[^@\/]+@)?(\w[\w.\-]*)(?::\d+)?\/([\w.\-]+\/[\w.\-]+)/
            let short = /(?:[^@\/:\s]+@)?(\w[\w.\-]*):\/?([\w.\-]+\/[\w.\-]+)/
            let name = String(parts[0])
            let text = url.replacing(/(?:\.git)?\/?$/, with: "")
            if let match = text.wholeMatch(of: full) {
                return GitRemote(
                    name: name, host: String(match.output.2), repo: String(match.output.3),
                    isSSH: match.output.1 == "ssh")
            }
            return text.wholeMatch(of: short).map { match in
                GitRemote(
                    name: name, host: String(match.output.1), repo: String(match.output.2),
                    isSSH: true)
            }
        }
    }
}

// A linked worktree, or the main one.
struct GitWorktree: Sendable, Equatable {
    var path: String
    var hash: String?
    // nil when it's on no branch.
    var branch: String?

    static func parse(_ output: String) -> [GitWorktree] {
        var trees: [GitWorktree] = []
        for part in output.split(separator: "\0") {
            if let path = part.drop(prefix: "worktree ") {
                trees.append(GitWorktree(path: path))
            } else if !trees.isEmpty {
                let last = trees.count - 1
                if let hash = part.drop(prefix: "HEAD ") { trees[last].hash = hash }
                if let name = part.drop(prefix: "branch refs/heads/") { trees[last].branch = name }
            }
        }
        return trees
    }
}

extension Substring {
    fileprivate func drop(prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

// A commit of the user, with where it is.
package struct WorkCommit: Sendable, Equatable {
    package var hash: String
    // What the commit changes, which a rebase keeps and an amend that changes the code doesn't.
    package var patch: String
    package var subject: String
    package var at: Date
    // The branch it was made on, or nil on the default branch.
    package var branch: String?
    // True when the remote's default branch has it.
    package var isOnRemoteDefault: Bool
    package var pushed: FactState
    package var isShared: Bool
}

// What one picked repository has.
package struct RepoWork: Sendable, Equatable {
    // The path of the settings.
    package var path: String
    // The folder that every worktree of it shares, so a repository picked twice is read once.
    package var gitFolder: String
    package var area: String?
    // owner/name on GitHub, or nil.
    package var gitHub: String?
    package var commits: [WorkCommit] = []
    // Every branch name of it, to keep them out of the texts.
    package var branches: [String] = []

    // What it's called, to keep that out of the texts as well.
    package var names: [String] {
        let own = [gitHub ?? "", (gitHub ?? "").split(separator: "/").last.map(String.init) ?? ""]
        return (branches + own + [(path as NSString).lastPathComponent]).filter { !$0.isEmpty }
    }
}

enum GitWork {
    // The addresses of the assistants and bots that sign commits. They aren't people to share the
    // work with.
    static func isPerson(_ email: String) -> Bool {
        !(email.contains("[bot]") || email.hasPrefix("noreply@") || email.hasPrefix("no-reply@")
            || email.hasSuffix("@anthropic.com") || email.hasSuffix("@openai.com")
            || email == "cursoragent@cursor.com" || email.hasPrefix("copilot@")
            || email.hasSuffix("+copilot@users.noreply.github.com"))
    }

    // The user's commits, each with its branch. mine has the addresses in small letters.
    //
    // A commit can be on several branches: the one it was made on is the one with the fewest
    // commits of the period, so with a branch on top of another each keeps its own.
    static func commits(
        _ log: [LogCommit], refs: [GitRef], detached: [String], mine: Set<String>
    ) -> [WorkCommit] {
        let byHash = Dictionary(log.map { ($0.hash, $0) }, uniquingKeysWith: { first, _ in first })
        func reach(from tips: [String]) -> Set<String> {
            var seen = Set<String>()
            var next = tips
            while let hash = next.popLast() {
                guard let commit = byHash[hash], seen.insert(hash).inserted else { continue }
                next += commit.parents
            }
            return seen
        }
        let defaults = defaultRefs(refs)
        let onDefault = reach(from: defaults.map(\.hash))
        let onRemoteDefault = reach(from: defaults.filter(\.isRemote).map(\.hash))
        let remotes = refs.filter { $0.isRemote && $0.target == nil }
        let pushed = reach(from: remotes.map(\.hash))
        let remoteNames = Set(remotes.map(\.name))
        let others = refs.filter { ref in
            ref.target == nil && !defaults.contains(ref) && byHash[ref.hash] != nil
        }
        // A local branch first, so a branch and its remote copy give one name.
        let branches = others.map { (ref: $0, commits: reach(from: [$0.hash])) }
            .sorted { left, right in
                (left.commits.count, left.ref.isRemote ? 1 : 0, left.ref.name)
                    < (right.commits.count, right.ref.isRemote ? 1 : 0, right.ref.name)
            }
        let known = onDefault.union(reach(from: others.map(\.hash)))
            .union(reach(from: detached))
        return log.compactMap { commit in
            let people = Set([commit.email] + commit.others)
            guard commit.parents.count < 2, known.contains(commit.hash),
                !people.isDisjoint(with: mine)
            else { return nil }
            let home =
                onDefault.contains(commit.hash)
                ? nil : branches.first { $0.commits.contains(commit.hash) }?.ref
            let state: FactState
            if pushed.contains(commit.hash) {
                state = .yes
            } else if let upstream = home?.upstream, !remoteNames.contains(upstream) {
                // Its remote branch is gone, as after a merge, so nobody here can tell.
                state = .unknown
            } else {
                state = .no
            }
            return WorkCommit(
                hash: commit.hash,
                // Until its patch is read, the time it was first written stands in, which a rebase
                // keeps as well.
                patch: "t\(Int(commit.authored.timeIntervalSince1970))-\(commit.subject.count)",
                subject: commit.subject, at: commit.at, branch: home?.branch,
                isOnRemoteDefault: onRemoteDefault.contains(commit.hash), pushed: state,
                isShared: people.subtracting(mine).contains(where: isPerson))
        }
    }

    // The default branch of each remote and its local copy: what origin/HEAD points to, else a
    // branch called main or master.
    static func defaultRefs(_ refs: [GitRef]) -> [GitRef] {
        let targets = Set(refs.compactMap(\.target))
        var names = Set(refs.filter { targets.contains($0.name) }.map(\.branch))
        if names.isEmpty {
            let branches = Set(refs.map(\.branch))
            if let name = ["main", "master", "trunk"].first(where: branches.contains) {
                names = [name]
            }
        }
        return refs.filter { $0.target == nil && names.contains($0.branch) }
    }

    // owner/name of the first GitHub remote, with origin and upstream looked at first. hosts has
    // the real host of each name of the SSH config.
    static func gitHub(_ remotes: [GitRemote], hosts: [String: String] = [:]) -> String? {
        let all = remotes.filter { GitRemote.isGitHub(hosts[$0.host] ?? $0.host) }
        return ["upstream", "origin"].lazy.compactMap { name in
            all.first { $0.name == name }?.repo
        }.first ?? all.first?.repo
    }

    // The patch ID of each commit, from git patch-id: "<patch> <commit>" on a line.
    static func patches(_ output: String) -> [String: String] {
        var patches: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ").map(String.init)
            if parts.count == 2 { patches[parts[1]] = parts[0] }
        }
        return patches
    }
}
