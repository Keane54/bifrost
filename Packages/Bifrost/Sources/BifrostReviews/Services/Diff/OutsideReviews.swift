// The reviews you write on github.com (docs/behaviour/review-diff.md, "Since your review"). GitHub
// says which commit one was about but not what the target was then, so Bifrost has to work that
// out when it first sees the review. It knows the target from the poll before. If the target only
// moved on since, and that changed nothing about where the pull request starts, the merge bases
// are those of the review, and they're saved with it. Otherwise it's saved without them. It can't
// be compared then, but it's still your last review, and no older one ever stands in for it.
// A poll only has your newest review of each pull request, and GitHub makes one for every reply and
// every single comment too. So when it has a new one, Bifrost reads them and takes the newest that
// was a review of the whole.
import BifrostFoundation
import Foundation

@MainActor
package final class OutsideReviews {
    private let git: RepoGit
    private let files: ReviewFiles
    private let seen: SeenCommits
    // Your newest finished reviews of a pull request, by your login. nil: they can't be read.
    private let read: @MainActor (PRKey, String) async -> [OwnReview]?
    // One at a time, as each review goes by what's saved of the ones before it.
    private let work = SerialWork()
    // The targets of the last few polls, oldest first, and when each came. More than one, as
    // GitHub's search can take a while to list a review.
    private var polls: [(at: Date, targets: [PRKey: PRTarget])] = []
    private static let pollsKept = 3
    // The time of your newest review in the poll that has been looked at for good. It can be one
    // of a reply or a single comment, which is saved nowhere.
    private var settled: [PRKey: Date] = [:]

    // A review whose base git couldn't tell, as there's no clone yet or it couldn't fetch. shown is
    // the time of the newest one in that poll, and target what it was before the review.
    private struct Found {
        var shown: Date
        var at: Date
        var commit: CommitID
        var target: PRTarget?
    }
    // Those are tried again with each poll, without reading them again.
    private var waiting: [PRKey: Found] = [:]
    // The reviews of a poll have been read, so told can say more about it.
    package var changed: @MainActor () -> Void = {}

    package init(
        git: RepoGit, files: ReviewFiles, seen: SeenCommits,
        read: @escaping @MainActor (PRKey, String) async -> [OwnReview]?
    ) {
        self.git = git
        self.files = files
        self.seen = seen
        self.read = read
    }

    // A good poll came.
    package func polled(_ answer: PollAnswer, now: Date) {
        var isReading = false
        for pr in answer.reviewed + answer.closed {
            guard let yours = pr.yours, isNew(yours.at, pr) else { continue }
            isReading = true
            let earlier = polls.map { (at: $0.at, target: $0.targets[pr.key]) }
            work.add { [weak self] in
                await self?.find(pr, answer.viewer, yours.at, earlier)
            }
        }
        if isReading { work.add { [weak self] in self?.changed() } }
        var targets: [PRKey: PRTarget] = [:]
        for pr in answer.toReview { targets[pr.key] = pr.target }
        for pr in answer.reviewed { targets[pr.key] = pr.target }
        polls = (polls + [(now, targets)]).suffix(Self.pollsKept)
    }

    // The answer with the reviews you really gave, for the marks of the Reviewed tab. When you've
    // only replied or left single comments, the poll's own stays, as there's nothing older.
    package func told(_ answer: PollAnswer) -> PollAnswer {
        var answer = answer
        answer.reviewed = answer.reviewed.map(told)
        answer.closed = answer.closed.map(told)
        return answer
    }

    private func told(_ pr: ReviewedPR) -> ReviewedPR {
        guard let yours = pr.yours else { return pr }
        let saved = files[pr.key]
        if saved.unreadReview == nil {
            let last = saved.newestReview
            if last?.at == yours.at { return pr }
            if settled[pr.key] == yours.at || waiting[pr.key]?.shown == yours.at {
                return last.map(pr.with) ?? pr
            }
            if !isNew(yours.at, pr) { return pr }
        }
        var pr = pr
        pr.isUnsure = true
        return pr
    }

    // Wait until the work so far has ended. A test uses it.
    package func idle() async { await work.idle() }

    // False when the newest review of the poll is one that Bifrost knows all it can know about.
    private func isNew(_ at: Date, _ pr: ReviewedPR) -> Bool {
        if settled[pr.key] == at { return false }
        let saved = files[pr.key]
        if saved.unreadReview != nil { return true }
        let hasEarlier = polls.contains { $0.at < at }
        // Nobody needs the ones of a closed pull request from before Bifrost ran, or a base that
        // git still can't tell.
        if waiting[pr.key]?.shown == at { return pr.closure == nil || hasEarlier }
        guard let last = saved.newestReview else { return pr.closure == nil || hasEarlier }
        // Without a base it's tried again while there's a poll that can still tell it.
        return last.at == at ? last.base == nil && hasEarlier : last.at < at
    }

    // Save the newest review you wrote, with its base when that can be told. shown is the time of
    // the newest one in the poll, which may be a reply or a single comment.
    private func find(
        _ listed: ReviewedPR, _ viewer: String, _ shown: Date,
        _ polls: [(at: Date, target: PRTarget?)]
    ) async {
        // A poll that came while an earlier read was slow asked for the same.
        guard isNew(shown, listed) else { return }
        let pr = listed.key
        if let found = waiting[pr], found.shown == shown { return await save(found, of: listed) }
        // Not settled, so the next poll tries again.
        guard let reviews = await read(pr, viewer) else { return unread(shown, pr) }
        let fromHere = files[pr].submission?.operations.compactMap(\.githubID) ?? []
        let written = reviews.filter {
            $0.state != .pending && !$0.isReply && (!$0.isRemark || fromHere.contains($0.id))
        }
        guard let last = Self.newest(written) else {
            // The read has only the latest, so when none of those counts a review can be behind
            // them, unless everything up to there has been looked at before.
            let oldest = reviews.compactMap(\.submittedAt).min() ?? .distantPast
            let looked = files[pr].unreadReview == nil ? settled[pr] : nil
            let known = max(files[pr].newestReview?.at ?? .distantPast, looked ?? .distantPast)
            settled[pr] = shown
            if reviews.count >= DraftQueries.ownReviewsLimit, known < oldest {
                return unread(shown, pr)
            }
            return files.type(pr) { $0.unreadReview = nil }
        }
        guard last.isReal, let at = last.submittedAt,
            let commit = last.commit.flatMap(CommitID.init)
        else {
            settled[pr] = shown
            return unread(last.submittedAt ?? shown, pr)
        }
        let target = polls.last { $0.at < at }?.target
        await save(Found(shown: shown, at: at, commit: commit, target: target), of: listed)
    }

    private func save(_ found: Found, of listed: ReviewedPR) async {
        let (pr, at, commit) = (listed.key, found.at, found.commit)
        waiting[pr] = nil
        var base: ReviewedBase?
        if let target = found.target, target.name == listed.target?.name, !isKnown(at, files[pr]) {
            do {
                base = try await CloneReader(git: git, repo: pr.repo).base(
                    of: commit, pr, since: target)
            } catch { waiting[pr] = found }
        }
        if base != nil { seen.sent(commit, pr) }
        files.type(pr) {
            $0.unreadReview = nil
            if !isKnown(at, $0) {
                $0.lastReview = ReviewedVersion(commit: commit, base: base, at: at)
            }
        }
        if waiting[pr] == nil { settled[pr] = found.shown }
    }

    // True when what's saved is that review with its base, or a later one.
    private func isKnown(_ at: Date, _ saved: SavedReview) -> Bool {
        guard let last = saved.newestReview else { return false }
        return last.at == at ? last.base != nil : last.at > at
    }

    private func unread(_ at: Date, _ pr: PRKey) {
        if files[pr].unreadReview != at { files.type(pr) { $0.unreadReview = at } }
    }

    private static func newest(_ reviews: [OwnReview]) -> OwnReview? {
        reviews.max { $0.submittedAt ?? .distantFuture < $1.submittedAt ?? .distantFuture }
    }
}

extension CloneReader {
    // The base of the reviewed commit at any moment since the target was as it's given here, or
    // nil when it hasn't been the same one all that time.
    @concurrent func base(
        of commit: CommitID, _ pr: PRKey, since target: PRTarget
    ) async throws -> ReviewedBase? {
        // A ref of its own, so it never gets in the way of a round that fetches the PR.
        let ref = "refs/bifrost/target/\(pr.number)"
        _ = try await mustRun(.fetch(refspec: "+refs/heads/\(target.name.text):\(ref)"))
        let read = try await mustRun(.revParse(ref + "^{commit}"))
        guard let tip = CommitID(read.stdout.trimmed()), try await has(commit, pr),
            try await areAll([target.tip], in: tip)
        else { return nil }
        let bases = try await mergeBases(commit, target.tip)
        guard !bases.isEmpty, Set(bases) == Set(try await mergeBases(commit, tip)) else {
            return nil
        }
        return ReviewedBase(branch: target.name.text, mergeBases: bases)
    }
}
