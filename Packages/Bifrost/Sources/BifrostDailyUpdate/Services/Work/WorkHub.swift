import BifrostFoundation
import Foundation

// Asks GitHub, through gh, how far the user's work in the picked repositories got
// (docs/behaviour/daily-update.md, "Repositories"). It only reads.
package struct WorkHub: Sendable {
    // The newest releases after a merge that are looked into, and the calls of one draft in all.
    static let releasesPerMerge = 3
    static let mostCompares = 30
    // A repository whose newest release is older than this may well ship some other way by now.
    static let stillReleases: TimeInterval = 90 * 86400

    package let gh: GHCommand

    package init(gh: GHCommand) {
        self.gh = gh
    }

    // The work since the time. merges has the merges of earlier updates that no release had yet.
    @concurrent package func read(
        repos: [String], since: Date, now: Date, merges: [PieceMerge]
    ) async -> Result<HubWork, MergedPRsError> {
        var result = await ask(for: repos, since: since)
        if let names = HubQuery.newNames(result.stdout, repos: repos) {
            result = await ask(for: names, since: since)
        }
        guard var work = HubQuery.parse(result.stdout, repos: repos) else {
            return .failure(MergedPRsReader.error(of: result))
        }
        let own = work.prs.compactMap { pr -> PieceMerge? in
            guard let commit = pr.mergeCommit, let at = pr.merged else { return nil }
            return PieceMerge(repo: pr.repo, commit: commit, at: at)
        }
        var calls = 0
        for merge in Array(Set(own + merges)).sorted(by: { $0.at > $1.at }) {
            // A repository that has no releases at all ships some other way, so there's no saying.
            // With more than one kind of tag, such as web-v2 and api-v5, a release has everybody's
            // merges in it and only ships its own part, so that doesn't say anything either.
            guard let releases = work.releases[merge.repo], let newest = releases.first,
                Set(releases.map(\.line)).count == 1
            else { continue }
            let later = releases.filter { $0.at > merge.at.date }.prefix(Self.releasesPerMerge)
            let isActive = now.timeIntervalSince(newest.at) < Self.stillReleases
            var answer = isActive ? Fact(.no, "the releases on GitHub", at: now) : .unknown
            if later.isEmpty {
                work.released[merge.commit] = answer
                continue
            }
            for release in later {
                guard calls < Self.mostCompares, !Task.isCancelled else {
                    answer = .unknown
                    break
                }
                calls += 1
                switch await holds(release, merge) {
                case true?: answer = Fact(.yes, "release \(release.name)", at: release.at)
                case false?: continue
                case nil: answer = .unknown
                }
                break
            }
            work.released[merge.commit] = answer
        }
        return .success(work)
    }

    private func ask(for repos: [String], since: Date) async -> ExecResult {
        await gh.run(
            ["api", "graphql", "--input", "-"], input: HubQuery.body(repos: repos, since: since),
            outputLimit: 8 * 1_048_576)
    }

    // Whether the release has the merge in its history. nil when GitHub doesn't say.
    private func holds(_ release: HubRelease, _ merge: PieceMerge) async -> Bool? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        guard let tag = release.tag.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        let result = await gh.run([
            "api", "repos/\(merge.repo)/compare/\(merge.commit)...\(tag)?per_page=1", "--jq",
            ".status",
        ])
        guard result.succeeded else { return nil }
        switch result.stdout.trimmed() {
        case "ahead", "identical": return true
        case "behind", "diverged": return false
        default: return nil
        }
    }
}
