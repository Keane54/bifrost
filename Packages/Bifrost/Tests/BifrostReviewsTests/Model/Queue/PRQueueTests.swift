import BifrostFoundation
import BifrostTestSupport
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
            PRQueueFacts(
                toReview: R.toReview(answer, state), mine: R.mine(answer, state), reviewed: [],
                closed: [], answer: answer, state: state))
    }

    private func line(_ row: PRQueueRow) -> String { row.reason.line(now: R.now, zone: .gmt) }

    @Test func aRequestIsForReviewWithItsAge() throws {
        let pr = try R.pull("o/r#1")
        let row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.group == .forReview && !row.isYours && row.author == "user-a")
        expectEqual(line(row), "Review requested \u{00b7} 1h ago")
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

    // A review that waits for your answer isn't being worked on, and says what the panel says.
    @Test func aReviewThatWaitsForYouSaysSo() throws {
        let pr = try R.pull("o/r#1")
        var state = R.turnedOn()
        var round = ActiveRound(
            phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
        state.prs[pr.key, default: PRState()].round = round
        let working = try #require(queue(R.answer(toReview: [pr]), state).rows.first)
        #expect(working.isWorking && working.said.isEmpty)
        round.askedAt = R.at(-1)
        state.prs[pr.key]?.round = round
        let asks = try #require(queue(R.answer(toReview: [pr]), state).rows.first)
        #expect(asks.group == .forReview && asks.step == .review && !asks.isWorking)
        expectEqual(asks.said.map(\.text), ["Question"])
    }

    @Test func aRequestSaysWhatIsBrokenFirst() throws {
        let pr = try R.pull("o/r#1", direct: false, ci: .failing)
        let row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.group == .forReview && row.step == .review)
        expectEqual(row.said.map(\.text), ["Checks failed", "For team-a"])
        expectEqual(row.said.map(\.isBad), [true, false])
    }

    // The list has room for one reason and no step beside it. What brings the pull request back to
    // you is the one, and a failed check only when there's nothing of that, as its author has it.
    @Test func whatBringsItBackToYouIsTheOneReason() throws {
        func lead(asks: Bool, again: Bool, commits: Bool) throws -> String? {
            let yours = ViewerOpinion(
                state: .changesRequested, commit: R.base, submittedAt: R.at(-600))
            let pr = try R.pull("o/r#1", ci: .failing, viewerReviews: again ? [yours] : [])
            var state = R.turnedOn()
            var prState = PRState()
            if commits {
                prState.recommendation = RecommendationMark(
                    value: .requestChanges, why: "A", headSHA: try R.commit("e"), reviewID: nil,
                    at: R.at(-30))
            }
            if asks {
                var round = ActiveRound(
                    phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
                round.askedAt = R.at(-1)
                prState.round = round
            }
            state.prs[pr.key] = prState
            let row = try #require(queue(R.answer(toReview: [pr]), state).rows.first)
            #expect(row.group == .forReview && row.said.contains { $0.isBad })
            return row.lead.map { $0.short ?? $0.text }
        }
        try expectEqual(lead(asks: true, again: true, commits: true), "Question")
        try expectEqual(lead(asks: false, again: true, commits: true), "Re-review requested")
        try expectEqual(lead(asks: false, again: false, commits: true), "New commits")
        try expectEqual(lead(asks: false, again: false, commits: false), "Checks failed")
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
        expectEqual(row.reason.text, "Conflicts with main")
        expectEqual(row.others.map(\.text), ["Changes requested", "Checks failed"])
        #expect(row.step == .resolve && row.lead?.text == "Conflicts with main")
        expectEqual(row.said.map(\.isBad), [true, true, false])
    }

    // Each kind has its own words, and only a change is a fix.
    @Test func whatTheAgentHasReadySaysWhatItIs() throws {
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false)
        var state = R.turnedOn()
        func reasons(_ asks: [Ask]) throws -> [String] {
            for (index, ask) in asks.enumerated() {
                state.prs[pr.key, default: PRState()].questions[try R.node("T\(index)")] =
                    Question(text: "A", ask: ask, place: "a", at: R.now, seenUntil: R.now)
            }
            let row = try #require(queue(R.answer(mine: [pr]), state).rows.first)
            #expect(row.group == .needsAttention && row.step == .view)
            return ([row.reason] + row.others).map(\.text)
        }
        let edit = Ask.ticket(
            TicketEdit(key: "A-1", field: .title, change: "say more", reply: "Done."))
        try expectEqual(reasons([.reply("No.")]).first, "Reply ready")
        try expectEqual(reasons([edit]).first, "Ticket edit ready")
        let choice = Choice(label: "One", suggested: true)
        let change = HeldChange(
            owner: try R.node("T0"), commit: try R.commit("d"), base: try R.commit("c"),
            message: "fix: a", paths: ["a"], stat: DiffStat(files: 1, added: 1, removed: 0))
        let all: [Ask] = [
            .change(change), .reply("No."), .reply("No."), edit, .choices([choice, choice]),
        ]
        try expectEqual(
            reasons(all).prefix(4),
            [
                "Fix ready", "2 replies ready", "Ticket edit ready", "1 question",
            ])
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
        expectEqual(row.group, .needsAttention)
        #expect(row.reason.text == "Conflicts resolved" && row.step == .push)
    }

    @Test func aCommentNeedsYouUntilYouveLookedOrAnswered() throws {
        let theirs = try R.comment("c1", by: R.person("user-b"), at: R.at(-50))
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, comments: [theirs])
        var state = R.turnedOn()
        let row = try #require(queue(R.answer(mine: [pr]), state).rows.first)
        #expect(line(row) == "user-b commented \u{00b7} 50m ago" && row.isNew)
        #expect(row.step == .reply && row.reason.isNew)
        state.noteOpened(try R.key("o/r#2"), now: R.at(-10))
        expectEqual(queue(R.answer(mine: [pr]), state).rows.first?.group, .waiting)
        // An open conversation asks for an answer, however often you've looked at it.
        let thread = try R.thread("t1", by: R.person("user-b"), at: R.at(-50))
        let open = try R.pull("o/r#2", author: R.viewer, direct: false, threads: [thread])
        let asking = try #require(queue(R.answer(mine: [open]), state).rows.first)
        #expect(asking.group == .needsAttention && !asking.isNew)
    }

    // Somebody can ask in the text of a review as well.
    @Test func theTextOfAReviewNeedsYouAsACommentDoes() throws {
        var state = R.turnedOn()
        func group(_ state: ReviewsState, _ review: ReviewState, _ body: String) throws -> PRGroup?
        {
            let theirs = try R.review(
                "r1", by: R.person("user-b"), review, at: R.at(-50), body: body)
            let pr = try R.pull("o/r#2", author: R.viewer, direct: false, reviews: [theirs])
            return queue(R.answer(mine: [pr]), state).rows.first?.group
        }
        try expectEqual(group(state, .commented, "Why not the other one?"), .needsAttention)
        // Its comments on lines are conversations, and an approval asks for nothing.
        try expectEqual(group(state, .commented, " "), .waiting)
        try expectEqual(group(state, .approved, "Nice."), .waiting)
        state.noteOpened(try R.key("o/r#2"), now: R.at(-10))
        try expectEqual(group(state, .commented, "Why not the other one?"), .waiting)
    }

    @Test func aBotNeverAnswersForYou() throws {
        let thread = try R.thread(
            "t1", by: R.person("user-b"), at: R.at(-50),
            replies: [try R.comment("c2", by: R.copilot, at: R.at(-40))])
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, threads: [thread])
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .needsAttention && row.reason.text == "user-b commented")
    }

    @Test func aDraftOfYoursWaits() throws {
        let pr = try R.pull("o/r#2", author: R.viewer, direct: false, draft: true)
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .drafts && row.isDraft && row.isYours)
        #expect(row.step == nil)
        // With more to say about it, it still knows.
        let thread = try R.thread("t1", by: R.person("user-b"), at: R.at(-50))
        let asked = try R.pull(
            "o/r#2", author: R.viewer, direct: false, threads: [thread], draft: true)
        let asking = try #require(queue(R.answer(mine: [asked])).rows.first)
        #expect(asking.group == .needsAttention && asking.said.map(\.text).contains("Draft"))
    }

    // Somebody else's waits for its author, whatever there is to say about it, until it's ready.
    @Test func aDraftYoureAskedToReviewIsWithTheDrafts() throws {
        let pr = try R.pull("o/r#1", ci: .failing, draft: true)
        var state = R.turnedOn()
        var row = try #require(queue(R.answer(toReview: [pr])).rows.first)
        #expect(row.group == .drafts && row.isDraft && row.step == nil && !row.isNew)
        expectEqual(row.said.map(\.text), ["Not ready for review yet"])
        let asked = try #require(row.others.first)
        expectEqual(asked.line(now: R.now, zone: .gmt), "Review requested \u{00b7} 1h ago")
        #expect(PRQueue([row]).first == nil)
        // One you've put off stays where you put it.
        state.pauses[pr.key] = R.at(60)
        expectEqual(queue(R.answer(toReview: [pr]), state).rows.first?.group, .snoozed)
        let ready = try R.pull("o/r#1")
        row = try #require(queue(R.answer(toReview: [ready])).rows.first)
        #expect(row.group == .forReview && row.isNew)
    }

    // Once you've asked them again, it's their move.
    @Test func askingAgainAnswersTheRequestedChanges() throws {
        let change = try R.review("r1", by: R.person("user-b"), .changesRequested)
        var pr = try R.pull("o/r#2", author: R.viewer, direct: false, decisions: [change])
        expectEqual(queue(R.answer(mine: [pr])).rows.first?.group, .needsAttention)
        (pr.requestedUsers, pr.requestedTeams) = (["User-B"], [])
        let row = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(row.group == .waiting && row.reason.text == "Waiting for User-B")
        #expect(row.wait == .review && row.waitsFor == "User-B")
        pr.requestedUsers.append("user-c")
        pr.requestedTeams = ["team-a"]
        expectEqual(queue(R.answer(mine: [pr])).rows.first?.waitsFor, "User-B and 2 more")
    }

    // The Reviews panel and this list can both be on the screen, so they agree on whose move it is:
    // each says that changes are requested exactly when somebody still waits for them.
    @Test func bothListsAgreeOnWhoWantsChanges() throws {
        let (b, c) = (R.person("user-b"), R.person("user-c"))
        let changes = try R.review("r1", by: b, .changesRequested, at: R.at(-150))
        let cases: [(String, [PRReview], [String], Bool)] = [
            ("nobody asked again", [changes], [], true),
            ("asked again", [changes], ["User-B"], false),
            ("somebody else asked", [changes], ["user-c"], true),
            (
                "one of two asked again",
                [changes, try R.review("r2", by: c, .changesRequested)], ["user-b"], true
            ),
            ("approved since", [changes, try R.review("r3", by: b, .approved)], [], false),
            ("dismissed since", [changes, try R.review("r4", by: b, .dismissed)], [], false),
            ("yours", [try R.review("r5", by: R.person("Viewer-A"), .changesRequested)], [], false),
        ]
        for (name, decisions, asked, wants) in cases {
            let pr = try R.pull(
                "o/r#2", author: R.viewer, direct: false, reviewers: asked, decisions: decisions)
            let answer = R.answer(mine: [pr])
            let panel = try #require(R.mine(answer, R.turnedOn()).first)
            expectEqual(panel.mineState?.status == .changesRequested, wants, "the panel: \(name)")
            if !asked.isEmpty, !wants {
                #expect(!panel.reviewers.contains { $0.tone == .red }, "the panel: \(name)")
            }
            let row = try #require(queue(answer).rows.first)
            let says = ([row.reason] + row.others).contains { $0.text == "Changes requested" }
            expectEqual(says, wants, "the list: \(name)")
        }
    }

    // You asked for changes, and there's something new to look at since.
    @Test(arguments: [CommitsSince.none, .count(2), .unknown])
    func requestedChangesComeBackWithNewCommits(_ since: CommitsSince) throws {
        var state = R.turnedOn()
        var changes: ChangesWanted?
        func row(_ verdict: ReviewVerdict) throws -> PRQueueRow {
            var mark = ReviewedMark(
                title: "A", author: "user-a", verdict: verdict, reviewedAt: R.at(-60),
                updatedAt: R.at(-10), since: since)
            mark.changes = changes
            state.reviewed[try R.key("o/r#1")] = mark
            let made = PRQueue.make(
                PRQueueFacts(
                    toReview: [], mine: [],
                    reviewed: ReviewRows.reviewed(
                        state, ReviewsConfig(), excluding: [], now: R.now),
                    closed: [], answer: nil, state: state))
            return try #require(made.rows.first)
        }
        let asked = try row(.requestChanges)
        #expect(asked.since == R.at(-60) && asked.actions == [.clear])
        if since == .none {
            #expect(asked.group == .waiting && asked.wait == .changes && !asked.isNew)
        } else {
            #expect(asked.group == .forReview && asked.step == .reReview && asked.isNew)
            #expect(asked.said.map(\.short) == ["New commits"] && asked.wait == nil)
            state.noteOpened(asked.id, now: R.at(-5))
            try expectEqual(row(.requestChanges).isNew, false)
        }
        changes = ChangesWanted(by: "user-b", at: R.at(-5))
        #expect(try row(.requestChanges).group == .waiting)
        #expect(try row(.approve).group == .reviewed && row(.comment).group == .reviewed)
    }

    // Somebody else wants changes in the newest commit. Once you've reviewed it that's the author's
    // move, until they push or ask you again. Before that you're still asked for the first time.
    @Test func changesSomebodyElseWantsAreTheAuthorsMove() throws {
        let yours = ViewerOpinion(
            state: .changesRequested, commit: R.base, submittedAt: R.at(-600))
        func row(
            _ who: Author = R.person("user-b"), on commit: String = R.head, before: Bool = true,
            askedAt: Double = -90, asked: [String] = [], draft: Bool = false,
            isReviewing: Bool = false
        ) throws -> PRQueueRow {
            var changes = try R.review("r1", by: who, .changesRequested, at: R.at(-60))
            changes.commit = commit
            var pr = try R.pull(
                "o/r#1", requestedAt: R.at(askedAt), viewerReviews: before ? [yours] : [],
                decisions: [changes], draft: draft)
            pr.requestedUsers += asked
            var state = R.turnedOn()
            if isReviewing {
                state.prs[pr.key, default: PRState()].round = ActiveRound(
                    phase: .running, startedAt: R.at(-5), at: R.at(-6), kind: .review)
            }
            return try #require(queue(R.answer(toReview: [pr]), state).rows.first)
        }
        let waiting = try row()
        #expect(waiting.group == .waiting && waiting.wait == .changes)
        expectEqual(waiting.reason.text, "Changes requested by user-b")
        // A review you start there all the same shows.
        let reviewing = try row(isReviewing: true)
        #expect(reviewing.group == .waiting && reviewing.isWorking && !waiting.isWorking)
        // It comes back with a push, when you're asked again, and when they have to look again.
        #expect(try row(on: R.base).group == .forReview)
        #expect(try row(askedAt: -30).group == .forReview)
        #expect(try row(asked: ["User-B"]).group == .forReview)
        #expect(try row(R.copilot).group == .forReview)
        #expect(try row(draft: true).group == .drafts)
        let first = try row(before: false)
        #expect(first.group == .forReview && first.step == .review)
        #expect(first.others.map(\.text).contains(waiting.reason.text))
    }

    // The window reads one of these ahead again when any of it changes.
    @Test func aRowKnowsWhenItChangedOnGitHub() throws {
        let pr = try R.pull("o/r#1")
        func stamp(_ change: (inout PullRequest) -> Void = { _ in }) throws -> PRQueueRow.Stamp {
            var new = pr
            change(&new)
            return try #require(queue(R.answer(mine: [new])).rows.first?.stamp)
        }
        let before = try stamp()
        #expect(before.updatedAt == pr.updatedAt && before.head == pr.headSHA)
        #expect(try stamp { $0.title = "Another title" } == before)
        #expect(try stamp { $0.updatedAt += 1 } != before)
        #expect(try stamp { $0.headSHA = "f" } != before)
        #expect(try stamp { $0.ci = .running } != stamp { $0.ci = .failing })
        #expect(try stamp { $0.mergeable = .conflicting } != stamp { $0.mergeable = .mergeable })
    }

    // The number is of all of the checks, so it's only there when they all are.
    @Test func runningChecksAreCountedWhenTheyAreAllThere() throws {
        func waitsFor(_ outcomes: [CheckOutcome], cut: Bool = false) throws -> String? {
            var pr = try R.pull("o/r#2", author: R.viewer, direct: false, ci: .running)
            pr.checks = HeadChecks(
                rollup: .running,
                checks: outcomes.map { HeadCheck(name: "a", outcome: $0, source: .status) },
                cut: cut, onHead: true)
            let row = try #require(queue(R.answer(mine: [pr])).rows.first)
            expectEqual(row.wait, .checks)
            return row.waitsFor
        }
        try expectEqual(waitsFor([.running, .passed, .running]), "2 of 3 running")
        #expect(try waitsFor([.running, .passed], cut: true) == nil)
        #expect(try waitsFor([]) == nil)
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
        expectEqual(ready.reason.text, "Approved by user-b")
        pr.mergeStatus = .blocked
        try expectEqual(row(pr).group, .waiting)
        pr.mergeStatus = .clean
        pr.isDraft = true
        try expectEqual(row(pr).group, .drafts)
        pr.isDraft = false
        pr.decisions = []
        pr.requestedUsers = ["user-c"]
        try expectEqual(row(pr).group, .readyToMerge)
        try expectEqual(row(pr).reason.text, "Waiting for user-c")
        pr.requestedUsers = []
        try expectEqual(row(pr).reason.text, "Waiting for team-a")
        pr.requestedTeams = []
        #expect(try row(pr).said.isEmpty)
        // An older conversation that the poll didn't read can still be open.
        pr.hasMoreThreads = true
        try expectEqual(row(pr).said.map(\.text), ["More conversations"])
        // Something somebody said comes before a merge.
        pr.threads = [try R.thread("t1", by: R.person("user-b"), at: R.at(-50))]
        try expectEqual(row(pr).group, .needsAttention)
    }

    // GitHub's word decides for one from a fork, as the agent never works on it. Without write
    // access to the repository somebody else merges it.
    @Test func aForkIsReadyWhenYouCanMergeIt() throws {
        let approval = try R.review("r1", by: R.person("user-b"), .approved)
        var pr = try R.pull(
            "o/r#2", author: R.viewer, direct: false, decisions: [approval], fork: true,
            mergeStatus: .clean,
            mergeSettings: MergeSettings(allowed: [.squash], viewerDefault: .squash))
        pr.canWrite = true
        let ready = try #require(queue(R.answer(mine: [pr])).rows.first)
        #expect(ready.group == .readyToMerge && ready.reason.text == "Approved by user-b")
        pr.canWrite = false
        expectEqual(queue(R.answer(mine: [pr])).rows.first?.group, .waiting)
    }

    // An approved one that's behind waits for nobody but you. While anything else is still waited
    // for it stays in Waiting.
    @Test func behindNeedsYouOnlyOnceNothingElseIsWaitedFor() throws {
        let approval = try R.review("r1", by: R.person("user-b"), .approved)
        func row(
            decision: ReviewDecision? = .approved, ci: CIState? = .passed,
            reviewers: [String] = [], teams: [String] = [], draft: Bool = false,
            _ status: MergeStatus = .behind
        ) throws -> PRQueueRow {
            var pr = try R.pull(
                "o/r#2", author: R.viewer, direct: false, decision: decision, ci: ci,
                reviewers: reviewers, decisions: decision == .approved ? [approval] : [],
                draft: draft, mergeStatus: status)
            pr.requestedTeams = teams
            return try #require(queue(R.answer(mine: [pr])).rows.first)
        }
        let behind = try row()
        #expect(behind.group == .needsAttention && behind.step == .update)
        expectEqual(behind.said.map(\.text), ["Behind main", "Approved by user-b"])
        try expectEqual(row(decision: nil).group, .needsAttention)
        try expectEqual(row(ci: .running).reason.text, "Checks running")
        try expectEqual(row(decision: .reviewRequired).reason.text, "Awaiting review")
        try expectEqual(row(decision: nil, reviewers: ["user-c"]).reason.text, "Waiting for user-c")
        try expectEqual(row(decision: nil, teams: ["team-a"]).reason.text, "Waiting for team-a")
        try expectEqual(row(draft: true).group, .drafts)
        try expectEqual(row(ci: .running, draft: true).group, .drafts)
        try expectEqual(row(ci: .failing, draft: true).group, .needsAttention)
        // GitHub hasn't said yet whether it conflicts.
        try expectEqual(row(.unknown).reason.text, "Checking for conflicts")
        #expect(try row(.unknown).wait == .conflicts && row(.blocked).wait == .blocked)
        try expectEqual(row(.unknown).group, .waiting)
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
        expectEqual(made.groups[0].rows.map(\.id.number), [3, 2, 1, 5, 4])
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
        expectEqual(queue(R.answer(toReview: [pr]), state).rows.first?.isNew, false)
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
        expectEqual(
            PRQueue(rows).rows.map(\.id.number), (isYourMove ? [3, 1, 4, 2] : [4, 1, 3, 2]))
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
        expectEqual(queue.repos.map(\.title), ["o/a", "p/a", "b"])
        expectEqual(queue.repos.map(\.count), [1, 1, 2])
        let b = try R.key("o/b#1").repo
        expectEqual(queue.only(repo: b, isNew: false).rows.map(\.id.number), [1, 2])
        expectEqual(queue.only(repo: nil, isNew: true).rows.map(\.id.number), [1])
        let open = queue.only(repo: b, isNew: true, keeping: try R.key("o/b#2"))
        expectEqual(open.rows.map(\.id.number), [1, 2])
    }

    @Test func anAgeIsAsShortAsItCanBe() {
        let ages = [0, -40, -180, -4320, -60 * 24 * 30].map {
            ShortTime.age(R.at($0), now: R.at(0), zone: .gmt)
        }
        expectEqual(ages.prefix(4), ["now", "40m", "3h", "3d"])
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
        expectEqual(queue(R.answer(toReview: [passed])).rows.first?.mark, .passed)
        let none = try R.pull("o/r#1", ci: nil)
        #expect(queue(R.answer(toReview: [none])).rows.first?.mark == nil)
    }

    @Test func aDismissedReviewSaysSo() throws {
        var state = R.turnedOn()
        state.reviewed[try R.key("o/r#1")] = ReviewedMark(
            title: "A", author: "user-a", verdict: .comment, reviewedAt: R.at(-60),
            updatedAt: R.at(-60), isDismissed: true)
        let made = PRQueue.make(
            PRQueueFacts(
                toReview: [], mine: [],
                reviewed: ReviewRows.reviewed(state, ReviewsConfig(), excluding: [], now: R.now),
                closed: [], answer: nil, state: state))
        let row = try #require(made.rows.first)
        #expect(line(row) == "Your dismissed review \u{00b7} 1h ago" && row.group == .reviewed)
    }

    // Only what merged is under Merged, and both start folded with the whole count.
    @Test func mergedAndClosedAreApart() throws {
        var state = R.turnedOn()
        for (number, closure) in [(1, PRClosure.merged), (2, .closed), (3, .merged)] {
            state.reviewed[try R.key("o/r#\(number)")] = ReviewedMark(
                title: "A", author: "user-a", verdict: .approve, reviewedAt: R.at(-60),
                updatedAt: R.at(-50), closure: closure, closedAt: R.at(-10 * Double(number)))
        }
        var made = PRQueue.make(
            PRQueueFacts(
                toReview: [], mine: [], reviewed: [],
                closed: ReviewRows.closed(state, ReviewsConfig(), excluding: [], now: R.now),
                answer: nil, state: state))
        made.isPart = true
        let shown = made.groups.filter { !$0.rows.isEmpty }
        expectEqual(shown.map(\.id), [.merged, .closed])
        expectEqual(shown.map { $0.rows.map(\.id.number) }, [[1, 3], [2]])
        #expect(shown.allSatisfy { $0.id.startsFolded } && shown.map(made.count) == ["2", "1"])
    }

    // The same pull request in two lists of the answer is one row.
    @Test func eachIsThereOnce() throws {
        let pr = try R.pull("o/r#1")
        let rows = R.toReview(R.answer(toReview: [pr]), R.turnedOn())
        let made = PRQueue.make(
            PRQueueFacts(
                toReview: rows, mine: [], reviewed: rows, closed: rows, answer: nil,
                state: R.turnedOn()))
        expectEqual(made.rows.count, 1)
    }

    @Test func aPartOfTheListCountsAtLeast() throws {
        let pr = try R.pull("o/r#1")
        func count(_ queue: PRQueue) -> String { queue.count(queue.groups[0]) }
        expectEqual(count(queue(R.answer(toReview: [pr]))), "1")
        expectEqual(count(queue(R.answer(toReview: [pr], cut: true))), "1+")
        let failed = queue(R.answer(toReview: [pr], errors: ["no"]))
        #expect(count(failed) == "1+" && failed.count(failed.groups[7]) == "0")
    }

    // MARK: - The queue by itself

    // Each kind is together and in its place, whatever the times are.
    @Test func whatWaitsIsInSmallGroups() throws {
        let kinds: [PRWait] = [.blocked, .review, .checks, .changes, .review, .conflicts]
        let rows = try kinds.enumerated().map { number, wait in
            var row = try row(number + 1, .waiting)
            (row.wait, row.reason) = (wait, PRReason("Why", at: R.at(Double(number))))
            return row
        }
        let queue = PRQueue(rows, isPart: true)
        expectEqual(queue.rows.map(\.id.number), [5, 2, 4, 3, 6, 1])
        #expect(queue.count(.review) == "2+" && PRQueue(rows).count(.changes) == "1")
        expectEqual(PRQueue().count(.review), "0")
        // A held row stays under its heading, and the count is the one of now.
        var moved = rows
        moved[1].wait = .blocked
        let held = PRQueue(moved).holding(PRQueue(rows))
        expectEqual(held.rows.map(\.wait), PRQueue(rows).rows.map(\.wait))
        #expect(held.count(.review) == "1" && held.count(.blocked) == "2")
        expectEqual(queue.matching("awaiting review").rows.count, 2)
    }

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
        expectEqual(held.groups[1].rows.map(\.id.number), [1])
        expectEqual(held.groups[3].rows.map(\.id.number), [2])
        // The words are the new ones, and the counts are the ones of now all the same.
        expectEqual(held.groups[1].rows[0].title, "B")
        expectEqual(held.groups.map(\.count), [0, 2, 0, 0, 0, 1, 0, 0, 0])
        // One that's gone keeps its place until you've moved on.
        let fewer = PRQueue([try row(2, .waiting)])
        expectEqual(fewer.holding(shown).rows.map(\.id.number), [1, 2])
        #expect(fewer.holding(shown).groups[1].count == 0 && fewer.holding(PRQueue()) == fewer)
    }

    @Test func aSearchNeedsEveryWord() throws {
        let queue = PRQueue([
            try row(12, .waiting, "Faster start"), try row(7, .reviewed, "Fix the start"),
        ])
        expectEqual(queue.matching("start fix").rows.map(\.id.number), [7])
        expectEqual(queue.matching("USER-A #12").rows.map(\.id.number), [12])
        expectEqual(queue.matching("  "), queue)
        expectEqual(queue.matching("why 7").rows.map(\.id.number), [7])
        #expect(queue.matching("nothing").rows.isEmpty)
    }

    @Test func theAgeIsShort() {
        let ages: [(minutes: Double, text: String)] = [
            (0.5, "just now"), (-0.5, "just now"), (40, "40m ago"), (180, "3h ago"),
            (3 * 1440, "3d ago"), (10 * 1440, "31 October"), (400 * 1440, "6 October 2025"),
        ]
        for age in ages {
            expectEqual(ShortTime.text(R.at(-age.minutes), now: R.now, zone: .gmt), age.text)
        }
    }

    // MARK: - What's kept

    @Test func theOpenedTimesAreKeptAndCapped() throws {
        var state = ReviewsState()
        #expect(state.stored.object?["opened"] == nil)
        for number in 1...(ReviewsState.maxOpened + 1) {
            state.noteOpened(try R.key("o/r#\(number)"), now: R.at(Double(number)))
        }
        expectEqual(state.opened.count, ReviewsState.maxOpened)
        #expect(try state.opened[R.key("o/r#1")] == nil)
        var dropped = DroppedFields()
        expectEqual(ReviewsState(stored: state.stored, dropped: &dropped).opened, state.opened)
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
        expectEqual(shown(.all, .unknown, bases: [tip])?.bases.head, head)
        #expect(shown(.sinceReview, .same, bases: [tip]) != nil)
        #expect(shown(.sinceReview, .rewritten, bases: [tip]) == nil)
        #expect(shown(.all, .same, bases: [tip, head]) == nil)
        #expect(shown(.all, .same, bases: []) == nil)
    }
}
