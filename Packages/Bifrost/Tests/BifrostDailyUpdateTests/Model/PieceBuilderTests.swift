import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The hard cases of the pieces of work (docs/behaviour/daily-update.md, "Pieces of work").

private let shop = "example/shop"

private func commit(
    _ subject: String, _ hash: String = UUID().uuidString, branch: String? = "basket",
    patch: String? = nil, at: Date = day(1, 15), pushed: FactState = .yes, main: Bool = false,
    shared: Bool = false
) -> WorkCommit {
    WorkCommit(
        hash: hash, patch: patch ?? hash, subject: subject, at: at, branch: branch,
        isOnRemoteDefault: main, pushed: pushed, isShared: shared)
}

private func repo(
    _ commits: [WorkCommit] = [], area: String? = nil, gitHub: String? = shop,
    path: String = "/work/shop"
) -> RepoWork {
    var repo = RepoWork(path: path, gitFolder: path + "/.git", area: area, gitHub: gitHub)
    repo.commits = commits
    repo.branches = Array(Set(commits.compactMap(\.branch)))
    return repo
}

private func pr(
    _ number: Int = 91, _ title: String = "Keep the basket when a payment fails",
    state: HubPR.State = .open, branch: String = "basket", head: String = "head",
    commits: [String] = [], reviews: [HubPR.Review] = [], merged: Date? = nil, body: String = "",
    created: Date = day(1, 12), isDraft: Bool = false
) -> HubPR {
    HubPR(
        repo: shop, number: number, title: title,
        url: "https://github.com/example/shop/pull/\(number)", body: body, state: state,
        isDraft: isDraft, created: created, merged: merged, branch: branch, head: head,
        mergeCommit: merged == nil ? nil : "merge\(number)", milestone: nil, issues: [],
        reviews: reviews, commits: commits, isShared: false)
}

private func hub(_ prs: [HubPR], released: [String: Fact] = [:]) -> HubWork {
    var hub = HubWork(login: "me", prs: prs, given: [], releases: [:], isCut: false)
    hub.released = released
    return hub
}

private func ticket(
    _ id: String = "SHOP-7", state: String? = nil, criteria: WorkProgress? = nil,
    blockedBy: String? = nil, changed: Date? = nil, next: String? = nil
) -> BoardTicket {
    BoardTicket(
        id: id, title: "Pay again without losing the basket", url: nil, isMine: true,
        why: "People have to start again", milestone: nil, criteria: criteria, state: state,
        changed: changed, blockedBy: blockedBy, next: next)
}

private func build(
    _ repos: [RepoWork], hub: HubWork? = nil, board: [BoardTicket]? = nil,
    covered: [Covered] = [], areas: [WorkArea] = [areaOne],
    change: (inout DailySettings) -> Void = { _ in }
) -> PieceBuilder.Answer {
    var config = settings(areas: areas)
    change(&config)
    return PieceBuilder(
        settings: config,
        since: Dictionary(uniqueKeysWithValues: areas.map { ($0.id, day(1, 9)) }), repos: repos,
        hub: hub, board: board, covered: covered
    ).build()
}

private func sent(_ piece: Piece, _ back: Int = 1, told: Bool = true) -> Covered {
    Covered(area: "area-1", sent: day(back, 9), told: told, piece: piece)
}

@Suite("the pieces of work", .testTimeLimit)
struct PieceBuilderTests {
    // Locally a squashed branch looks unmerged, and its commit on main looks like more work.
    @Test func aSquashedBranchIsOnePiece() throws {
        let commits = [
            commit("Hold the basket", "a"), commit("Cover a second try", "b"),
            commit(
                "Keep the basket when a payment fails (#91)", "merge91", branch: nil, main: true),
        ]
        let pull = pr(state: .merged, commits: ["a", "b"], merged: day(1, 16))
        let pieces = build([repo(commits)], hub: hub([pull])).pieces
        let piece = try #require(pieces.first)
        expectEqual(pieces.count, 1)
        expectEqual(piece.facts.merged, Fact(.yes, "PR #91", at: day(1, 16)))
        expectEqual(piece.commits, ["Hold the basket", "Cover a second try"])
        expectEqual(piece.what, "Keep the basket when a payment fails")
        expectEqual(piece.news, [.newWork, .merged])
    }

    @Test func aTicketAPullRequestAndThreeCommitsAreOnePiece() throws {
        let commits = ["One", "Two", "Three"].map { commit($0, branch: "shop-7-basket") }
        let pulls = [
            pr(91, "Keep the basket (SHOP-7)", state: .merged, branch: "x", merged: day(1, 12)),
            pr(92, "Cover a second try", branch: "shop-7-basket"),
        ]
        let board = [ticket(state: "In progress", next: "try it with a real card")]
        let pieces = build([repo(commits)], hub: hub(pulls), board: board).pieces
        let piece = try #require(pieces.first)
        #expect(pieces.count == 1 && piece.id == "ticket:SHOP-7")
        expectEqual(piece.what, "Pay again without losing the basket")
        // One of its two pull requests is still open, so it isn't merged.
        expectEqual(piece.facts.merged.state, .no)
        expectEqual(piece.next, "try it with a real card")
    }

    @Test func aRebaseIsNotNewWork() throws {
        let old = commit("Hold the basket", patch: "p1", at: day(3, 12))
        let told = piece(of: old)
        let again = commit("Hold the basket", patch: "p1", at: day(0, 8))
        let quiet = build([repo([again])], hub: hub([]), covered: [sent(told)])
        #expect(quiet.pieces.allSatisfy { $0.news.isEmpty && $0.toldBefore == 1 })
        // An amend that changes the code is more work on the same piece.
        let amended = commit("Hold the basket", patch: "p2", at: day(0, 8))
        let more = build([repo([amended])], hub: hub([]), covered: [sent(told)]).pieces
        #expect(more.map(\.news) == [[.newWork]] && more.first?.toldBefore == 1)
    }

    private func piece(of commit: WorkCommit) -> Piece {
        var piece = Piece(
            keys: ["branch:\(shop):basket"], kind: .work, area: "area-1", what: commit.subject)
        piece.patches = [commit.patch]
        piece.facts.implemented = Fact(.yes, "your commits", at: commit.at)
        return piece
    }

    @Test func anApprovalOfAnOlderHeadIsNoApproval() throws {
        let old = HubPR.Review(approves: true, commit: "older", at: day(1, 13))
        let piece = try #require(
            build([repo()], hub: hub([pr(reviews: [old])])).pieces.first)
        #expect(piece.facts.reviewed.state == .no && piece.changedSinceApproval)
        let new = HubPR.Review(approves: true, commit: "head", at: day(1, 14))
        let good = try #require(
            build([repo()], hub: hub([pr(reviews: [new])])).pieces.first)
        #expect(good.facts.reviewed.state == .yes && !good.changedSinceApproval)
        expectEqual(good.news, [.inReview, .reviewed])
        // Somebody else asks for changes on the same version.
        let against = HubPR.Review(approves: false, commit: "head", at: day(1, 15))
        expectEqual(pr(reviews: [new, against]).reviewed.state, .no)
        // GitHub no longer knows the commit, so nobody can tell.
        let gone = HubPR.Review(approves: true, commit: nil, at: day(1, 13))
        expectEqual(pr(reviews: [gone]).reviewed.state, .unknown)
    }

    // With GitHub away, a pushed branch could be anywhere between local and released.
    @Test func unknownNeverReadsAsNo() throws {
        let away = try #require(build([repo([commit("Hold the basket")])]).pieces.first)
        for name in [FactName.inReview, .reviewed, .merged, .released, .confirmed] {
            expectEqual(away.facts[name].state, .unknown)
        }
        expectEqual(away.pushed, .yes)
        // What was never pushed can't be merged.
        let local = try #require(
            build([repo([commit("Hold the basket", pushed: .no)])]).pieces.first)
        #expect(local.facts.merged.state == .no && local.pushed == .no)
        // A repository with no releases at all may ship some other way.
        let merged = pr(state: .merged, merged: day(1, 16))
        let piece = try #require(build([repo()], hub: hub([merged])).pieces.first)
        expectEqual(piece.facts.released.state, .unknown)
        expectEqual(FactState.all([.yes, .unknown]), .unknown)
        expectEqual(FactState.all([.no, .unknown]), .no)
        expectEqual(FactState.all([]), .unknown)
    }

    @Test func aReleaseNextWeekIsNews() throws {
        let merged = pr(state: .merged, merged: day(3, 16))
        var told = try #require(
            PieceBuilder(
                settings: settings(), since: ["area-1": day(4, 9)], repos: [repo()],
                hub: hub([merged], released: ["merge91": Fact(.no)])
            ).build().pieces.first)
        expectEqual(told.facts.released.state, .no)
        told.toldBefore = 1
        // Nothing else happened to it, and GitHub's list no longer has it.
        let shipped = hub([], released: ["merge91": Fact(.yes, "release 4.2", at: day(0, 8))])
        let piece = try #require(
            build([repo()], hub: shipped, covered: [sent(told)]).pieces.first)
        #expect(piece.news == [.released] && piece.toldBefore == 2)
        expectEqual(piece.facts.merged.state, .yes)
        // And once it's told, it isn't news again.
        #expect(build([repo()], hub: shipped, covered: [sent(piece)]).pieces.isEmpty)
    }

    // The board says Done while the pull request is open and changed since its approval.
    @Test func theBoardAndGitHubDisagree() throws {
        let old = HubPR.Review(approves: true, commit: "older", at: day(1, 13))
        let board = [ticket(state: "Done", changed: day(1, 16))]
        let pull = pr(91, "Keep the basket (SHOP-7)", reviews: [old])
        let piece = try #require(
            build([repo()], hub: hub([pull]), board: board) { $0.doneStates = ["done"] }
                .pieces.first)
        #expect(piece.facts.confirmed.state == .unknown && piece.facts.merged.state == .no)
        // Done by itself proves nothing until the user says that it's one of their finished states.
        let merged = pr(91, "Keep the basket (SHOP-7)", state: .merged, merged: day(1, 12))
        let plain = try #require(build([repo()], hub: hub([merged]), board: board).pieces.first)
        expectEqual(plain.facts.confirmed.state, .unknown)
        let finished = try #require(
            build([repo()], hub: hub([merged]), board: board) { $0.doneStates = ["Done"] }
                .pieces.first)
        expectEqual(finished.facts.confirmed.state, .yes)
        #expect(finished.facts.released.state != .yes)
        // An open criterion is a clear no.
        let open = [ticket(criteria: WorkProgress(done: 2, total: 3, left: ["Try twice"]))]
        let more = try #require(build([repo()], hub: hub([merged]), board: open).pieces.first)
        expectEqual(more.facts.confirmed.state, .no)
    }

    // Yesterday GitHub said merged. Today it's away, and that's still so.
    @Test func whatWasKnownStaysKnownWhenGitHubIsAway() throws {
        let merged = pr(state: .merged, merged: day(3, 16))
        let work = repo([commit("Hold the basket", at: day(3, 12))])
        let before = PieceBuilder(
            settings: settings(), since: ["area-1": day(4, 9)], repos: [work],
            hub: hub([merged])
        ).build().pieces
        let told = try #require(before.first)
        let piece = try #require(build([work], covered: [sent(told)]).pieces.first)
        #expect(piece.facts.merged.state == .yes && !piece.news.contains(.merged))
        expectEqual(piece.facts.inReview.state, .unknown)
    }

    // The first pull request of a ticket is merged and out, and the second part has none yet. The
    // whole of it isn't merged, whatever the first one or a board that closes tickets says.
    @Test func moreWorkOnATicketIsNotMergedWithTheFirstPart() throws {
        let done = pr(91, "Keep it (SHOP-7)", state: .merged, branch: "x", merged: day(1, 12))
        let github = hub([done], released: ["merge91": Fact(.yes, "release 4.2", at: day(1, 14))])
        let board = [ticket(state: "Done", changed: day(1, 12))]
        func built(_ commits: [WorkCommit], _ hub: HubWork, _ covered: [Covered] = []) throws
            -> Piece
        {
            try #require(
                build([repo(commits)], hub: hub, board: board, covered: covered) {
                    $0.doneStates = ["Done"]
                }.pieces.first)
        }
        let first = try built([], github)
        #expect(first.facts.merged.state == .yes && first.facts.released.state == .yes)
        expectEqual(first.facts.confirmed.state, .yes)
        let claims: [FactName] = [.implemented, .reviewed, .merged, .released, .confirmed]
        let local = commit("Try twice", branch: "shop-7-twice", pushed: .no)
        let pushed = commit("Try twice", branch: "shop-7-twice")
        // On the branch of the first one, after its merge.
        let after = commit("Try twice", branch: "x", at: day(1, 15))
        for more in [local, pushed, after] {
            // The same day.
            let today = try built([more], github)
            #expect(today.id == "ticket:SHOP-7" && today.pushed == more.pushed)
            #expect(claims.allSatisfy { today.facts[$0].state != .yes })
            expectEqual(today.facts.merged.state, (more.pushed == .no ? .no : .unknown))
            let text = "It's merged."
            let sentence = DraftSentence(id: "1", heading: 0, text: text, work: [today.id])
            let now = AreaWork(pieces: [today], sentences: [sentence])
            expectEqual(DraftNotes.notes(on: now, draft: text).count, 1)
            // The next day GitHub's list no longer has the first one.
            let named = commit(
                "Try twice", branch: "shop-7-twice", at: day(0, 8), pushed: more.pushed)
            let next = try built([named], hub([]), [sent(first)])
            #expect(next.toldBefore == 1 && next.news == [.newWork])
            #expect(claims.allSatisfy { next.facts[$0].state != .yes })
            // On a quiet day after that, the board still only means the first part.
            let quiet = build(
                [repo()], hub: hub([]), board: [ticket(state: "Done")], covered: [sent(today)]
            ) { $0.doneStates = ["Done"] }
            expectEqual(quiet.pieces.first?.news, [])
            expectEqual(quiet.pieces.first?.facts.confirmed.state, .unknown)
            // A release of the first one is no release of this.
            var told = today
            told.merges = [PieceMerge(repo: shop, commit: "merge91", at: day(1, 12))]
            var waiting = first
            (waiting.facts.released, waiting.facts.confirmed) = (.unknown, .unknown)
            let released = hub([], released: github.released)
            let later = build([repo()], hub: released, covered: [sent(waiting, 2), sent(told)])
            #expect(later.pieces.allSatisfy { $0.facts.released.state != .yes })
        }
        // A copy of the merge on a release branch is nothing more.
        let copies = [
            commit("Keep it (#91)", "merge91", branch: nil, patch: "p", main: true),
            commit("Keep it (#91)", branch: "release-4", patch: "p", at: day(1, 15)),
        ]
        try expectEqual(built(copies, github).facts.released.state, .yes)
    }

    @Test func theAreaOfARepositoryWins() throws {
        let two = [areaOne, WorkArea(id: "area-2", name: "Beta")]
        let work = [commit("Hold the basket")]
        expectEqual(build([repo(work, area: "area-2")], areas: two).pieces.first?.area, "area-2")
        // With none, the writer goes by the descriptions. With one area, there's nothing to choose.
        #expect(build([repo(work)], areas: two).pieces.first?.area == nil)
        #expect(build([repo(work, area: "gone")], areas: two).pieces.first?.area == nil)
        expectEqual(build([repo(work)]).pieces.first?.area, "area-1")
    }

    @Test func aCoAuthorMakesItShared() throws {
        let piece = try #require(
            build([repo([commit("One"), commit("Two", shared: true)])]).pieces.first)
        #expect(piece.shared)
    }

    @Test func aReviewIsAPieceOfItsOwn() throws {
        var work = hub([])
        let review = GivenReview(
            repo: shop, number: 12, title: "Refund emails (#9)",
            url: "https://github.com/example/shop/pull/12", verdict: "approved", at: day(1, 14))
        work.given = [review]
        let piece = try #require(build([repo()], hub: work).pieces.first)
        #expect(piece.kind == .review && piece.what == "Refund emails")
        #expect(piece.news == [.yourReview] && piece.yourReview == "approved")
        #expect(build([repo()], hub: work, covered: [sent(piece)]).pieces.isEmpty)
        work.given = [
            GivenReview(
                repo: shop, number: 12, title: "Old", url: review.url, verdict: "approved",
                at: day(2, 14))
        ]
        #expect(build([repo()], hub: work).pieces.isEmpty)
    }

    // A blocked piece is in every draft until it isn't blocked, and that's news too.
    @Test func aBlockedPieceStaysUntilItIsNot() throws {
        let blocked = [ticket(state: "Blocked", blockedBy: "a test account", changed: day(1, 12))]
        let first = try #require(build([], board: blocked).pieces.first)
        #expect(first.news.contains(.blocked) && first.blockedBy == "a test account")
        let quiet = [ticket(state: "Blocked", blockedBy: "a test account")]
        let second = try #require(build([], board: quiet, covered: [sent(first)]).pieces.first)
        #expect(second.news.isEmpty && second.toldBefore == 1)
        let free = [ticket(state: "Blocked")]
        let third = try #require(build([], board: free, covered: [sent(second)]).pieces.first)
        expectEqual(third.news, [.unblocked])
    }

    // A quiet day has what the user is still on, at most three of it, and only what was told.
    @Test func aQuietDayHasWhatIsStillGoingOn() {
        let ids = (1...5).map { "SHOP-\($0)" }
        let covered = ids.map { id in
            sent(Piece(keys: ["ticket:\(id)"], kind: .work, area: "area-1", what: id))
        }
        let board = ids.map { ticket($0) }
        let pieces = build([], board: board, covered: covered).pieces
        #expect(pieces.count == 3 && pieces.allSatisfy { $0.news.isEmpty })
        let unseen = covered.map { sent($0.piece, told: false) }
        #expect(build([], board: board, covered: unseen).pieces.isEmpty)
    }

    // A name that only looks like a ticket doesn't pull two pieces together.
    @Test func aNameTheBoardDoesNotKnowIsNoTicket() {
        let work = repo([
            commit("Read it as TEXT-8", branch: "one"), commit("Write it as TEXT-8", branch: "two"),
        ])
        expectEqual(build([work], board: []).pieces.count, 2)
        expectEqual(build([work]).pieces.count, 1)
        expectEqual(TicketNames.find(in: "Read UTF-8 and SHA-256 for SHOP-12"), ["SHOP-12"])
        expectEqual(TicketNames.find(inBranch: "me/shop-142-retry"), ["SHOP-142"])
        expectEqual(TicketNames.find(inBranch: "fix-2-things"), [])
    }

    // "Start on the retry" isn't "I've added a retry". A commit and a draft pull request say that
    // the user is on it, and it's built once something else says so.
    @Test func aStartIsNotBuilt() throws {
        let work = commit("Start on the retry")
        func built(
            _ commits: [WorkCommit], _ prs: [HubPR] = [], _ board: [BoardTicket]? = nil,
            covered: [Covered] = []
        ) throws -> Piece {
            try #require(
                build([repo(commits)], hub: hub(prs), board: board, covered: covered).pieces.first)
        }
        let started = try built([work])
        #expect(started.facts.implemented.state == .unknown && started.news == [.newWork])
        expectEqual(PlainSentence.text(started), "Start on the retry - in progress.")
        try expectEqual(built([work], [pr(isDraft: true)]).facts.implemented.state, .unknown)
        // Two pull requests for one ticket, and one of them is a draft.
        let two = [
            pr(91, "Keep it (SHOP-7)", state: .merged, branch: "x", merged: day(1, 12)),
            pr(92, "Cover it (SHOP-7)", branch: "y", isDraft: true),
        ]
        let cover = commit("Cover it", branch: "y")
        try expectEqual(built([cover], two).facts.implemented.state, .unknown)
        let ready = try built([work], [pr()])
        expectEqual(ready.facts.implemented.state, .yes)
        let onMain = commit("Fix it", branch: nil, main: true)
        try expectEqual(built([onMain]).facts.implemented.state, .yes)
        let ticked = [ticket(criteria: WorkProgress(done: 2, total: 2, left: []))]
        let named = commit("Try again", branch: "shop-7-retry")
        // Ticked criteria have no date, so they don't say it about a branch that isn't merged.
        try expectEqual(built([named], [], ticked).facts.implemented.state, .unknown)
        // It was ready yesterday, and today there's more to do on it.
        let more = commit("Start on a second try", patch: "new")
        try expectEqual(
            built([work, more], covered: [sent(ready)]).facts.implemented.state, .unknown)
    }

    // Every criterion is ticked, and then there's more work. A tick has no date, and the ticket's
    // own can be later for another reason, so neither says that the new work is finished.
    @Test(arguments: [nil, day(0, 8)])
    func tickedCriteriaSayNothingAboutLaterWork(changed: Date?) throws {
        let ticked = [
            ticket(
                state: "In progress", criteria: WorkProgress(done: 2, total: 2, left: []),
                changed: changed)
        ]
        func built(_ commits: [WorkCommit], _ prs: [HubPR], _ covered: [Covered] = []) throws
            -> Piece
        {
            try #require(
                build([repo(commits)], hub: hub(prs), board: ticked, covered: covered)
                    .pieces.first)
        }
        func isOpen(_ piece: Piece) -> Bool {
            piece.facts.implemented.state != .yes && piece.facts.confirmed.state == .unknown
        }
        let done = pr(91, "Keep it (SHOP-7)", state: .merged, branch: "x", merged: day(1, 12))
        let finished = try built([], [done])
        expectEqual(finished.facts.confirmed.state, .yes)
        let draft = pr(92, "Try twice (SHOP-7)", branch: "shop-7-twice", isDraft: true)
        // A draft with no work since the last update, and the last criterion ticked today. The
        // board says finished and its author says it isn't ready, so nobody knows.
        let half = [ticket(criteria: WorkProgress(done: 1, total: 2, left: ["Try twice"]))]
        let started = try #require(
            build(
                [repo([commit("Try twice", branch: "shop-7-twice")])], hub: hub([draft]),
                board: half
            ).pieces.first)
        expectEqual(started.facts.implemented.state, .unknown)
        let onlyDraft = try built([], [draft], [sent(started)])
        #expect(isOpen(onlyDraft) && onlyDraft.news == [.criterion], "only a draft")
        for pushed in [FactState.yes, .no] {
            let more = commit("Try twice", branch: "shop-7-twice", pushed: pushed)
            // With no pull request, with a draft, and next to one that's merged.
            let alone = try built([more], [])
            #expect(isOpen(alone), "no pull request, pushed: \(pushed)")
            #expect(try isOpen(built([more], [draft])), "a draft, pushed: \(pushed)")
            #expect(try isOpen(built([more], [done])), "after a merge, pushed: \(pushed)")
            #expect(try isOpen(built([more], [done, draft])), "a merge and a draft")
            // The day after the merge, which GitHub's list no longer has.
            let next = try built([more], [], [sent(finished)])
            #expect(isOpen(next), "the day after a merge, pushed: \(pushed)")
            // And a quiet day after that, with nothing in the list but the ticket.
            for told in [alone, next] {
                #expect(try isOpen(built([], [], [sent(told)])), "a quiet day")
            }
        }
    }

    // Ticked criteria still finish what's merged, what has no code, and what was ticked with no
    // work on it since the last update.
    @Test func tickedCriteriaFinishTheRest() throws {
        let ticked = [ticket(criteria: WorkProgress(done: 2, total: 2, left: []))]
        func built(_ commits: [WorkCommit], _ prs: [HubPR], _ covered: [Covered] = []) throws
            -> Facts
        {
            try #require(
                build([repo(commits)], hub: hub(prs), board: ticked, covered: covered)
                    .pieces.first
            ).facts
        }
        let done = pr(91, "Keep it (SHOP-7)", state: .merged, branch: "x", merged: day(1, 12))
        try expectEqual(built([], [done]).confirmed.state, .yes)
        try expectEqual(built([], [done]).implemented.state, .yes)
        let onMain = commit("Keep it (SHOP-7)", branch: nil, main: true)
        try expectEqual(built([onMain], []).confirmed.state, .yes)
        // Ready for review is built, and not finished before it's merged.
        let ready = try built([], [pr(92, "Try twice (SHOP-7)")])
        #expect(ready.implemented.state == .yes && ready.confirmed.state == .unknown)
        // One was open at the last update, and there's been no work since.
        let open = [ticket(criteria: WorkProgress(done: 1, total: 2, left: ["Try twice"]))]
        let work = commit("Try twice", branch: "shop-7-twice")
        let told = try #require(build([repo([work])], hub: hub([]), board: open).pieces.first)
        expectEqual(told.facts.confirmed.state, .no)
        try expectEqual(built([], [], [sent(told)]).confirmed.state, .yes)
        // What was open at the last update has been merged since.
        let waiting = try #require(
            build([repo()], hub: hub([pr(91, "Keep it (SHOP-7)")]), board: ticked).pieces.first)
        try expectEqual(built([], [done], [sent(waiting)]).confirmed.state, .yes)
        // And something with no code at all.
        let written = [
            ticket(criteria: WorkProgress(done: 2, total: 2, left: []), changed: day(1, 12))
        ]
        expectEqual(build([], board: written).pieces.first?.facts.confirmed.state, .yes)
    }

    // The board finishes a ticket while its pull request waits. That doesn't touch the pull
    // request, so it isn't in GitHub's answer the next day, or the day after.
    @Test(arguments: [true, false])
    func aQuietPullRequestIsNotFinished(isDraft: Bool) throws {
        func next(_ board: BoardTicket, after told: Piece?) throws -> Piece {
            let pull = pr(92, "Try twice (SHOP-7)", branch: "shop-7-twice", isDraft: isDraft)
            let work = commit("Try twice", branch: "shop-7-twice")
            return try #require(
                build(
                    [repo(told == nil ? [work] : [])], hub: hub(told == nil ? [pull] : []),
                    board: [board], covered: told.map { [sent($0)] } ?? []
                ) { $0.doneStates = ["Done"] }.pieces.first)
        }
        let half = ticket(criteria: WorkProgress(done: 1, total: 2, left: ["Try twice"]))
        let opened = try next(half, after: nil)
        expectEqual(opened.facts.merged.state, .no)
        let quiet = try next(half, after: opened)
        expectEqual(quiet.facts.merged.state, .no)
        for told in [opened, quiet] {
            for board in [
                ticket(criteria: WorkProgress(done: 2, total: 2, left: [])),
                ticket(state: "Done", changed: day(0, 8)),
            ] {
                let piece = try next(board, after: told)
                #expect(piece.facts.confirmed.state == .unknown && piece.facts.merged.state == .no)
                // Ready for review is built, and a draft isn't.
                expectEqual(piece.facts.implemented.state, (isDraft ? .unknown : .yes))
            }
        }
    }

    // The fix is merged and somebody's still testing it.
    @Test(arguments: [nil, WorkProgress(done: 2, total: 2, left: [])])
    func workInQAIsNotConfirmed(criteria: WorkProgress?) throws {
        let fix = pr(91, "Ask the dock again (SHOP-7)", state: .merged, merged: day(1, 14))
        var board = ticket(state: "In QA", criteria: criteria, changed: day(1, 15))
        board.title = "Dock not letting go of the bike"
        let github = hub([fix], released: ["merge91": Fact(.no, "the releases on GitHub")])
        let work = try #require(build([repo()], hub: github, board: [board]).pieces.first)
        #expect(work.facts.merged.state == .yes && work.facts.confirmed.state != .yes)
        // It was finished in the last update, and somebody's testing it again.
        var before = work
        before.facts.confirmed = Fact(.yes, "your board", at: day(2, 9))
        let again = build([repo()], hub: github, board: [board], covered: [sent(before)])
        expectEqual(again.pieces.first?.facts.confirmed.state, .unknown)
        expectEqual(
            PlainSentence.text(work),
            "Dock not letting go of the bike - merged, still being tested.")
    }

    // The board and a milestone don't know which repository they're about, so the names go here.
    @Test func theNamesGoFromEveryText() throws {
        var pull = pr(91, "Tidy up web-shop")
        pull.milestone = WorkMilestone(name: "Move Web-Shop over")
        let work = repo(gitHub: "example/web-shop", path: "/work/shop_copy")
        pull.repo = "example/web-shop"
        let piece = try #require(build([work], hub: hub([pull])).pieces.first)
        #expect(piece.what == "Tidy up" && piece.milestone?.name == "Move over")
        var board = ticket(next: "clean shop_copy")
        board.title = "The web-shop and the web-shops"
        board.criteria = WorkProgress(done: 1, total: 2, left: ["web-shop"])
        board.changed = day(1, 12)
        let own = try #require(build([work], board: [board]).pieces.first)
        #expect(own.what == "The and the web-shops" && own.next == "clean")
        // Only a name was left, and that isn't "nothing left".
        #expect(own.criteria?.left == nil)
    }

    // Left out, it only comes back with something new.
    @Test func whatIsLeftOutWaitsForSomethingNew() throws {
        let old = commit("Hold the basket", patch: "p1", at: day(1, 12))
        let left = [sent(piece(of: old), told: false)]
        #expect(build([repo([old])], hub: hub([]), covered: left).pieces.isEmpty)
        let more = commit("Cover a second try", patch: "p2", at: day(0, 8))
        let back = build([repo([old, more])], hub: hub([]), covered: left).pieces
        #expect(back.map(\.news) == [[.newWork]] && back.first?.toldBefore == 0)
    }

    @Test func aLongDayIsCutAndTheRestIsListed() {
        let commits = (1...30).map { commit("Change \($0)", branch: "b\($0)") }
        let answer = build([repo(commits)])
        #expect(answer.pieces.count == PieceBuilder.most && answer.rest.count == 5)
    }

    @Test func theTicketsToAskFor() {
        var ended = Piece(keys: ["ticket:SHOP-1"], kind: .work, what: "Old")
        ended.facts.released = Fact(.yes)
        let open = Piece(keys: ["ticket:SHOP-2"], kind: .work, what: "Open")
        let builder = PieceBuilder(
            settings: settings(), since: ["area-1": day(1, 9)],
            repos: [repo([commit("Hold it", branch: "shop-7-basket")])], hub: nil, board: nil,
            covered: [sent(ended), sent(open)])
        expectEqual(builder.tickets(), ["SHOP-7", "SHOP-2"])
    }
}
