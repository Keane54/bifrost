// Makes the comparison of the pull requests in the list before you open them, so their files are
// there at once (docs/behaviour/review-window.md, "What's read"). Each has its turn once PRFacts
// has read it, one at a time and at low priority, and a repository that isn't here yet is copied
// when nothing else is left to do. It's the same comparison as when you open one, it's kept with
// the reads (KeptFacts), and what you open never waits for another one.
import BifrostFoundation
import BifrostReviews
import Foundation

extension ReviewPageLinks {
    // What Files asks for. scope: another one than it opens with.
    func question(_ pr: PRKey, _ scope: ReviewScope? = nil) -> KeptFacts.Question {
        KeptFacts.Question(
            pr: pr, scope: scope ?? (hasReview(pr) ? .sinceReview : .all),
            review: saved(pr).reviewed, account: kept.account)
    }
}

@MainActor
final class FilesAhead {
    // How many pull requests get theirs ahead, and the largest ones that do.
    static let most = 40
    static let mostLines = 20_000, mostFiles = 300

    // What it was last made of, also when that couldn't be kept.
    private struct Made: Equatable {
        var question: KeptFacts.Question
        var head: CommitID
        var target: String
        var tip: CommitID?

        init(_ question: KeptFacts.Question, _ head: PRHead) {
            self.question = question
            (self.head, target, tip) = (head.read.head, head.read.baseRef, head.tip)
        }
    }

    private let links: ReviewPageLinks
    private let facts: PRFacts
    // The files of the one that's open are on their way, and those go first.
    var isWaiting: () -> Bool = { false }

    private(set) var running: Task<Void, Never>?
    // What's being compared, or nil while a repository is copied.
    private var question: KeptFacts.Question?
    private var made: [PRKey: Made] = [:]
    // The look at GitHub it last went on for, and the repositories that have had their turn since.
    private var look: Date?
    private var copied: Set<RepoName> = []
    // The next one would fail as well, so it waits for the next look. The one that met it goes last
    // then, or it could keep the others from their turn.
    private var isHeldUp = false
    private var failed: Set<PRKey> = []

    init(links: ReviewPageLinks, facts: PRFacts) {
        self.links = links
        self.facts = facts
    }

    // The next one has its turn, unless something's in the way. Whatever that is asks again.
    func goOn() {
        let look = links.list().lastPoll
        if look != self.look {
            self.look = look
            isHeldUp = false
            copied = []
        }
        guard facts.isUp, running == nil, !isHeldUp, !facts.isReading, !isWaiting()
        else { return }
        let rows = due
        guard !rows.isEmpty else { return }
        running = Task(priority: .utility) {
            let isDone = await next(of: rows)
            guard !Task.isCancelled else { return }
            running = nil
            question = nil
            if isDone { goOn() }
        }
    }

    // The window closed.
    func stop() {
        running?.cancel()
        running = nil
        question = nil
    }

    // The one that's being made right now, for whoever has opened it.
    func making(_ question: KeptFacts.Question) -> Task<Void, Never>? {
        self.question == question ? running : nil
    }

    // The ones that have been read since something last happened to them, and whose comparison
    // isn't here or is of something else.
    private var due: [PRQueueRow] {
        let kept = links.kept
        let isFull = kept.comparedCount >= Self.most
        let rows = facts.order().filter { row in
            guard row.id != facts.pr, let entry = kept[row.id], !isFull || !entry.compared.isEmpty,
                let head = entry.head, head.holds(for: row.stamp),
                entry.talk?.holds(for: row.stamp) == true, let now = head.reading.value
            else { return false }
            if let size = row.size,
                size.added + size.removed > Self.mostLines || size.files ?? 0 > Self.mostFiles
            {
                return false
            }
            let question = links.question(row.id)
            if let last = kept.compared(question), last.now.isStill(now) { return false }
            return made[row.id] != Made(question, now)
        }
        return rows.filter { !failed.contains($0.id) }
            + rows.filter { failed.contains($0.id) }
    }

    // False when there was nothing it could do.
    private func next(of rows: [PRQueueRow]) async -> Bool {
        var isHere: [RepoName: Bool] = [:]
        for row in rows {
            let pr = row.id
            if isHere[pr.repo] == nil { isHere[pr.repo] = await links.hasCopy(pr) }
            guard !Task.isCancelled else { return false }
            if isHere[pr.repo] == true {
                await compare(pr)
                return true
            }
        }
        // More can have been read meanwhile, and a copy takes the longest, so all that goes first.
        guard due.map(\.id) == rows.map(\.id) else { return true }
        guard facts.isIdle, !isWaiting(),
            let pr = rows.first(where: {
                !copied.contains($0.id.repo) && links.canCopyAhead($0.id)
            })?.id
        else { return false }
        copied.insert(pr.repo)
        await attempt(pr) { try await links.copyAhead(pr) }
        return true
    }

    private func compare(_ pr: PRKey) async {
        // You can have opened it by now.
        guard pr != facts.pr, let head = links.kept[pr]?.head?.reading.value else { return }
        let question = links.question(pr)
        self.question = question
        await attempt(pr) {
            let now = try await links.now(pr, head)
            try Task.checkCancellation()
            let comparison = try await links.compare(now, question.scope)
            try Task.checkCancellation()
            links.kept.keep(.init(question: question, now: now, comparison: comparison))
            made[pr] = Made(question, head)
        }
    }

    private func attempt(_ pr: PRKey, _ work: () async throws -> Void) async {
        do {
            try await work()
            failed.remove(pr)
        } catch {
            guard !Task.isCancelled else { return }
            failed.insert(pr)
            isHeldUp = true
        }
    }
}
