import BifrostFoundation
import Foundation
import Testing

@testable import BifrostReviews

// The list of the review window (docs/behaviour/review-window.md, "The list"), from the rows that
// the Reviews panel makes of the same answer.
@Suite("review queue")
struct PRQueueTests {
    private typealias R = Rows

    private func queue(
        _ answer: PollAnswer, _ state: ReviewsState = Rows.turnedOn()
    ) -> PRQueue {
        PRQueue.make(
            toReview: R.toReview(answer, state), mine: R.mine(answer, state), reviewed: [],
            closed: [], answer: answer, state: state)
    }

    private func line(_ row: PRQueueRow) -> String { row.reason.line(now: R.now, zone: .gmt) }

    @Test func aRequestIsForReviewWithItsAge() throws {
        let pr = try R.pull("o/r#1")
        let row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.group == .forReview && !row.isYours && row.author == "user-a")
        #expect(line(row) == "Review requested \u{00b7} 1h ago")
        // The step says that already.
        #expect(row.step == .review && row.said.isEmpty)
    }

    @Test func aRequestAfterYourReviewIsAReReview() throws {
        let yours = ViewerOpinion(
            state: .changesRequested, commit: R.base, submittedAt: R.at(-600))
        let pr = try R.pull("o/r#1", viewerReviews: [yours])
        let row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.reason.text == "Re-review requested" && row.step == .reReview)
    }

    @Test func aRequestSaysWhatIsBrokenFirst() throws {
        let pr = try R.pull("o/r#1", direct: false, ci: .failing)
        let row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.group == .forReview && row.step == .review)
        #expect(row.said.map(\.text) == ["Checks failed", "For team-a"])
        #expect(row.said.map(\.isBad) == [true, false])
    }

    // The conflict comes first, as nothing else helps before it's gone, and the tooltip has the
    // rest.
    @Test func yourOwnSaysWhatStandsInItsWay() throws {
        let change = try R.review("r1", by: R.person("user-b"), .changesRequested)
        let pr = try R.pull(
            "o/r#2", author: R.viewer, direct: false, ci: .failing, decisions: [change],
            mergeable: .conflicting)
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .needsAttention && row.isYours && row.mark == .failed)
        #expect(row.reason.text == "Conflicts with main")
        #expect(row.others.map(\.text) == ["Changes requested", "Checks failed"])
        #expect(row.step == .resolve)
        #expect(row.said.map(\.isBad) == [true, true, false])
    }

    @Test func aResolvedMergeTakesThePlaceOfTheConflict() throws {
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, mergeable: .conflicting)
        let head = try #require(CommitID(pr.headSHA))
        var state = R.turnedOn()
        var prState = PRState()
        prState.conflict = ConflictMark(
            head: head, base: head, at: R.now, outcome: .resolved(""),
            kept: KeptMerge(commit: try R.commit("f")))
        state.prs[pr.key] = prState
        let row = try #require(queue(R.answer(mine: [pr]), state).rows.first)
        #expect(row.group == .needsAttention)
        #expect(row.reason.text == "Conflicts resolved, not pushed" && row.step == .push)
    }

    @Test func aCommentNeedsYouUntilYouveLookedOrAnswered() throws {
        let theirs = try R.comment("c1", by: R.person("user-b"), at: R.at(-50))
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, comments: [theirs])
        var state = R.turnedOn()
        let row = try #require(queue(R.answer(mine: [pr]), state).rows.first)
        #expect(line(row) == "user-b commented \u{00b7} 50m ago" && row.isNew)
        #expect(row.step == .reply && row.reason.isNew)
        state.noteOpened(try R.key("o/r#2"), now: R.at(-10))
        #expect(queue(R.answer(mine: [pr]), state).rows.first?.group == .waiting)
        // An open conversation asks for an answer, however often you've looked at it.
        let thread = try R.thread("t1", by: R.person("user-b"), at: R.at(-50))
        let open = try R.pull("o/r#2", author: R.viewer, direct: false, threads: [thread])
        let asking = try #require(queue(R.answer(mine: [open]), state).rows.first)
        #expect(asking.group == .needsAttention && !asking.isNew)
    }

    @Test func aDraftOfYoursWaits() throws {
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, draft: true)
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .waiting && row.reason.text == "Draft" && row.isDraft)
        #expect(row.step == nil)
        // With more to say about it, it still knows.
        let thread = try R.thread("t1", by: R.person("user-b"), at: R.at(-50))
        let asked = try R.pull(
            "o/r#2", author: R.viewer, direct: false, threads: [thread], draft: true)
        let asking = try #require(queue(R.answer(mine: [asked])).rows.first)
        #expect(asking.group == .needsAttention && asking.isDraft)
    }

    // Once you've asked them again, it's their move.
    @Test func askingAgainAnswersTheRequestedChanges() throws {
        let change = try R.review("r1", by: R.person("user-b"), .changesRequested)
        var pr = try R.pull("o/r#2", author: R.viewer, direct: false, decisions: [change])
        #expect(queue(R.answer(mine: [pr])).rows.first?.group == .needsAttention)
        pr.requestedUsers = ["User-B"]
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .waiting && row.reason.text == "Waiting for User-B")
    }

    // The poll has the newest comments of a long conversation, so it knows who spoke last.
    @Test func aLongConversationNamesWhoSpokeLast() throws {
        var thread = try R.thread("t1", by: R.person("user-b"), at: R.at(-50))
        thread.commentsCut = true
        thread.lacksFirst = true
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, threads: [thread])
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .needsAttention && row.reason.text == "user-b commented")
    }

    // Only what GitHub lets you merge now is ready, and the row says who has approved it, or who
    // hasn't answered yet where no approval is needed.
    @Test func readyToMergeIsWhatGitHubLetsYouMerge() throws {
        let approval = try R.review("r1", by: R.person("user-b"), .approved)
        var pr = try R.pull("o/r#2", author: R.viewer, direct: false, decisions: [approval])
        pr.mergeStatus = .clean
        pr.mergeSettings = MergeSettings(allowed: [.squash], viewerDefault: .squash)
        func row(_ pr: PullRequest) throws -> PRQueueRow {
            try #require(queue(R.answer(mine: [pr])).rows.first)
        }
        let ready = try row(pr)
        #expect(ready.group == .readyToMerge && ready.step == .merge)
        #expect(ready.reason.text == "Approved by user-b")
        pr.mergeStatus = .blocked
        #expect(try row(pr).group == .waiting)
        pr.mergeStatus = .clean
        pr.isDraft = true
        #expect(try row(pr).group == .waiting)
        pr.isDraft = false
        pr.decisions = []
        pr.requestedUsers = ["user-c"]
        #expect(try row(pr).group == .readyToMerge)
        #expect(try row(pr).reason.text == "Waiting for user-c")
        pr.requestedUsers = []
        #expect(try row(pr).said.isEmpty)
        // Something somebody said comes before a merge.
        pr.threads = [try R.thread("t1", by: R.person("user-b"), at: R.at(-50))]
        #expect(try row(pr).group == .needsAttention)
    }

    // An approved one that's behind waits for nobody but you. While anything else is still waited
    // for it stays in Waiting.
    @Test func behindNeedsYouOnlyOnceNothingElseIsWaitedFor() throws {
        let approval = try R.review("r1", by: R.person("user-b"), .approved)
        func row(
            decision: ReviewDecision? = .approved, ci: CIState? = .passed,
            reviewers: [String] = [], draft: Bool = false, _ status: MergeStatus = .behind
        ) throws -> PRQueueRow {
            let pr = try R.pull(
                "o/r#2", author: R.viewer, direct: false, decision: decision, ci: ci,
                reviewers: reviewers, decisions: decision == .approved ? [approval] : [],
                draft: draft, mergeStatus: status)
            return try #require(queue(R.answer(mine: [pr])).rows.first)
        }
        let behind = try row()
        #expect(behind.group == .needsAttention && behind.step == .update)
        #expect(behind.said.map(\.text) == ["Behind main", "Approved by user-b"])
        #expect(try row(decision: nil).group == .needsAttention)
        #expect(try row(ci: .running).reason.text == "Checks running")
        #expect(try row(decision: .reviewRequired).reason.text == "Waiting for review")
        #expect(try row(decision: nil, reviewers: ["user-c"]).reason.text == "Waiting for user-c")
        #expect(try row(draft: true).group == .waiting)
        // GitHub hasn't said yet whether it conflicts.
        #expect(try row(.unknown).reason.text == "Waiting for GitHub")
        #expect(try row(.unknown).group == .waiting)
        let blocked = try row(.blocked)
        #expect(blocked.group == .waiting && blocked.reason.text == "Blocked on GitHub")
    }

    // By name first, then the team's, then what others have approved, the longest wait first.
    @Test func forReviewStartsWithWhatAsksYouByName() throws {
        let made = queue(
            R.answer(toReview: [
                try R.pull("o/r#1", direct: false, requestedAt: R.at(-900)),
                try R.pull("o/r#2", requestedAt: R.at(-20)),
                try R.pull("o/r#3", requestedAt: R.at(-300)),
                try R.pull("o/r#4", requestedAt: R.at(-999), decision: .approved, approvals: 1),
                try R.pull("o/r#5", direct: false, requestedAt: R.at(-60)),
            ]))
        #expect(made.groups[0].rows.map(\.id.number) == [3, 2, 1, 5, 4])
        let approved = try #require(made.groups[0].rows.last)
        #expect(approved.step == .review && approved.said.map(\.text) == ["Approved by others"])
    }

    // An approval somebody else gives changes the pull request, and that alone isn't news.
    @Test func anApprovalByOthersIsNotNew() throws {
        let pr = try R.pull(
            "o/r#1", requestedAt: R.at(-300), updatedAt: R.at(-5), decision: .approved,
            approvals: 1)
        var state = R.turnedOn()
        state.noteOpened(pr.key, now: R.at(-60))
        #expect(queue(R.answer(toReview: [pr]), state).rows.first?.isNew == false)
    }

    // The longest wait first where it's your move, and the newest first elsewhere. A row nobody
    // knows the time of never takes the top.
    @Test(arguments: PRGroup.allCases) func eachGroupHasItsOrder(_ group: PRGroup) throws {
        let rows = try [(1, -50.0), (2, nil), (3, -500), (4, -5)].map { number, minutes in
            PRQueueRow(
                id: try R.key("o/r#\(number)"), group: group, title: "A",
                reason: PRReason("Why", at: minutes.map { R.at($0) }))
        }
        let isYourMove = [.forReview, .needsAttention, .readyToMerge].contains(group)
        #expect(
            PRQueue(rows).rows.map(\.id.number) == (isYourMove ? [3, 1, 4, 2] : [4, 1, 3, 2]))
    }

    // The one that's open stays, or it would go the moment you've looked at it.
    @Test func theListCanShowOneRepositoryOrOnlyWhatsNew() throws {
        func row(_ text: String, isNew: Bool = false) throws -> PRQueueRow {
            PRQueueRow(
                id: try R.key(text), group: .waiting, title: "A", reason: PRReason("Why"),
                isNew: isNew)
        }
        let queue = PRQueue([
            try row("o/b#1", isNew: true), try row("o/b#2"), try row("p/a#3"), try row("o/a#4"),
        ])
        #expect(queue.repos.map(\.title) == ["o/a", "p/a", "b"])
        #expect(queue.repos.map(\.count) == [1, 1, 2])
        let b = try R.key("o/b#1").repo
        #expect(queue.only(repo: b, isNew: false).rows.map(\.id.number) == [1, 2])
        #expect(queue.only(repo: nil, isNew: true).rows.map(\.id.number) == [1])
        let open = queue.only(repo: b, isNew: true, keeping: try R.key("o/b#2"))
        #expect(open.rows.map(\.id.number) == [1, 2])
    }

    @Test func anAgeIsAsShortAsItCanBe() {
        let ages = [0, -40, -180, -4320, -60 * 24 * 30].map {
            ShortTime.age(R.at($0), now: R.at(0), zone: .gmt)
        }
        #expect(ages.prefix(4) == ["now", "40m", "3h", "3d"])
        #expect(ages[4].contains(" ") && !ages[4].contains("ago"))
    }

    // GitHub lists one of yours as a request too when a team of yours is asked.
    @Test func yourOwnIsNeverARequestToYou() throws {
        let team = try R.pull("o/r#2", author: R.viewer, direct: false)
        let own = try R.pull(
            "o/r#2", author: R.viewer, direct: false, mergeable: .conflicting)
        let row = try #require(queue(R.answer(toReview: [team], mine: [own])).rows.first)
        #expect(row.isYours && row.reason.text == "Conflicts with main")
    }

    @Test func passedChecksAreNotUnknown() throws {
        let passed = try R.pull("o/r#1", ci: .passed)
        #expect(queue(R.answer(toReview: [passed])).rows.first?.mark == .passed)
        let none = try R.pull("o/r#1", ci: nil)
        #expect(queue(R.answer(toReview: [none])).rows.first?.mark == nil)
    }

    @Test func aDismissedReviewSaysSo() throws {
        var state = R.turnedOn()
        state.reviewed[try R.key("o/r#1")] = ReviewedMark(
            title: "A", author: "user-a", verdict: .comment, reviewedAt: R.at(-60),
            updatedAt: R.at(-60), isDismissed: true)
        let made = PRQueue.make(
            toReview: [], mine: [],
            reviewed: ReviewRows.reviewed(state, ReviewsConfig(), excluding: [], now: R.now),
            closed: [], answer: nil, state: state)
        let row = try #require(made.rows.first)
        #expect(line(row) == "Your dismissed review \u{00b7} 1h ago" && row.group == .reviewed)
    }

    // The same pull request in two lists of the answer is one row.
    @Test func eachIsThereOnce() throws {
        let pr = try R.pull("o/r#1")
        let rows = R.toReview(R.answer(toReview: [pr]), R.turnedOn())
        let made = PRQueue.make(
            toReview: rows, mine: [], reviewed: rows, closed: rows, answer: nil,
            state: R.turnedOn())
        #expect(made.rows.count == 1)
    }

    @Test func aPartOfTheListCountsAtLeast() throws {
        let pr = try R.pull("o/r#1")
        func count(_ queue: PRQueue) -> String { queue.count(queue.groups[0]) }
        #expect(count(queue(R.answer(toReview: [pr]))) == "1")
        #expect(count(queue(R.answer(toReview: [pr], cut: true))) == "1+")
        let failed = queue(R.answer(toReview: [pr], errors: ["no"]))
        #expect(count(failed) == "1+" && failed.count(failed.groups[6]) == "0")
    }

    // MARK: - The queue by itself

    private func row(_ number: Int, _ group: PRGroup, _ title: String = "A") throws -> PRQueueRow {
        PRQueueRow(
            id: try R.key("o/r#\(number)"), group: group, title: title, author: "user-a",
            reason: PRReason("Why"))
    }

    @Test func heldRowsKeepTheirPlace() throws {
        let shown = PRQueue([try row(1, .needsAttention), try row(2, .waiting)])
        let now = PRQueue([
            try row(3, .needsAttention), try row(1, .reviewed, "B"), try row(2, .needsAttention),
        ])
        let held = now.holding(shown)
        #expect(held.groups[1].rows.map(\.id.number) == [1])
        #expect(held.groups[3].rows.map(\.id.number) == [2])
        // The words are the new ones, and the counts are the ones of now all the same.
        #expect(held.groups[1].rows[0].title == "B")
        #expect(held.groups.map(\.count) == [0, 2, 0, 0, 1, 0, 0])
        // One that's gone keeps its place until you've moved on.
        let fewer = PRQueue([try row(2, .waiting)])
        #expect(fewer.holding(shown).rows.map(\.id.number) == [1, 2])
        #expect(fewer.holding(shown).groups[1].count == 0 && fewer.holding(PRQueue()) == fewer)
    }

    @Test func aSearchNeedsEveryWord() throws {
        let queue = PRQueue([
            try row(12, .waiting, "Faster start"), try row(7, .reviewed, "Fix the start"),
        ])
        #expect(queue.matching("start fix").rows.map(\.id.number) == [7])
        #expect(queue.matching("USER-A #12").rows.map(\.id.number) == [12])
        #expect(queue.matching("  ") == queue)
        #expect(queue.matching("why 7").rows.map(\.id.number) == [7])
        #expect(queue.matching("nothing").rows.isEmpty)
    }

    @Test func theAgeIsShort() {
        let ages: [(minutes: Double, text: String)] = [
            (0.5, "just now"), (-0.5, "just now"), (40, "40m ago"), (180, "3h ago"),
            (3 * 1440, "3d ago"), (10 * 1440, "31 October"), (400 * 1440, "6 October 2025"),
        ]
        for age in ages {
            #expect(ShortTime.text(R.at(-age.minutes), now: R.now, zone: .gmt) == age.text)
        }
    }

    // MARK: - What's kept

    @Test func theOpenedTimesAreKeptAndCapped() throws {
        var state = ReviewsState()
        #expect(state.stored.object?["opened"] == nil)
        for number in 1...(ReviewsState.maxOpened + 1) {
            state.noteOpened(try R.key("o/r#\(number)"), now: R.at(Double(number)))
        }
        #expect(state.opened.count == ReviewsState.maxOpened)
        #expect(try state.opened[R.key("o/r#1")] == nil)
        var dropped = DroppedFields()
        #expect(ReviewsState(stored: state.stored, dropped: &dropped).opened == state.opened)
    }

    // MARK: - What an approval needs

    @Test func onlyAWholeComparisonCanStandForThePR() throws {
        let (head, tip) = (try R.commit("a"), try R.commit("b"))
        func shown(
            _ scope: ReviewScope, _ target: TargetChange, bases: [CommitID]
        ) -> ComparisonShown? {
            ComparisonShown(
                Comparison(
                    scope: scope,
                    bases: FullBases(
                        head: head, tip: tip,
                        base: ReviewedBase(branch: "main", mergeBases: bases)),
                    files: [], says: .all, target: target))
        }
        #expect(shown(.all, .unknown, bases: [tip])?.bases.head == head)
        #expect(shown(.sinceReview, .same, bases: [tip]) != nil)
        #expect(shown(.sinceReview, .rewritten, bases: [tip]) == nil)
        #expect(shown(.all, .same, bases: [tip, head]) == nil)
        #expect(shown(.all, .same, bases: []) == nil)
    }
}
