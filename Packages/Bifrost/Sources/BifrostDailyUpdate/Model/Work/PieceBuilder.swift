import BifrostFoundation
import Foundation

// Puts what Git, GitHub and the board say together into pieces of work
// (docs/behaviour/daily-update.md, "Pieces of work"). The rules are fixed and nothing in here asks
// a model, so the same day always gives the same pieces.
struct PieceBuilder {
    // The most pieces that go to the writer, and how many of them can be there with nothing new.
    static let most = 25
    static let mostOngoing = 3
    static let mostCommits = 8

    var settings: DailySettings
    // The start of the period of each area that's on.
    var since: [String: Date]
    var repos: [RepoWork]
    // nil when GitHub didn't answer or isn't asked.
    var hub: HubWork?
    // nil when the board didn't answer or there is none.
    var board: [BoardTicket]?
    var covered: [Covered] = []

    struct Answer: Equatable {
        // What the writer gets.
        var pieces: [Piece] = []
        // What's left over, for "Not in the draft".
        var rest: [Piece] = []
    }

    func build() -> Answer {
        var answer = Answer()
        var ongoing: [Piece] = []
        for piece in (work() + reviews()).map(news(of:)) {
            let isLeftOut = newestCovered(piece)?.told == false
            if !piece.news.isEmpty || piece.blockedBy != nil && !isLeftOut {
                answer.pieces.append(piece)
            } else if piece.kind == .work, !piece.hasEnded, piece.toldBefore > 0, !isLeftOut {
                ongoing.append(piece)
            }
        }
        let newest: (Piece, Piece) -> Bool = {
            ($0.at?.date ?? .distantPast, $0.id) > ($1.at?.date ?? .distantPast, $1.id)
        }
        ongoing.sort(by: newest)
        answer.pieces.sort(by: newest)
        answer.rest = Array(answer.pieces.dropFirst(Self.most))
        answer.pieces = Array(answer.pieces.prefix(Self.most))
        answer.pieces += ongoing.prefix(min(Self.mostOngoing, Self.most - answer.pieces.count))
        return answer
    }

    private func newestCovered(_ piece: Piece) -> Covered? {
        covered.filter { $0.piece.isSame(as: piece) }.max { $0.sent < $1.sent }
    }

    // The tickets that the work names, to ask the board for them.
    func tickets() -> [String] {
        let named = strands().flatMap(\.tickets)
        let open = covered.filter { !$0.piece.hasEnded }.flatMap(\.piece.keys).compactMap {
            $0.hasPrefix("ticket:") ? String($0.dropFirst(7)) : nil
        }
        var seen = Set<String>()
        let tickets = (named + open).filter { seen.insert($0).inserted }
        return Array(tickets.prefix(BoardInput.maxTickets))
    }

    // MARK: - The parts of the work

    // One pull request with its commits, or the commits of one branch.
    private struct Strand {
        var repo: RepoWork
        var pr: HubPR?
        var commits: [WorkCommit]
        var branch: String?
        var tickets: [String]
        // Every name it goes by. Two strands that share one are the same work.
        var keys: Set<String>
        // The key that names it when it has no ticket.
        var ownKey: String
    }

    private func strands() -> [Strand] {
        repos.flatMap { repo -> [Strand] in
            var left = repo.commits
            var strands: [Strand] = []
            for pr in hub?.prs ?? [] where pr.repo == repo.gitHub {
                let own = left.filter { commit in
                    pr.commits.contains(commit.hash) || commit.hash == pr.mergeCommit
                        || commit.branch == pr.branch || Self.number(commit.subject) == pr.number
                }
                left.removeAll { own.contains($0) }
                // One that was closed without a merge is no news, whatever it was.
                if pr.state == .closed && own.isEmpty { continue }
                var tickets = TicketNames.find(in: pr.title) + TicketNames.find(inBranch: pr.branch)
                if tickets.isEmpty { tickets = TicketNames.find(in: Self.visible(pr.body)) }
                strands.append(
                    strand(repo, pr: pr, commits: own, branch: pr.branch, tickets: tickets))
            }
            let branches = Dictionary(grouping: left) { $0.branch ?? "" }
            for (branch, commits) in branches.sorted(by: { $0.key < $1.key }) {
                if !branch.isEmpty {
                    var tickets = TicketNames.find(inBranch: branch)
                    if tickets.isEmpty {
                        tickets = commits.flatMap { TicketNames.find(in: $0.subject) }
                    }
                    strands.append(
                        strand(repo, commits: commits, branch: branch, tickets: tickets))
                    continue
                }
                // The default branch has everybody's work in one line, so a ticket or a pull
                // request in the subject keeps its commits apart from the others.
                let parts = Dictionary(grouping: commits) { commit in
                    TicketNames.find(in: commit.subject).first
                        ?? Self.number(commit.subject).map { "#\($0)" } ?? ""
                }
                for (name, commits) in parts.sorted(by: { $0.key < $1.key }) {
                    strands.append(
                        strand(
                            repo, commits: commits, branch: nil,
                            tickets: name.isEmpty || name.hasPrefix("#") ? [] : [name],
                            number: Self.number(name)))
                }
            }
            return strands
        }
    }

    private func strand(
        _ repo: RepoWork, pr: HubPR? = nil, commits: [WorkCommit], branch: String?,
        tickets: [String], number: Int? = nil
    ) -> Strand {
        let home = repo.gitHub ?? repo.gitFolder
        // A name that looks like a ticket and that the board doesn't know isn't one.
        let known = tickets.filter { id in
            board.map { $0.contains { $0.id.uppercased() == id } } ?? true
        }
        var ownKey = "commits:\(home)"
        var keys = Set(known.map { "ticket:\($0)" })
        if let branch {
            ownKey = "branch:\(home):\(branch)"
            keys.insert(ownKey)
        }
        if let number { ownKey = "pr:\(home)#\(number)" }
        if let pr {
            ownKey = pr.key
            keys.formUnion(pr.issues.map(\.key))
        }
        keys.insert(ownKey)
        // Two of the same name in one repository are one piece of work done in two goes.
        let title = Scrub.title(pr?.title ?? "").lowercased()
        if pr != nil, title.count > 12 { keys.insert("title:\(home):\(title)") }
        return Strand(
            repo: repo, pr: pr, commits: commits.sorted { $0.at < $1.at }, branch: branch,
            tickets: tickets, keys: keys, ownKey: ownKey)
    }

    // 142 for "Keep the basket (#142)", as GitHub names a squashed pull request, and for "#142".
    private static func number(_ text: String) -> Int? {
        if let match = text.firstMatch(of: /\(#([0-9]+)\)\s*$/) { return Int(match.output.1) }
        return text.hasPrefix("#") ? Int(text.dropFirst()) : nil
    }

    private static func visible(_ body: String) -> String {
        body.replacing(/<!--.*?(-->|$)/.dotMatchesNewlines(), with: "")
    }

    // MARK: - One piece for the same work

    private func work() -> [Piece] {
        var groups: [[Strand]] = []
        for strand in strands() {
            // A strand can join two groups that had nothing in common until it came.
            let same = groups.indices.filter { index in
                groups[index].contains { !$0.keys.isDisjoint(with: strand.keys) }
            }
            var joined = [strand]
            for index in same.reversed() { joined = groups.remove(at: index) + joined }
            groups.append(joined)
        }
        var pieces = groups.map(piece)
        // A ticket of the user's that moved with nothing in the picked repositories, such as
        // something they wrote or arranged.
        for ticket in board ?? [] where !pieces.contains(where: { $0.keys.contains(key(ticket)) }) {
            let wasTold = covered.contains { $0.piece.keys.contains(key(ticket)) }
            guard ticket.isMine && ticket.changed != nil || wasTold else { continue }
            var piece = Piece(keys: [key(ticket)], kind: .work, what: ticket.title)
            piece.area = soleArea
            add(ticket, to: &piece)
            clean(&piece, of: repos.flatMap(\.names))
            pieces.append(piece)
        }
        return pieces + shipped(besides: pieces)
    }

    // Work of an earlier update that a release has since taken along, with nothing else going on.
    private func shipped(besides pieces: [Piece]) -> [Piece] {
        guard let released = hub?.released else { return [] }
        var shipped: [Piece] = []
        for entry in covered.sorted(by: { $0.sent > $1.sent }) {
            var piece = entry.piece
            let facts = piece.merges.map { released[$0.commit] ?? .unknown }
            // With more work on it since that isn't merged, the release only has a part of it.
            guard piece.kind == .work, !piece.hasEnded, piece.facts.merged.state == .yes,
                newestCovered(piece) == entry, Self.together(facts).state == .yes,
                !(pieces + shipped).contains(where: { $0.isSame(as: piece) })
            else { continue }
            piece.facts.released = Self.together(facts)
            piece.at = piece.facts.released.at
            shipped.append(piece)
        }
        return shipped
    }

    private func key(_ ticket: BoardTicket) -> String { "ticket:\(ticket.id.uppercased())" }

    private func piece(_ strands: [Strand]) -> Piece {
        let keys = strands.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        let tickets = (board ?? []).filter { keys.contains(key($0)) }
        // The one that's shown first when a piece has two: the user's own, and then the one that
        // changed last.
        let ticket = tickets.max {
            ($0.isMine ? 1 : 0, $0.changed ?? .distantPast, $1.id)
                < ($1.isMine ? 1 : 0, $1.changed ?? .distantPast, $0.id)
        }
        // Two clones of one repository both bring its pull requests.
        var numbers = Set<String>()
        let prs = strands.compactMap(\.pr).filter { numbers.insert($0.key).inserted }
        let commits = strands.flatMap(\.commits).sorted { $0.at < $1.at }
        let known = strands.flatMap(\.repo.names) + prs.map(\.branch)
        let issue = prs.lazy.flatMap(\.issues).first
        let newest = prs.max {
            ($0.merged ?? $0.created ?? .distantPast) < ($1.merged ?? $1.created ?? .distantPast)
        }
        let what =
            ticket?.title ?? issue.map { Scrub.title($0.title, names: known) }
            ?? newest.map { Scrub.title($0.title, names: known) }
            ?? Scrub.title(commits.first?.subject ?? "", names: known)
        let first =
            ticket.map(key) ?? keys.filter { $0.hasPrefix("ticket:") }.min()
            ?? strands.map(\.ownKey).min() ?? what
        var piece = Piece(
            keys: [first] + keys.subtracting([first]).sorted(), kind: .work, what: what)
        piece.area = area(of: strands.map(\.repo))
        piece.why = newest.flatMap { Scrub.why($0.body, names: known) }
        piece.milestone = newest?.milestone
        piece.links = prs.map(\.link)
        if let issue { piece.links.append(PieceLink(label: "#\(issue.number)", url: issue.url)) }
        // The commit that GitHub makes of a squashed branch repeats what the branch says.
        let own = commits.filter { commit in !prs.contains { $0.mergeCommit == commit.hash } }
        var seen = Set<String>()
        piece.commits = Array(
            own.map { Scrub.title($0.subject, names: known) }
                .filter { seen.insert($0).inserted }.suffix(Self.mostCommits))
        piece.patches = Array(Set(own.map(\.patch))).sorted()
        piece.shared = commits.contains(where: \.isShared) || prs.contains(where: \.isShared)
        piece.merges = prs.compactMap { pr in
            guard let commit = pr.mergeCommit, let at = pr.merged else { return nil }
            return PieceMerge(repo: pr.repo, commit: commit, at: at)
        }
        let loose = Self.loose(strands)
        setFacts(of: &piece, commits: commits, loose: loose, prs: prs)
        if let ticket {
            add(ticket, to: &piece, after: loose.last?.at, hasMore: !prs.isEmpty && !loose.isEmpty)
        }
        clean(&piece, of: known)
        piece.at = [
            commits.last?.at, prs.compactMap(\.merged).max(), prs.compactMap(\.created).max(),
            prs.compactMap { $0.reviewed.at?.date }.max(), ticket?.changed,
        ].compactMap { $0 }.max().map(Stamp.init)
        return piece
    }

    // The words of the board and of a milestone, without the names of the repositories.
    private func clean(_ piece: inout Piece, of names: [String]) {
        func text(_ value: String?) -> String? {
            value.map { Scrub.without(names, $0) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        // An empty list says that nothing's left, so one that only had names isn't known.
        func list(_ values: [String]?) -> [String]? {
            guard let values, !values.isEmpty else { return values }
            let clean = values.compactMap { text($0) }
            return clean.isEmpty ? nil : clean
        }
        piece.what = text(piece.what) ?? Scrub.nothing
        piece.why = text(piece.why)
        piece.blockedBy = piece.blockedBy.map { text($0) ?? "something else" }
        piece.next = text(piece.next)
        if let criteria = piece.criteria { piece.criteria?.left = list(criteria.left) }
        if let milestone = piece.milestone {
            piece.milestone?.name = text(milestone.name) ?? "A milestone"
            piece.milestone?.why = text(milestone.why)
            piece.milestone?.progress?.left = list(milestone.progress?.left)
        }
    }

    // MARK: - The facts

    // The commits that no pull request has and that aren't on the main branch: a branch without
    // one, or more work on a branch after its merge. One that repeats a commit that's accounted
    // for, such as a copy of the merge on another branch, isn't more work.
    private static func loose(_ strands: [Strand]) -> [WorkCommit] {
        var loose: [WorkCommit] = []
        var known = Set<String>()
        for strand in strands {
            for commit in strand.commits {
                var isIn = commit.isOnRemoteDefault
                if !isIn, let pr = strand.pr, pr.state != .closed {
                    let isAfter = pr.merged.map { commit.at > $0 } ?? false
                    isIn =
                        !isAfter || pr.commits.contains(commit.hash)
                        || pr.mergeCommit == commit.hash
                }
                if isIn { known.insert(commit.patch) } else { loose.append(commit) }
            }
        }
        return loose.filter { !known.contains($0.patch) }.sorted { $0.at < $1.at }
    }

    private func setFacts(
        of piece: inout Piece, commits: [WorkCommit], loose: [WorkCommit], prs all: [HubPR]
    ) {
        let prs = all.filter { $0.state != .closed }
        // A commit or a draft pull request only says that the user has started. It's built once
        // it's merged or somebody's asked to review it, and a ticket can say so as well (add).
        let isBuilt = prs.isEmpty
            ? !commits.isEmpty && commits.allSatisfy(\.isOnRemoteDefault)
            : loose.isEmpty && prs.allSatisfy { $0.state == .merged || !$0.isDraft }
        piece.facts.implemented = Fact(
            isBuilt ? .yes : .unknown,
            loose.isEmpty && !prs.isEmpty
                ? "PR #\(prs[0].number)" : commits.isEmpty ? nil : "your commits",
            at: commits.last?.at)
        if prs.isEmpty {
            piece.pushed = Self.pushed(commits)
            // Only the default branch as this Mac last saw it can say that it's merged without a
            // pull request. One that isn't there could have been merged since.
            if !commits.isEmpty, commits.allSatisfy(\.isOnRemoteDefault) {
                piece.facts.merged = Fact(.yes, "the main branch", at: commits.last?.at)
            } else if piece.pushed == .no {
                piece.facts.merged = Fact(.no, "your commits")
                piece.facts.inReview = Fact(.no, "your commits")
                piece.facts.released = Fact(.no, "your commits")
            }
            return
        }
        piece.pushed = loose.isEmpty ? .yes : Self.pushed(loose)
        // What's in no pull request yet keeps the whole piece from being approved, merged or
        // released. It certainly isn't when it's only on this Mac.
        let more: [Fact] =
            loose.isEmpty
            ? [] : [Fact(loose.contains { $0.pushed == .no } ? .no : .unknown, "your commits")]
        piece.facts.inReview =
            prs.map(\.inReviewFact).first { $0.state == .yes } ?? prs[0].inReviewFact
        piece.facts.reviewed = Self.together(
            prs.map(\.reviewed) + more.map { Fact(.unknown, $0.source) })
        piece.facts.merged = Self.together(prs.map(\.mergedFact) + more)
        piece.facts.released = Self.together(
            prs.map { (pr: HubPR) -> Fact in
                guard pr.state == .merged else { return Fact(.no, "PR #\(pr.number)") }
                return pr.mergeCommit.flatMap { hub?.released[$0] } ?? .unknown
            } + more)
        piece.changedSinceApproval =
            piece.facts.reviewed.state == .no && prs.contains(where: \.changedSinceApproval)
    }

    private static func pushed(_ commits: [WorkCommit]) -> FactState {
        let states = commits.map(\.pushed)
        return states.contains(.yes) ? .yes : FactState.all(states)
    }

    // The fact of several parts: the newest yes when each is one, else the first that isn't.
    private static func together(_ facts: [Fact]) -> Fact {
        let state = FactState.all(facts.map(\.state))
        let same = facts.filter { $0.state == state }
        guard state == .yes else { return same.first ?? .unknown }
        let newest = same.max { ($0.at?.date ?? .distantPast) < ($1.at?.date ?? .distantPast) }
        return newest ?? .unknown
    }

    // hasMore is true with more work than the pull requests have. A board often closes a ticket by
    // itself at a merge, so it can't say that the rest is finished too. work is the time of the
    // newest commit that isn't merged.
    private func add(
        _ ticket: BoardTicket, to piece: inout Piece, after work: Date? = nil,
        hasMore: Bool = false
    ) {
        piece.what = ticket.title
        piece.why = ticket.why ?? piece.why
        piece.milestone = ticket.milestone ?? piece.milestone
        piece.criteria = ticket.criteria
        piece.state = ticket.state
        piece.blockedBy = ticket.blockedBy
        piece.next = ticket.next
        piece.at = [piece.at, ticket.changed.map(Stamp.init)].compactMap { $0 }.max()
        if let url = ticket.url {
            piece.links.insert(PieceLink(label: ticket.id, url: url), at: 0)
        }
        // Every criterion is met, or it's in a state that the user calls finished. While its pull
        // request is open the board says too much, and Bifrost goes with the smaller claim.
        let isComplete = ticket.criteria?.isComplete == true
        let finished = settings.doneStates.contains {
            $0.trimmed().lowercased() == ticket.state?.lowercased()
        }
        // A state from before the last update or before that commit is about the earlier part. What
        // the last update said about it carries over by itself.
        let isNow = ticket.changed.map { $0 >= work ?? .distantPast } ?? false
        let says = finished && isNow || isComplete && isTicked(piece, after: work)
        // Neither a tick nor a new state touches the pull request, so GitHub's list may lack it.
        let wasOpen =
            piece.facts.merged.state == .unknown
            && newestCovered(piece)?.piece.facts.merged.state == .no
        if says, piece.facts.merged.state != .no, !hasMore, !wasOpen {
            piece.facts.confirmed = Fact(.yes, "your board", at: ticket.changed)
            if piece.facts.implemented.state != .yes {
                piece.facts.implemented = Fact(
                    .yes, "your board", at: piece.facts.implemented.at?.date)
            }
        } else if finished && isNow || isComplete {
            piece.facts.confirmed = Fact(.unknown, "your board")
        } else if ticket.criteria != nil {
            piece.facts.confirmed = Fact(.no, "your board")
        }
    }

    // Whether ticked criteria are about all of the work. A tick has no date, so they only are when
    // it's merged, or when there's been no work since the last update and they weren't all ticked
    // by then next to work that wasn't merged. While somebody's testing it, it isn't finished.
    private func isTicked(_ piece: Piece, after work: Date?) -> Bool {
        if piece.isInTest { return false }
        if piece.facts.merged.state == .yes { return true }
        guard work == nil else { return false }
        guard let last = newestCovered(piece)?.piece, last.criteria?.isComplete == true else {
            return true
        }
        return last.facts.confirmed.state == .yes || last.facts.merged.state == .yes
    }

    // MARK: - Areas and reviews

    private var areasOn: [String] { settings.areas.filter(\.on).map(\.id) }

    // With one area there's nothing to choose.
    private var soleArea: String? { areasOn.count == 1 ? areasOn.first : nil }

    // The area that the user gave to the repository, else nil for the writer to choose.
    private func area(of repos: [RepoWork]) -> String? {
        soleArea ?? repos.lazy.compactMap(\.area).first { areasOn.contains($0) }
    }

    private func reviews() -> [Piece] {
        (hub?.given ?? []).compactMap { review in
            guard let repo = repos.first(where: { $0.gitHub == review.repo }) else { return nil }
            var piece = Piece(
                keys: ["review:\(review.repo)#\(review.number)"], kind: .review,
                area: area(of: [repo]),
                what: Scrub.title(review.title, names: repo.names))
            piece.yourReview = review.verdict
            piece.at = Stamp(review.at)
            piece.links = [PieceLink(label: "PR #\(review.number)", url: review.url)]
            return piece
        }
    }

    // MARK: - What's new

    // The piece with what the earlier updates said about it, and what's new since.
    private func news(of piece: Piece) -> Piece {
        var piece = piece
        let before = covered.filter { $0.piece.isSame(as: piece) }.sorted { $0.sent > $1.sent }
        let last = before.first?.piece
        if piece.area == nil { piece.area = last?.area.flatMap { areasOn.contains($0) ? $0 : nil } }
        // The commits made straight on the main branch are other work every day.
        if !piece.id.hasPrefix("commits:") {
            piece.toldBefore = before.filter(\.told).map { $0.piece.toldBefore + 1 }.max() ?? 0
        }
        let start =
            piece.area.flatMap { since[$0] } ?? since.values.min() ?? .distantPast
        func isNew(_ at: Stamp?) -> Bool { at.map { $0.date >= start } ?? false }
        if piece.kind == .review {
            let isSame = last?.yourReview == piece.yourReview && last?.at == piece.at
            piece.news = isSame || !isNew(piece.at) ? [] : [.yourReview]
            return piece
        }
        if let last {
            // GitHub or the board can be away for a day. What they said before still holds, and
            // it's no news. A review can be over by now, and a milestone further along, so those
            // two don't carry over. With more commits nothing does, as they may be in none of it,
            // and what's being tested again isn't finished.
            let isMore = piece.patches.contains { !last.patches.contains($0) }
            for name in [FactName.implemented, .merged, .released, .confirmed]
            where !isMore && piece.facts[name].state == .unknown
                && last.facts[name].state == .yes && !(name == .confirmed && piece.isInTest)
            {
                piece.facts.set(name, last.facts[name])
            }
            // A merge does touch it, so one that isn't in GitHub's list still isn't merged.
            if hub != nil, piece.facts.merged.state == .unknown, last.facts.merged.state == .no,
                last.facts.merged.source?.hasPrefix("PR #") == true
            {
                piece.facts.merged = last.facts.merged
            }
            piece.milestone =
                piece.milestone ?? last.milestone.map { WorkMilestone(name: $0.name, why: $0.why) }
            piece.why = piece.why ?? last.why
        }
        var news: [News] = []
        let done = Set(last?.patches ?? [])
        if piece.patches.contains(where: { !done.contains($0) }),
            last != nil || isNew(piece.facts.implemented.at)
        {
            news.append(.newWork)
        }
        for name in FactName.allCases where piece.facts[name].state == .yes {
            guard let item = News(name) else { continue }
            let isKnown = last.map { $0.facts[name].state == .yes } ?? !isNew(piece.facts[name].at)
            if !isKnown { news.append(item) }
        }
        // Up for review stops being the news once it's merged.
        if piece.facts.merged.state == .yes { news.removeAll { $0 == .inReview } }
        if let last {
            if (piece.criteria?.done ?? 0) > (last.criteria?.done ?? 0) { news.append(.criterion) }
            if piece.blockedBy != nil && last.blockedBy == nil { news.append(.blocked) }
            if board != nil && piece.blockedBy == nil && last.blockedBy != nil {
                news.append(.unblocked)
            }
        } else if piece.blockedBy != nil {
            news.append(.blocked)
        }
        // A ticket that moved with nothing else to show for it.
        if news.isEmpty, !piece.hasCode,
            last.map({ $0.state != piece.state }) ?? isNew(piece.at)
        {
            news.append(.newWork)
        }
        // The patches of every update stay together, so an old one never comes back as new.
        piece.patches = Array(Set(piece.patches).union(done)).sorted()
        piece.merges = Array(Set(piece.merges).union(last?.merges ?? []))
            .sorted { $0.commit < $1.commit }
        piece.news = news
        return piece
    }
}

extension Facts {
    mutating func set(_ name: FactName, _ fact: Fact) {
        switch name {
        case .implemented: implemented = fact
        case .inReview: inReview = fact
        case .reviewed: reviewed = fact
        case .merged: merged = fact
        case .released: released = fact
        case .confirmed: confirmed = fact
        }
    }
}
