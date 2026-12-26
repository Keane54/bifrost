import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The rules of the My PRs tab (docs/behaviour/reviews.md, "The rows"): the open items, the review
// status, the reviewers and their colours, the Claude state and the order.

private typealias R = Rows

private let member = R.person("user-e")

// The one My PRs row of the PR.
private func row(
    _ pr: PullRequest, _ state: ReviewsState = R.turnedOn(),
    _ config: ReviewsConfig = ReviewsConfig()
) throws -> ReviewRow {
    try #require(R.mine(R.answer(mine: [pr]), state, config).first)
}

// The open items of the PR, with no turn-on marks unless the test gives them.
private func items(
    _ pr: PullRequest, _ state: PRState = PRState(), since: Date? = nil,
    baseline: Set<NodeID> = []
) -> OpenItems {
    OpenItems(
        threads: pr.threads, reviews: pr.reviews, comments: pr.comments, viewer: R.viewer,
        state: state, baseline: baseline, since: since)
}

private func ids(_ list: [OpenItems.Item]) -> [String] {
    list.map(\.id.text)
}

@Suite("the My PRs rows", .testTimeLimit)
struct MyPRRulesTests {
    // Checks that began before the PR got its target are named after what the checks' mark says,
    // and go to the question before a merge.
    @Test func theChecksMarkNamesChecksOfAnOlderTarget() throws {
        let checks = HeadChecks(
            rollup: .passed,
            checks: [HeadCheck(name: "lint", outcome: .passed, source: .status, began: R.at(-9))],
            onHead: true, testMerge: .none, targetChanged: R.at(-5))
        let pr = try R.pull("owner-a/repo-a#1", ci: .passed, base: "main", checks: checks)
        let row = try #require(R.mine(R.answer(mine: [pr]), ReviewsState()).first)
        let note =
            "The only check started before the target changed to main. It may not have tested "
            + "these changes against it."
        #expect(row.checksNote == note && row.tag?.tip == "The checks passed. " + note)
    }

    @Test func copilotCanShowCommentsButNeverApproved() throws {
        let first = try R.review("PRR_c1", by: R.copilot, .commented, at: R.at(-300))
        let later = try R.review("PRR_c2", by: R.copilot, .commented, at: R.at(-100))
        let copilotApproval = try R.review("PRR_c3", by: R.copilot, .approved, at: R.at(-50))
        let thread = try R.thread("PRRT_1", by: R.copilot, review: "PRR_c1")
        let open = try R.pull(
            "owner-a/repo-a#1", reviews: [first, later], decisions: [copilotApproval],
            threads: [thread])
        try expectEqual(row(open).mineState?.status, .comments)

        // Once the thread of the first Copilot review is resolved, the approval of Copilot does
        // not make the PR approved, and a thread of a later Copilot review does not give
        // Comments: it waits for Address Copilot comments.
        let laterThread = try R.thread("PRRT_2", by: R.copilot, review: "PRR_c2")
        let resolved = try R.pull(
            "owner-a/repo-a#1", reviews: [first, later], decisions: [copilotApproval],
            threads: [R.thread("PRRT_1", by: R.copilot, resolved: true, review: "PRR_c1"),
                laterThread])
        let shown = try row(resolved)
        expectEqual(shown.mineState?.status, .pending)
        expectEqual(shown.notes, ["Copilot: 1 more"])
        expectEqual(shown.reviewers, [Reviewer(name: "Copilot", tone: .dim)])
    }

    // The PR Workspace says who the ones for Address comments are from.
    @Test func theRowKnowsWhoWaits() throws {
        let other = R.person("user-f")
        let pr = try R.pull(
            "owner-a/repo-a#1",
            comments: [
                R.comment("IC_1", by: member, at: R.at(-30), body: "Why?"),
                R.comment("IC_2", by: other, at: R.at(-9), body: "Here too."),
                R.comment("IC_3", by: member, at: R.at(-4), body: "And this."),
            ])
        let shown = try row(pr)
        #expect(shown.waiting == 3 && shown.waitingFrom == ["user-e", "user-f"])
        expectEqual(shown.waitingAt, R.at(-4))
        #expect(try row(R.pull("owner-a/repo-a#1")).waitingFrom.isEmpty)
    }

    // You answered these yourself, in a comment of your own on the whole pull request. What
    // Bifrost posted for you isn't an answer to all that was said before it.
    @Test func whatYouveAnsweredYourselfDoesntWait() throws {
        let you = R.person(R.viewer)
        let pr = try R.pull(
            "owner-a/repo-a#1",
            reviews: [try R.review("PRR_1", by: member, .commented, at: R.at(-25), body: "Hm?")],
            threads: [try R.thread("PRRT_1", by: member, at: R.at(-30))],
            comments: [
                R.comment("IC_1", by: member, at: R.at(-20), body: "Why?"),
                R.comment("IC_2", by: you, at: R.at(-10), body: "To keep the order."),
                R.comment("IC_3", by: member, at: R.at(-4), body: "And this."),
            ])
        var state = R.turnedOn()
        // The conversation and the last comment stay.
        let shown = try row(pr, state)
        #expect(shown.waiting == 2 && shown.waitingAt == R.at(-4))
        state.posted = [
            PostedComment(id: try R.node("IC_2"), pr: pr.key, body: "", at: R.at(-10))
        ]
        try expectEqual(row(pr, state).waiting, 4)
    }

    @Test func changesRequestedWinsAndOnlyThreadsGiveComments() throws {
        let thread = try R.thread("PRRT_1", by: member)
        let changes = try R.review("PRR_1", by: member, .changesRequested, at: R.at(-100))
        let approval = try R.review("PRR_2", by: member, .approved, at: R.at(-50))
        let status = { (pr: PullRequest) in try row(pr).mineState?.status }

        try expectEqual(
            status(R.pull("owner-a/repo-a#1", decisions: [changes], threads: [thread])),
            .changesRequested)
        // The latest decision of a reviewer counts.
        try expectEqual(
            status(R.pull("owner-a/repo-a#1", decisions: [changes, approval])),
            .approved)
        try expectEqual(
            status(R.pull("owner-a/repo-a#1", decisions: [approval], threads: [thread])),
            .comments)
        // A review body or a top-level comment stays work, but only a thread gives Comments, so
        // a "Thanks" does not hide an approval.
        let body = try R.review("PRR_3", by: member, .commented, at: R.at(-40), body: "Nice.")
        try expectEqual(
            status(
                R.pull(
                    "owner-a/repo-a#1", reviews: [body], decisions: [approval],
                    comments: [R.comment("IC_1", by: member, body: "Thanks!")])), .approved)
        // The user's own decision and a bot's decision are not reviewer decisions.
        let own = try R.review("PRR_4", by: R.person("Viewer-A"), .changesRequested)
        let bot = try R.review(
            "PRR_5", by: Author(login: "ci-bot", isBot: true, association: .none),
            .changesRequested)
        try expectEqual(status(R.pull("owner-a/repo-a#1", decisions: [own, bot])), .pending)
        try expectEqual(status(R.pull("owner-a/repo-a#1")), .pending)
    }

    @Test func aDraftPRWithNoReviewsIsInDraftAndAnyOtherStatusStays() throws {
        let status = { (pr: PullRequest) in try row(pr).mineState?.status }
        try expectEqual(status(R.pull("owner-a/repo-a#1", draft: true)), .drafted)
        try expectEqual(status(R.pull("owner-a/repo-a#1")), .pending)

        // A draft with a change request, an approval or an open thread keeps that status.
        let changes = try R.review("PRR_1", by: member, .changesRequested, at: R.at(-100))
        let approval = try R.review("PRR_2", by: member, .approved, at: R.at(-50))
        try expectEqual(
            status(R.pull("owner-a/repo-a#1", decisions: [changes], draft: true)),
            .changesRequested)
        try expectEqual(
            status(R.pull("owner-a/repo-a#1", decisions: [approval], draft: true)),
            .approved)
        let thread = try R.thread("PRRT_1", by: member)
        try expectEqual(
            status(R.pull("owner-a/repo-a#1", threads: [thread], draft: true)),
            .comments)
    }

    // The poll reads the newest reviews. When there are more, the oldest Copilot review it has can
    // be a later one, so its threads wait for Address Copilot comments.
    @Test func aCutReviewListNamesNoFirstCopilotReview() throws {
        let review = try R.review("PRR_c", by: R.copilot, .commented)
        let thread = try R.thread("PRRT_c", by: R.copilot, review: "PRR_c")
        func open(_ state: PRState, cut: Bool) -> OpenItems {
            OpenItems(
                threads: [thread], reviews: [review], comments: [], viewer: R.viewer,
                state: state, baseline: [], since: nil, reviewsCut: cut)
        }
        expectEqual(ids(open(PRState(), cut: false).work), ["PRRT_c"])
        expectEqual(ids(open(PRState(), cut: true).laterCopilot), ["PRRT_c"])
        var saved = PRState()
        saved.firstCopilotReview = review.id
        expectEqual(ids(open(saved, cut: true).work), ["PRRT_c"])
    }

    @Test func onlyTrustedThreadsAndCommentsAreOpenItems() throws {
        let outsider = R.person("user-x", .contributor)
        let bot = Author(login: "ci-bot", isBot: true, association: .member)
        let pr = try R.pull(
            "owner-a/repo-a#1",
            reviews: [
                R.review("PRR_1", by: member, .changesRequested, body: "Split this."),
                R.review("PRR_2", by: member, .approved, body: "Good."),
                R.review("PRR_3", by: member, .commented, body: "  \n "),
                R.review("PRR_4", by: outsider, .commented, body: "Change it."),
            ],
            threads: [
                R.thread("PRRT_1", by: member),
                R.thread("PRRT_2", by: outsider),
                R.thread("PRRT_3", by: bot),
                R.thread("PRRT_4", by: R.person("viewer-a")),
                R.thread("PRRT_5", by: member, resolved: true),
            ],
            comments: [R.comment("IC_1", by: member), R.comment("IC_2", by: outsider)])
        let open = items(pr)
        expectEqual(ids(open.work), ["PRRT_1", "PRR_1", "IC_1"])
        expectEqual(open.work.map(\.kind), [.thread, .reviewBody, .comment])
        #expect(open.older.isEmpty && open.laterCopilot.isEmpty)
    }

    @Test func itemsFromBeforeTheTurnOnWaitAsOlder() throws {
        let pr = try R.pull(
            "owner-a/repo-a#1",
            threads: [
                R.thread("PRRT_1", by: member, at: R.at(-200)),
                R.thread("PRRT_2", by: member, at: R.at(-10)),
                R.thread("PRRT_3", by: member, at: R.at(-10)),
            ])
        let since = R.at(-100)
        let open = items(pr, since: since, baseline: [try R.node("PRRT_3")])
        #expect(ids(open.older) == ["PRRT_1", "PRRT_3"] && ids(open.work) == ["PRRT_2"])
        // Address comments makes them work.
        var handle = PRState()
        handle.handleOlder = true
        expectEqual(ids(items(pr, handle, since: since).work), ["PRRT_1", "PRRT_2", "PRRT_3"])
    }

    @Test func aHandledItemIsOpenAgainOnlyAfterANewerTrustedComment() throws {
        var state = PRState()
        state.handled[try R.node("PRRT_1")] = Handled(at: R.at(-50), lastReplyAt: R.at(-60))
        state.handled[try R.node("PRRT_2")] = Handled(at: R.at(-50), lastReplyAt: R.at(-60))
        state.handled[try R.node("PRRT_3")] = Handled(at: R.at(-50), lastReplyAt: nil)
        let pr = try R.pull(
            "owner-a/repo-a#1",
            threads: [
                R.thread("PRRT_1", by: member, at: R.at(-90)),
                R.thread(
                    "PRRT_2", by: member, at: R.at(-90),
                    replies: [R.comment("PRRC_2", by: member, at: R.at(-30))]),
                R.thread(
                    "PRRT_3", by: member, at: R.at(-90),
                    replies: [R.comment("PRRC_3", by: member, at: R.at(-30))]),
            ])
        let open = items(pr, state)
        #expect(ids(open.work) == ["PRRT_2"] && open.older.isEmpty)
        // A handled thread that is still open does not give Comments.
        var both = R.turnedOn()
        both.prs[pr.key] = state
        let quiet = try R.pull(
            "owner-a/repo-a#1", threads: [R.thread("PRRT_1", by: member, at: R.at(-90))])
        try expectEqual(row(quiet, both).mineState?.status, .pending)
    }

    @Test func questionsHeldItemsAndTheOutboxKeepTheirLists() throws {
        let thread = { (id: String) in try R.thread(id, by: member, at: R.at(-90)) }
        var state = PRState()
        state.questions[try R.node("PRRT_1")] = Question(
            text: "Which name?", place: "src/a.swift line 4", at: R.at(-40),
            seenUntil: R.at(-40))
        state.questions[try R.node("PRRT_2")] = Question(
            text: "Which name?", place: "src/a.swift line 4", at: R.at(-40), answer: "Use b.",
            seenUntil: R.at(-40))
        state.held = [try R.node("PRRT_3")]
        state.outbox = Outbox(
            headSHA: try R.commit("a"), mergeBase: try R.commit("b"), startedAt: R.at(-20),
            seen: [:],
            posts: [
                OutboxPost(id: "1", state: .todo, write: .resolve(item: try R.node("PRRT_4")))
            ])
        let pr = try R.pull(
            "owner-a/repo-a#1",
            threads: [thread("PRRT_1"), thread("PRRT_2"), thread("PRRT_3"), thread("PRRT_4")])
        let open = items(pr, state)
        #expect(ids(open.questions) == ["PRRT_1"] && ids(open.work) == ["PRRT_2"])
        #expect(ids(open.older) == ["PRRT_3"] && ids(open.posting) == ["PRRT_4"])

        // A trusted comment after the read of the failed round opens a held item again.
        state.checkedAt = R.at(-50)
        let reopened = try R.pull(
            "owner-a/repo-a#1",
            threads: [
                R.thread(
                    "PRRT_3", by: member, at: R.at(-90),
                    replies: [R.comment("PRRC_3", by: member, at: R.at(-30))])
            ])
        expectEqual(ids(items(reopened, state).work), ["PRRT_3"])
        // An item in the outbox still gives Comments.
        var both = R.turnedOn()
        both.prs[pr.key] = state
        let posting = try R.pull("owner-a/repo-a#1", threads: [thread("PRRT_4")])
        try expectEqual(row(posting, both).mineState?.status, .comments)
    }

    @Test func handleCopilotCommentsMakesTheLaterCopilotThreadsWork() throws {
        var state = PRState()
        state.handleCopilot = true
        let pr = try R.pull(
            "owner-a/repo-a#1",
            reviews: [
                R.review("PRR_c1", by: R.copilot, .commented, at: R.at(-300)),
                R.review("PRR_c2", by: R.copilot, .commented, at: R.at(-100)),
            ],
            threads: [R.thread("PRRT_2", by: R.copilot, review: "PRR_c2")])
        expectEqual(ids(items(pr, state).work), ["PRRT_2"])
        // The first Copilot review that Bifrost saved wins over an earlier one that shows later.
        var saved = PRState()
        saved.firstCopilotReview = try R.node("PRR_c2")
        expectEqual(ids(items(pr, saved).work), ["PRRT_2"])
        expectEqual(ids(items(pr).laterCopilot), ["PRRT_2"])
    }

    @Test func theReviewerColours() throws {
        let pr = try R.pull(
            "owner-a/repo-a#1", reviewers: ["user-r"],
            reviews: [
                R.review("PRR_1", by: R.person("user-a"), .approved, at: R.at(-100)),
                // A later comment does not change an approval.
                R.review("PRR_2", by: R.person("user-a"), .commented, at: R.at(-50)),
                R.review("PRR_3", by: R.person("user-c"), .commented),
                R.review("PRR_4", by: R.person("user-d"), .changesRequested),
                R.review("PRR_5", by: R.person("user-g"), .commented, at: R.at(-100)),
                R.review("PRR_6", by: R.copilot, .commented),
                R.review("PRR_7", by: R.person("viewer-a"), .commented),
            ],
            decisions: [
                // A dismissed latest opinion is grey, even after a comment.
                R.review("PRR_8", by: R.person("user-g"), .dismissed, at: R.at(-90)),
                // A reviewer with only a decision shows too.
                R.review("PRR_9", by: R.person("user-h"), .approved),
            ])
        try expectEqual(
            row(pr).reviewers,
            [
                Reviewer(name: "user-r", tone: .dim), Reviewer(name: "user-a", tone: .green),
                Reviewer(name: "user-c", tone: .amber), Reviewer(name: "user-d", tone: .red),
                Reviewer(name: "user-g", tone: .dim), Reviewer(name: "Copilot", tone: .dim),
                Reviewer(name: "user-h", tone: .green),
            ])
    }

    @Test func theClaudeStateTakesTheFirstRuleThatHolds() throws {
        let key = try R.key("owner-a/repo-a#1")
        let pr = try R.pull(key.text)
        let claude = { (state: ReviewsState, pr: PullRequest) in
            try row(pr, state).mineState?.claude
        }
        var state = R.turnedOn()
        try expectEqual(claude(state, pr), .waiting)
        try expectEqual(claude(state, R.pull(key.text, fork: true)), .fork)
        state.prs[key, default: PRState()].lastError = "The push failed."
        try expectEqual(claude(state, R.pull(key.text, fork: true)), .error("The push failed."))
        state.prs[key]?.waiting = WaitsForYou(reason: "Your change is still here.")
        try expectEqual(claude(state, pr), .waitsForYou("Your change is still here."))
        try expectEqual(row(pr, state).unsavedFiles, 0)
        state.prs[key]?.waiting?.files = ["a.txt", "b.txt"]
        try expectEqual(row(pr, state).unsavedFiles, 2)
        state.prs[key]?.waiting?.files = (0..<50).map { "f\($0).txt" }
        try expectEqual(row(pr, state).unsavedFiles, 50)
        state.prs[key]?.waiting?.files = ["a.txt", "b.txt"]
        for id in ["PRRT_1", "PRRT_2"] {
            let item = try R.node(id)
            state.prs[key]?.questions[item] = Question(
                text: "Which?", place: "src/a.swift line 1", at: R.at(-5), seenUntil: R.at(-5))
        }
        // The last error still shows, in the tip of the row's proposals.
        try expectEqual(
            claude(state, pr),
            .proposals(proposals: 0, questions: 2, reason: "The push failed."))
        #expect(try !row(pr, state).copyWaits)
        state.prs[key]?.lastError = nil
        #expect(try row(pr, state).copyWaits)
        try expectEqual(
            claude(state, pr),
            .proposals(proposals: 0, questions: 2, reason: "Your change is still here."))
        state.queue = [QueueEntry(pr: key, kind: .request, at: R.at(-1))]
        try expectEqual(claude(state, pr), .queued)
        state.prs[key]?.round = ActiveRound(
            phase: .running, startedAt: R.at(-1), at: R.at(-1), kind: .request,
            items: [try R.node("PRRT_3"): R.at(-9), try R.node("PRRT_4"): R.at(-9)])
        try expectEqual(claude(state, pr), .fixing(2))
    }

    // The writes of a stopped round that wait for Try again (a kept outbox) show on the row, so
    // its menu can drop them. A round that runs or posts keeps its outbox, and the row shows none.
    @Test func aKeptOutboxShowsAsUnsentUpdates() throws {
        let key = try R.key("owner-a/repo-a#1")
        let pr = try R.pull(key.text)
        let head = try #require(CommitID(R.head))
        var state = R.turnedOn()
        try expectEqual(row(pr, state).unsentUpdates, false)
        state.prs[key, default: PRState()].outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: R.at(-10), seen: [:],
            posts: [
                OutboxPost(id: "rerequest", state: .todo, write: .rerequest(logins: nil))
            ])
        state.prs[key]?.lastError = "GitHub stopped after 0 of 1 updates."
        try expectEqual(row(pr, state).unsentUpdates, true)
        state.prs[key]?.round = ActiveRound(
            phase: .posting, startedAt: R.at(-1), at: R.at(-1), kind: .request)
        try expectEqual(row(pr, state).unsentUpdates, false)
        // The outbox of an own request counts only while it waits for the user: with no reason
        // its writes run now, or go on by themselves after a quit.
        state.prs[key]?.round = nil
        state.prs[key]?.outbox?.own = true
        state.prs[key]?.lastError = nil
        try expectEqual(row(pr, state).unsentUpdates, false)
        state.prs[key]?.waiting = WaitsForYou(reason: "Bifrost couldn't push your change.")
        try expectEqual(row(pr, state).unsentUpdates, true)
    }

    // A queued request round waits for the clone of its repository while the clone runs, then
    // for the trust of the user while the clone needs it. Another repository changes nothing.
    @Test func aQueuedRoundWaitsForTheCloneAndTheTrustOfItsRepository() throws {
        let key = try R.key("owner-a/repo-a#1")
        let pr = try R.pull(key.text)
        let repo = key.repo
        let other = try #require(RepoName("owner-a/repo-b"))
        var state = R.turnedOn()
        state.queue = [QueueEntry(pr: key, kind: .request, at: R.at(-1))]
        let claude = { (clones: CloneStates) in
            R.mine(R.answer(mine: [pr]), state, clones: clones).first?.mineState?.claude
        }
        expectEqual(claude(CloneStates(cloning: [repo])), .cloning)
        expectEqual(claude(CloneStates(cloning: [repo], needsTrust: [repo])), .cloning)
        expectEqual(claude(CloneStates(needsTrust: [repo])), .trustNeeded)
        expectEqual(claude(CloneStates(cloning: [other], needsTrust: [other])), .queued)
        let row = try #require(
            R.mine(R.answer(mine: [pr]), state, clones: CloneStates(needsTrust: [repo])).first)
        expectEqual(row.status, RowText.claude(.trustNeeded))
        // With no queued round, the clone states change nothing.
        state.queue = []
        expectEqual(claude(CloneStates(cloning: [repo], needsTrust: [repo])), .waiting)
    }

    @Test func needsYouComesFirstThenTheStatusGroupsThenTheLastUpdate() throws {
        let keys = try (1...6).map { try R.key("owner-a/repo-a#\($0)") }
        let approval = try R.review("PRR_a", by: member, .approved)
        let changes = try R.review("PRR_c", by: member, .changesRequested)
        var state = R.turnedOn()
        let item = try R.node("PRRT_q")
        state.prs[keys[5], default: PRState()].questions[item] = Question(
            text: "Which?", place: "src/a.swift line 1", at: R.at(-5), seenUntil: R.at(-5))
        let answer = R.answer(mine: [
            try R.pull(keys[0].text, updatedAt: R.at(-50), decisions: [approval]),
            try R.pull(keys[1].text, updatedAt: R.at(-40)),
            try R.pull(
                keys[2].text, updatedAt: R.at(-30), threads: [R.thread("PRRT_1", by: member)]),
            try R.pull(keys[3].text, updatedAt: R.at(-20), decisions: [changes]),
            try R.pull(keys[4].text, updatedAt: R.at(-10)),
            try R.pull(keys[5].text, updatedAt: R.at(-90), decisions: [approval]),
        ])
        let order = [keys[5], keys[3], keys[2], keys[4], keys[1], keys[0]]
        expectEqual(R.mine(answer, state).map(\.id), order)
        // Work that waits for the user comes first too, with the last update first in the group.
        state.prs[keys[1], default: PRState()].waiting = WaitsForYou(
            reason: "Your change is still here.")
        let waits = [keys[1], keys[5], keys[3], keys[2], keys[4], keys[0]]
        expectEqual(R.mine(answer, state).map(\.id), waits)
    }

    // Only the consent of the user in this app lets new work go to an automatic round. With no
    // consent (nil), or after the take-over (false), the new work waits for Address comments too.
    @Test func theOlderCountHoldsTheWorkWhileAutomaticFixesAreOff() throws {
        var state = R.turnedOn()
        state.fixFrom = R.at(-100)
        state.autoFixConsent = true
        let pr = try R.pull(
            "owner-a/repo-a#1",
            threads: [
                R.thread("PRRT_1", by: member, at: R.at(-200)),
                R.thread("PRRT_2", by: member, at: R.at(-10)),
            ])
        try expectEqual(row(pr, state).notes, ["1 older comment"])
        var off = ReviewsConfig()
        off.autoFix = false
        try expectEqual(row(pr, state, off).notes, ["2 older comments"])
        state.autoFixConsent = false
        try expectEqual(row(pr, state).notes, ["2 older comments"])
        state.autoFixConsent = nil
        try expectEqual(row(pr, state).notes, ["2 older comments"])
    }

    // A cut list of My PRs, or an answer with errors, changes no row: the rows come from the PRs
    // of the answer, and only the stored marks make an item handled.
    @Test func aCutAnswerGivesTheSameMyPRsRows() throws {
        var state = R.turnedOn()
        state.fixFrom = R.at(-100)
        let answer = R.answer(mine: [
            try R.pull(
                "owner-a/repo-a#1",
                threads: [
                    R.thread("PRRT_1", by: member, at: R.at(-200)),
                    R.thread("PRRT_2", by: member, at: R.at(-10)),
                ]),
            try R.pull("owner-a/repo-a#2", decisions: [R.review("PRR_1", by: member, .approved)]),
        ])
        var cut = answer
        cut.mineCut = true
        var errors = answer
        errors.errors = ["Something went wrong."]
        let rows = R.mine(answer, state)
        expectEqual(rows.count, 2)
        #expect(R.mine(cut, state) == rows && R.mine(errors, state) == rows)
    }

    @Test func aPRWithACutListSaysSoOnItsStatus() throws {
        let cut = try row(R.pull("owner-a/repo-a#1", cutThreads: true))
        expectEqual(cut.review?.tip, "Bifrost read only the newest items of this PR.")
        #expect(try row(R.pull("owner-a/repo-a#1")).review?.tip == nil)
    }

    // A PR that GitHub says has conflicts shows Conflicts in amber, with the tip that names
    // Resolve conflicts, and it does not need the user. A PR that merges, or whose merge state
    // GitHub doesn't know, waits. A fork with conflicts stays a fork.
    @Test func aConflictingPRShowsHasConflicts() throws {
        let shown = try row(conflicting())
        expectEqual(shown.mineState?.claude, .conflicts(nil))
        expectEqual(
            shown.status,
            RowLabel(
                text: "Conflicts", tone: .amber,
                tip: "This branch has conflicts with its base branch. Choose Resolve conflicts to "
                    + "let Huginn resolve them."))
        expectEqual(shown.mineState?.claude.needsTheUser, false)
        for state in [Mergeable.mergeable, .unknown] {
            try expectEqual(claudeState(conflicting(state)), .waiting)
        }
        try expectEqual(claudeState(R.pull("owner-a/repo-a#1", base: R.base)), .waiting)
        try expectEqual(claudeState(conflicting(fork: true)), .fork)
    }

    // A failed conflict attempt on the head and the base of the PR shows its reason in red. An
    // attempt that runs, that pushed, or that failed with no reason (a mark that Bifrost could not
    // read in full) gives no reason.
    @Test func aFailedAttemptOnThisPairShowsItsReason() throws {
        let reason =
            "Huginn left conflict markers in a file, so Bifrost didn't push the merge. Choose "
            + "Resolve conflicts to try again."
        var state = R.turnedOn()
        state.prs[try key(), default: PRState()].conflict = try attempt(.failed(reason))
        let shown = try row(conflicting(), state)
        expectEqual(shown.mineState?.claude, .conflicts(reason))
        expectEqual(shown.status, RowLabel(text: "Conflicts", tone: .red, tip: reason))
        for outcome in [ConflictOutcome.working, .pushed(try R.commit("f")), .failed("")] {
            state.prs[try key()]?.conflict = try attempt(outcome)
            try expectEqual(claudeState(conflicting(), state), .conflicts(nil))
        }
    }

    // A failed attempt on an older head or an older base is not about the conflicts of now: the
    // row shows Conflicts in amber, so Resolve conflicts can try the new pair. A PR whose base
    // commit GitHub didn't give gets no reason either.
    @Test func anAttemptOnAnOlderHeadShowsNoReason() throws {
        var state = R.turnedOn()
        let failed = ConflictOutcome.failed("The agent couldn't resolve these conflicts.")
        state.prs[try key(), default: PRState()].conflict = try attempt(failed, head: "c")
        try expectEqual(claudeState(conflicting(), state), .conflicts(nil))
        state.prs[try key()]?.conflict = try attempt(failed, base: "c")
        try expectEqual(claudeState(conflicting(), state), .conflicts(nil))
        state.prs[try key()]?.conflict = try attempt(failed)
        let noBase = try R.pull("owner-a/repo-a#1", mergeable: .conflicting)
        try expectEqual(claudeState(noBase, state), .conflicts(nil))
    }

    // A running round shows the state of its kind, also on a PR with conflicts and a failed
    // attempt. A round of any kind of the user's side that waits in the queue shows Queued (or
    // Cloning and Requires trust), and a review entry does not.
    @Test func eachRoundKindShowsItsState() throws {
        let pr = try conflicting()
        var state = R.turnedOn()
        state.prs[try key(), default: PRState()].conflict = try attempt(.failed("It failed."))
        let item = try R.node("PRRT_1")
        let expected: [(PRSessionKind, ClaudeState)] = [
            (.request, .fixing(1)), (.conflict, .resolvingConflicts), (.ci, .fixingCI),
        ]
        for (kind, claude) in expected {
            state.prs[try key()]?.round = ActiveRound(
                phase: .running, startedAt: R.at(-1), at: R.at(-1), kind: kind,
                items: kind == .request ? [item: R.at(-9)] : [:])
            try expectEqual(claudeState(pr, state), claude, "\(kind)")
        }
        state.prs[try key()]?.round = nil
        for kind in [PRSessionKind.request, .conflict, .ci] {
            state.queue = [QueueEntry(pr: try key(), kind: kind, at: R.at(-1))]
            try expectEqual(claudeState(pr, state), .queued, "\(kind)")
            let repo = try key().repo
            let cloning = R.mine(R.answer(mine: [pr]), state, clones: CloneStates(cloning: [repo]))
            expectEqual(cloning.first?.mineState?.claude, .cloning, "\(kind)")
        }
        state.queue = [QueueEntry(pr: try key(), kind: .review, at: R.at(-1))]
        try expectEqual(claudeState(pr, state), .conflicts("It failed."))
    }

    // A CI question on the head counts as one question, alone or with the questions on comments.
    // Without the CI setting or its consent, the question hides. An answered question, or one on
    // an older head, never shows.
    @Test func aCIQuestionCountsAndHidesWithoutConsent() throws {
        let pr = try R.pull("owner-a/repo-a#1")
        var state = R.turnedOn()
        state.ciConsent = true
        var config = ReviewsConfig()
        config.fixCI = true
        let question = CIQuestion(
            text: "Is the test of the parser flaky?", head: try R.commit("a"), jobs: ["test"],
            at: R.at(-5), byClaude: true)
        state.prs[try key(), default: PRState()].ci = CIMark(
            chain: [try R.commit("a")], question: question)
        var shown = try row(pr, state, config)
        #expect(
            shown.mineState?.claude == .proposals(proposals: 0, questions: 1)
                && shown.questions == 1)
        #expect(shown.status.text == "1 question pending" && shown.status.tip == nil)
        state.prs[try key()]?.questions[try R.node("PRRT_1")] = Question(
            text: "Which name?", place: "src/a.swift line 4", at: R.at(-5), seenUntil: R.at(-5))
        shown = try row(pr, state, config)
        #expect(
            shown.mineState?.claude == .proposals(proposals: 0, questions: 2)
                && shown.questions == 2)

        config.fixCI = false
        shown = try row(pr, state, config)
        expectEqual(shown.mineState?.claude, .proposals(proposals: 0, questions: 1))
        expectEqual(shown.questions, 1)
        config.fixCI = true
        for consent in [nil, false] as [Bool?] {
            state.ciConsent = consent
            shown = try row(pr, state, config)
            expectEqual(shown.mineState?.claude, .proposals(proposals: 0, questions: 1))
            expectEqual(shown.questions, 1)
        }

        state.ciConsent = true
        state.prs[try key()]?.questions = [:]
        state.prs[try key()]?.ci?.question?.answer = "Run it again."
        shown = try row(pr, state, config)
        #expect(shown.mineState?.claude == .waiting && shown.questions == 0)
        state.prs[try key()]?.ci?.question?.answer = nil
        state.prs[try key()]?.ci?.question?.head = try R.commit("c")
        shown = try row(pr, state, config)
        #expect(shown.mineState?.claude == .waiting && shown.questions == 0)
    }

    // The question about failed CI counts as a question next to the proposals, never as a
    // proposal, so the row names both kinds. openCounts leaves it to the row.
    @Test func aCIQuestionCountsAsAQuestion() throws {
        let pr = try R.pull("owner-a/repo-a#1")
        var state = R.turnedOn()
        state.ciConsent = true
        var config = ReviewsConfig()
        config.fixCI = true
        state.prs[try key(), default: PRState()].ci = CIMark(
            chain: [try R.commit("a")],
            question: CIQuestion(
                text: "Is the runner down?", head: try R.commit("a"), jobs: ["test"],
                at: R.at(-5), byClaude: true))
        state.prs[try key()]?.questions[try R.node("PRRT_1")] = asked(.reply("It's needed."))
        var shown = try row(pr, state, config)
        expectEqual(shown.mineState?.claude, .proposals(proposals: 1, questions: 1))
        #expect(shown.questions == 2 && shown.status.text == "1 proposal and 1 question pending")
        state.prs[try key()]?.questions[try R.node("PRRT_2")] = asked(.question(.offLimits))
        shown = try row(pr, state, config)
        expectEqual(shown.mineState?.claude, .proposals(proposals: 1, questions: 2))
        #expect(shown.questions == 3 && shown.status.text == "1 proposal and 2 questions pending")
        let counts = ProposalRules.openCounts(try #require(state.prs[try key()]))
        #expect(counts.proposals == 1 && counts.questions == 1)
    }

    // A held CI fix that nobody needs any more isn't work for the user: the row doesn't count it,
    // offers Merge again and says "1 unused fix" quietly, and the panel still opens to read it. A
    // current one counts as a proposal, with no note. A comment's out-of-date proposal counts.
    @Test func anUnusedFixIsAQuietNote() throws {
        let change = HeldChange(
            owner: CIHold.item, commit: try R.commit("f"), base: try R.commit("a"),
            message: "fix: use the new limit", paths: ["src/limit.ts"],
            stat: DiffStat(files: 1, added: 1, removed: 1))
        var state = R.turnedOn()
        state.prs[try key(), default: PRState()].questions[CIHold.item] = CIHold.unused(
            change, summary: "The test expects 20.", at: R.at(-5))
        let shown = try row(ready(), state)
        guard case .readyToMerge? = shown.mineState?.claude else {
            Issue.record("The row doesn't offer Merge.")
            return
        }
        #expect(shown.notes == ["1 unused fix"] && shown.questions == 0)
        #expect(shown.unusedFixes == 1 && shown.opensProposals)
        state.prs[try key()]?.questions[CIHold.item]?.outOfDate = false
        let current = try row(ready(), state)
        expectEqual(current.mineState?.claude, .proposals(proposals: 1, questions: 0))
        #expect(current.notes.isEmpty && current.unusedFixes == 0 && current.opensProposals)
        state.prs[try key()]?.questions = [:]
        #expect(try !row(ready(), state).opensProposals)
    }

    // Only an unanswered ask counts: every proposal kind as a proposal, also when it's gone out
    // of date and waits for Redo, and a plain question as a question. Once the user sends one
    // back, with notes, a pick or an answer, it waits on the round and drops off the row.
    @Test func answeredProposalsDontCount() throws {
        let pr = try R.pull("owner-a/repo-a#1")
        var state = R.turnedOn()
        var questions: [NodeID: Question] = [:]
        for (index, ask) in try proposalAsks().enumerated() {
            questions[try R.node("PRRT_\(index + 1)")] = asked(ask)
            questions[try R.node("PRRT_\(index + 11)")] = asked(ask, answer: "Make it smaller.")
        }
        var stale = asked(.reply("No."))
        stale.outOfDate = true
        questions[try R.node("PRRT_20")] = stale
        questions[try R.node("PRRT_21")] = asked(.question(.offLimits))
        questions[try R.node("PRRT_22")] = asked(.question(.asked), answer: "Leave it.")
        state.prs[try key(), default: PRState()].questions = questions
        let counts = ProposalRules.openCounts(try #require(state.prs[try key()]))
        #expect(counts.proposals == 5 && counts.questions == 1)
        let shown = try row(pr, state)
        // The answered one isn't for you to pick from any more.
        expectEqual(shown.choices, 1)
        expectEqual(shown.mineState?.claude, .proposals(proposals: 5, questions: 1))
        #expect(shown.questions == 6 && shown.status.text == "5 proposals and 1 question pending")
        for id in questions.keys { state.prs[try key()]?.questions[id]?.answer = "Fine." }
        let answered = try row(pr, state)
        #expect(answered.mineState?.claude == .waiting && answered.questions == 0)
    }

    // Proposals whose conversations were resolved on GitHub wait for nobody: the row offers Merge,
    // keeps its place and says how many there are in a dim note, and a click still opens them.
    @Test func aQuietProposalLeavesTheRowSortingAndDot() throws {
        var state = R.turnedOn()
        for id in ["PRRT_1", "PRRT_2"] {
            var quiet = asked(.reply("It's needed."))
            quiet.thread = .resolved
            state.prs[try key(), default: PRState()].questions[try R.node(id)] = quiet
        }
        let shown = try row(ready(), state)
        guard case .readyToMerge? = shown.mineState?.claude else {
            Issue.record("The row doesn't offer Merge.")
            return
        }
        #expect(shown.notes == ["2 unused proposals"] && shown.questions == 0)
        #expect(shown.unusedProposals == 2 && shown.opensProposals)
        expectEqual(shown.tip(ofNote: "2 unused proposals"), RowText.unusedProposalsTip)
        #expect(shown.tip(ofNote: "1 older comment") == nil)
        let changes = try R.review("PRR_c", by: member, .changesRequested)
        let other = try R.pull("owner-a/repo-a#2", updatedAt: R.at(-90), decisions: [changes])
        let rows = R.mine(R.answer(mine: [try ready(), other]), state)
        expectEqual(rows.map(\.id), [other.key, try key()])
    }

    // Open work beside a quiet proposal still counts, and so does a reopened or brought back one.
    // An answered one that went quiet is kept with the other quiet ones.
    @Test func otherWorkStaysVisibleBesideAQuietProposal() throws {
        var state = R.turnedOn()
        func add(_ id: String, _ ask: Ask, _ mark: ThreadMark?, answer: String? = nil) throws {
            var question = asked(ask, answer: answer)
            question.thread = mark
            state.prs[try key(), default: PRState()].questions[try R.node(id)] = question
        }
        try add("PRRT_1", .reply("It's needed."), .resolved)
        try add("PRRT_2", .reply("It's needed."), .resolved, answer: "Make it shorter.")
        try add("PRRT_3", .reply("It's needed."), nil)
        try add("PRRT_4", .question(.asked), nil)
        var counts = ProposalRules.openCounts(try #require(state.prs[try key()]))
        #expect(counts == (1, 1, 2))
        try add("PRRT_5", .reply("It's needed."), .reopened)
        try add("PRRT_6", .reply("It's needed."), .broughtBack)
        counts = ProposalRules.openCounts(try #require(state.prs[try key()]))
        #expect(counts == (3, 1, 2))
        let shown = try row(ready(), state)
        expectEqual(shown.mineState?.claude, .proposals(proposals: 3, questions: 1))
        #expect(shown.replies == 3 && shown.ticketEdits == 0 && shown.choices == 0)
    }

    // Every kind goes quiet with its conversation, whole, but nothing about the body of a review or
    // a PR comment does, since GitHub can't resolve those.
    @Test func eachKindGoesQuietButNotAReviewSummaryOrAPRComment() throws {
        var state = R.turnedOn()
        let asks = try proposalAsks() + [.question(.asked)]
        for (index, ask) in asks.enumerated() {
            state.prs[try key(), default: PRState()].questions[try R.node("PRRT_\(index)")] = asked(
                ask)
        }
        state.prs[try key()]?.questions[try R.node("PRR_1")] = asked(.reply("It's needed."))
        state.prs[try key()]?.questions[try R.node("IC_1")] = asked(.reply("It's needed."))
        let before = try #require(state.prs[try key()]).questions
        let pr = try R.pull(
            "owner-a/repo-a#1",
            reviews: [try R.review("PRR_1", by: member, .commented, body: "Rename these.")],
            threads: try asks.indices.map {
                try R.thread("PRRT_\($0)", by: member, resolved: true)
            }, comments: [try R.comment("IC_1", by: member)])
        state.recordPoll(R.answer(mine: [pr]), now: R.now)
        var questions = try #require(state.prs[try key()]).questions
        expectEqual(questions.values.count(where: \.isQuiet), asks.count)
        try expectEqual(row(pr, state).mineState?.claude, .proposals(proposals: 2, questions: 0))
        for id in questions.keys { questions[id]?.thread = nil }
        expectEqual(questions, before)
    }

    // A row where proposals wait still needs you, so it comes first, ahead of a newer row with
    // changes requested, and keeps its amber text.
    @Test func aRowWithProposalsComesFirst() throws {
        let keys = try (1...3).map { try R.key("owner-a/repo-a#\($0)") }
        let approval = try R.review("PRR_a", by: member, .approved)
        let changes = try R.review("PRR_c", by: member, .changesRequested)
        var state = R.turnedOn()
        state.prs[keys[2], default: PRState()].questions[try R.node("PRRT_q")] = asked(
            .reply("No."))
        let answer = R.answer(mine: [
            try R.pull(keys[0].text, updatedAt: R.at(-10), decisions: [changes]),
            try R.pull(keys[1].text, updatedAt: R.at(-20)),
            try R.pull(keys[2].text, updatedAt: R.at(-90), decisions: [approval]),
        ])
        let rows = R.mine(answer, state)
        expectEqual(rows.map(\.id), [keys[2], keys[0], keys[1]])
        expectEqual(rows.first?.mineState?.claude, .proposals(proposals: 1, questions: 0))
        expectEqual(
            rows.first?.status, RowLabel(text: "1 proposal pending", tone: .amber, tip: nil))
    }

    // After a re-run of the failed jobs of the head, the row shows Re-running checks while CI runs
    // or while the poll still shows the same failed jobs. New results end it: the jobs passed, or
    // failed again as new jobs. A re-run of another head shows nothing.
    @Test func retryingShowsUntilNewResults() throws {
        let head = try R.commit("a")
        let first = try job(101, .failed("FAILURE"))
        var state = R.turnedOn()
        state.prs[try key(), default: PRState()].ci = CIMark(
            chain: [head], retries: 1, handledHead: head, handled: [try #require(first.job)],
            retrying: head)
        let same = try withChecks(.failing, [first])
        let shown = try row(same, state)
        expectEqual(shown.mineState?.claude, .retryingCI)
        expectEqual(
            shown.status,
            RowLabel(
                text: "Re-running checks", tone: .dim,
                tip: "Bifrost re-ran the failed jobs and is waiting for the result."))
        try expectEqual(claudeState(withChecks(.running, [job(201, .running)]), state), .retryingCI)
        try expectEqual(claudeState(withChecks(.passed, [job(201, .passed)]), state), .waiting)
        let again = try withChecks(.failing, [job(201, .failed("FAILURE"))])
        try expectEqual(claudeState(again, state), .waiting)
        state.prs[try key()]?.ci?.retrying = try R.commit("c")
        try expectEqual(claudeState(same, state), .waiting)
        // With no failure key, only a running CI shows the re-run: a pass with no failed jobs
        // ends it.
        state.prs[try key()]?.ci = CIMark(chain: [head], retrying: head)
        try expectEqual(claudeState(withChecks(.passed, []), state), .waiting)
        try expectEqual(claudeState(withChecks(.running, []), state), .retryingCI)
    }

    // After the round and the queue, the rules keep their order: the questions (on comments, then
    // the CI question), the work that waits for the user, the failed round, the re-run, the fork
    // and the conflicts. The test removes the first state that holds, one at a time.
    @Test func theRulesAfterTheQueueKeepTheirOrder() throws {
        let head = try R.commit("a")
        var state = R.turnedOn()
        state.ciConsent = true
        var config = ReviewsConfig()
        config.fixCI = true
        var prState = PRState()
        prState.questions[try R.node("PRRT_1")] = Question(
            text: "Which name?", place: "src/a.swift line 4", at: R.at(-5), seenUntil: R.at(-5))
        prState.ci = CIMark(
            chain: [head], retries: 1, retrying: head,
            question: CIQuestion(
                text: "Is it flaky?", head: head, jobs: ["test"], at: R.at(-5), byClaude: true))
        prState.waiting = WaitsForYou(reason: "Your change is still here.")
        prState.lastError = "The push failed."
        state.prs[try key()] = prState
        var fork = true
        func shown() throws -> ClaudeState? {
            let pr = try R.pull(
                "owner-a/repo-a#1", ci: .running, fork: fork, mergeable: .conflicting,
                base: R.base)
            return try row(pr, state, config).mineState?.claude
        }
        // The last error rides in the tip of the proposals.
        let failed = "The push failed."
        try expectEqual(shown(), .proposals(proposals: 0, questions: 2, reason: failed))
        state.prs[try key()]?.questions = [:]
        try expectEqual(shown(), .proposals(proposals: 0, questions: 1, reason: failed))
        state.prs[try key()]?.ci?.question = nil
        try expectEqual(shown(), .waitsForYou("Your change is still here."))
        state.prs[try key()]?.waiting?.kind = .unpushed
        try expectEqual(shown(), .unpushedChanges)
        state.prs[try key()]?.waiting?.kind = .unpushedRequest
        try expectEqual(shown(), .unpushedComments)
        state.prs[try key()]?.waiting?.kind = .askAgain
        try expectEqual(shown(), .askAgain)
        state.prs[try key()]?.waiting?.kind = .unpushedCI
        try expectEqual(shown(), .unpushedCI)
        let ci = try row(
            try R.pull("owner-a/repo-a#1", ci: .running, mergeable: .conflicting, base: R.base),
            state, config)
        #expect(ci.status.text == "Unpushed changes" && ci.status.tone == .amber)
        expectEqual(ci.mineState?.claude.needsTheUser, true)
        state.prs[try key()]?.waiting = nil
        try expectEqual(shown(), .error("The push failed."))
        state.prs[try key()]?.lastError = nil
        try expectEqual(shown(), .retryingCI)
        state.prs[try key()]?.ci?.retrying = nil
        try expectEqual(shown(), .fork)
        fork = false
        try expectEqual(shown(), .conflicts(nil))
    }

    // The reason of a failed round goes once GitHub says that each conversation it held is
    // resolved. One that's open, that the answer doesn't list or doesn't say it for, or that has no
    // conversation keeps it, and so do an unsent write and a question that waits.
    @Test func aFailedRoundsReasonEndsWithItsConversations() throws {
        func reason(
            _ said: [String: Bool?], held: [String] = ["PRRT_1", "PRRT_2"], cut: Bool = false,
            _ change: (inout PRState) throws -> Void = { _ in }
        ) throws -> String? {
            var state = R.turnedOn()
            var prState = PRState()
            prState.lastError = "The push failed."
            prState.held = try held.map(R.node)
            try change(&prState)
            state.prs[try key()] = prState
            let pr = try R.pull(
                "owner-a/repo-a#1",
                threads: try said.map { try R.thread($0.key, by: member, resolved: $0.value) },
                cutThreads: cut)
            state.recordPoll(R.answer(mine: [pr]), now: R.now)
            return state.prs[try key()]?.lastError
        }
        let head = try R.commit("a")
        let done: [String: Bool?] = ["PRRT_1": true, "PRRT_2": true]
        #expect(try reason(done) == nil && reason(done, cut: true) == nil)
        #expect(try reason(["PRRT_1": true, "PRRT_2": false]) != nil)
        #expect(try reason(["PRRT_1": true, "PRRT_2": nil]) != nil)
        #expect(try reason(["PRRT_1": true]) != nil && reason([:], cut: true) != nil)
        #expect(try reason(done, held: ["PRRT_1", "PRRT_2", "IC_1"]) != nil)
        #expect(try reason([:], held: []) == nil && reason([:], held: [], cut: true) != nil)
        #expect(try reason(["PRRT_1": false], held: []) != nil)
        #expect(
            try reason(done) {
                $0.questions[try R.node("IC_1")] = asked(.reply("It's needed."))
            } != nil)
        #expect(
            try reason(done) {
                $0.outbox = Outbox(
                    headSHA: head, mergeBase: head, startedAt: R.now, seen: [:], posts: [])
            } != nil)
    }

    // Resolve conflicts can start a conflict round only on a PR with conflicts that is not a fork,
    // with no round, no entry of the user's side in the queue and no writes that wait. The
    // setting of the conflict rounds (off here) and a failed attempt do not change it.
    @Test func resolvableNeedsNoRoundNoEntryAndNoOutbox() throws {
        let pr = try conflicting()
        var state = R.turnedOn()
        state.prs[try key(), default: PRState()].conflict = try attempt(.failed("It failed."))
        #expect(try row(pr, state).resolvable)
        #expect(try !row(conflicting(.mergeable), state).resolvable)
        #expect(try !row(conflicting(.unknown), state).resolvable)
        #expect(try !row(conflicting(fork: true), state).resolvable)
        for kind in PRSessionKind.allCases {
            state.prs[try key()]?.round = ActiveRound(
                phase: .preparing, startedAt: R.at(-1), at: R.at(-1), kind: kind)
            #expect(try !row(pr, state).resolvable, "\(kind)")
        }
        state.prs[try key()]?.round = nil
        for kind in [PRSessionKind.request, .conflict, .ci] {
            state.queue = [QueueEntry(pr: try key(), kind: kind, at: R.at(-1))]
            #expect(try !row(pr, state).resolvable, "\(kind)")
        }
        state.queue = [QueueEntry(pr: try key(), kind: .review, at: R.at(-1))]
        #expect(try row(pr, state).resolvable)
        let head = try R.commit("a")
        state.prs[try key()]?.outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: R.at(-10), seen: [:],
            posts: [OutboxPost(id: "rerequest", state: .todo, write: .rerequest(logins: nil))])
        #expect(try !row(pr, state).resolvable)
    }

    // A resolved merge shows as long as it fits the PR and nothing else of the PR runs. It's gone
    // when GitHub says that there are no conflicts any more.
    @Test func aResolvedMergeShowsUntilItNoLongerFits() throws {
        let pr = try conflicting()
        var state = R.turnedOn()
        var mark = try attempt(.resolved("Not yet."))
        mark.kept = KeptMerge(commit: try R.commit("f"), files: ["a.txt"], target: pr.baseRef)
        state.prs[try key(), default: PRState()].conflict = mark
        let shown = try row(pr, state)
        expectEqual(
            shown.merge,
            WaitingMerge(
                commit: try R.commit("f"), head: mark.head, base: mark.base, branch: pr.headRef,
                target: pr.baseRef, files: ["a.txt"], reason: "Not yet."))
        #expect(shown.mineState?.claude == .mergeReady("Not yet.") && !shown.resolvable)
        expectEqual(shown.mineState?.claude.needsTheUser, true)
        #expect(shown.status.text == "Conflicts resolved" && shown.status.tip == "Not yet.")
        #expect(try row(conflicting(.unknown), state).merge != nil)
        #expect(try row(conflicting(.mergeable), state).merge == nil)
        #expect(try row(conflicting(fork: true), state).merge == nil)
        state.queue = [QueueEntry(pr: try key(), kind: .conflict, at: R.at(-1))]
        #expect(try row(pr, state).merge == nil)
        state.queue = []
        for change in [
            { $0.head = try R.commit("e") }, { $0.kept?.target = "release" }, { $0.kept = nil },
        ] as [(inout ConflictMark) throws -> Void] {
            var other = mark
            try change(&other)
            state.prs[try key()]?.conflict = other
            let old = try row(pr, state)
            #expect(old.merge == nil && old.resolvable)
        }
    }

    // The Merge button takes the place of Waiting only when GitHub says the PR can merge now
    // (CLEAN) and it isn't a draft. It merges with the viewer's default method and offers every
    // method the repository allows. Each status short of CLEAN, a draft, and a PR whose status or
    // merge settings the poll didn't give, stays Waiting.
    @Test func theMergeButtonShowsOnlyWhenGitHubSaysThePRCanMergeNow() throws {
        let shown = try row(ready())
        let offer = MergeOffer(
            head: try R.commit("a"), base: "main", method: .squash, methods: [.merge, .squash])
        expectEqual(shown.mineState?.claude, .readyToMerge(offer))
        // The button shows in the place of the text, and the row doesn't need the user.
        #expect(shown.status.text.isEmpty && shown.status.tip == nil)
        expectEqual(shown.mineState?.claude.needsTheUser, false)
        try expectEqual(claudeState(ready(draft: true)), .waiting)
        let short: [MergeStatus] = [
            .behind, .blocked, .unstable, .dirty, .unknown, .hasHooks, .draft,
        ]
        for status in short {
            try expectEqual(claudeState(ready(status: status)), .waiting, "\(status)")
        }
        try expectEqual(claudeState(ready(status: nil)), .waiting)
        try expectEqual(claudeState(ready(settings: nil)), .waiting)
        let none = MergeSettings(allowed: [], viewerDefault: .squash)
        try expectEqual(claudeState(ready(settings: none)), .waiting)
    }

    // Every other Claude state wins over the Merge button, in the order of the rules: a round, the
    // queue, the questions, the work that waits for the user, the failed round, the re-run, the
    // fork and the conflicts. Writes of Bifrost's own that run or wait with no round (an outbox,
    // an Apply's or an own request's) hide it too, as the row is Waiting then. The test removes
    // the first state that holds, one at a time.
    @Test func eachOtherStateWinsOverTheMergeButton() throws {
        let head = try R.commit("a")
        var state = R.turnedOn()
        state.ciConsent = true
        var config = ReviewsConfig()
        config.fixCI = true
        var prState = PRState()
        prState.questions[try R.node("PRRT_1")] = Question(
            text: "Which name?", place: "src/a.swift line 4", at: R.at(-5), seenUntil: R.at(-5))
        prState.ci = CIMark(
            chain: [head], retries: 1, retrying: head,
            question: CIQuestion(
                text: "Is it flaky?", head: head, jobs: ["test"], at: R.at(-5), byClaude: true))
        prState.waiting = WaitsForYou(reason: "Your change is still here.")
        prState.lastError = "The push failed."
        prState.round = ActiveRound(
            phase: .running, startedAt: R.at(-1), at: R.at(-1), kind: .request,
            items: [try R.node("PRRT_3"): R.at(-9)])
        state.prs[try key()] = prState
        state.queue = [QueueEntry(pr: try key(), kind: .request, at: R.at(-1))]
        var fork = true
        var mergeable = Mergeable.conflicting
        func shown() throws -> ClaudeState? {
            let pr = try ready(ci: .running, fork: fork, mergeable: mergeable)
            return try row(pr, state, config).mineState?.claude
        }
        try expectEqual(shown(), .fixing(1))
        state.prs[try key()]?.round = nil
        try expectEqual(shown(), .queued)
        state.queue = []
        let failed = "The push failed."
        try expectEqual(shown(), .proposals(proposals: 0, questions: 2, reason: failed))
        state.prs[try key()]?.questions = [:]
        state.prs[try key()]?.ci?.question = nil
        try expectEqual(shown(), .waitsForYou("Your change is still here."))
        state.prs[try key()]?.waiting = nil
        try expectEqual(shown(), .error(failed))
        state.prs[try key()]?.lastError = nil
        try expectEqual(shown(), .retryingCI)
        state.prs[try key()]?.ci?.retrying = nil
        try expectEqual(shown(), .fork)
        fork = false
        try expectEqual(shown(), .conflicts(nil))
        mergeable = .mergeable
        let outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: R.at(-10), seen: [:],
            posts: [OutboxPost(id: "rerequest", state: .todo, write: .rerequest(logins: nil))])
        for applying in [false, true] {
            var kept = outbox
            kept.applying = applying
            state.prs[try key()]?.outbox = kept
            try expectEqual(shown(), .waiting, "\(applying)")
        }
        state.prs[try key()]?.outbox = nil
        let offer = MergeOffer(
            head: head, base: "main", method: .squash, methods: [.merge, .squash])
        try expectEqual(shown(), .readyToMerge(offer))
    }
}

// A PR of the user that GitHub can merge now, in a repository that allows a merge commit and a
// squash, where the viewer's default is a squash. Each argument takes one of them away.
private func ready(
    status: MergeStatus? = .clean,
    settings: MergeSettings? = MergeSettings(allowed: [.merge, .squash], viewerDefault: .squash),
    draft: Bool = false, ci: CIState? = nil, fork: Bool = false, mergeable: Mergeable = .mergeable
) throws -> PullRequest {
    try R.pull(
        "owner-a/repo-a#1", ci: ci, fork: fork, mergeable: mergeable, base: R.base, draft: draft,
        mergeStatus: status, mergeSettings: settings)
}

private func key() throws -> PRKey {
    try R.key("owner-a/repo-a#1")
}

// The PR of the tests of the automatic work, with the merge state and the base commit.
private func conflicting(
    _ mergeable: Mergeable = .conflicting, fork: Bool = false
) throws -> PullRequest {
    try R.pull("owner-a/repo-a#1", fork: fork, mergeable: mergeable, base: R.base)
}

// The Claude state of the one My PRs row of the PR.
private func claudeState(
    _ pr: PullRequest, _ state: ReviewsState = R.turnedOn()
) throws -> ClaudeState? {
    try row(pr, state).mineState?.claude
}

// A conflict attempt on the head (a) and the base (b) of the tests, or on another commit.
private func attempt(
    _ outcome: ConflictOutcome, head: Character = "a", base: Character = "b"
) throws -> ConflictMark {
    ConflictMark(
        head: try R.commit(head), base: try R.commit(base), at: R.at(-5), outcome: outcome)
}

// A check of a job of GitHub Actions.
private func job(_ id: Int, _ outcome: CheckOutcome) throws -> HeadCheck {
    HeadCheck(
        name: "test", outcome: outcome,
        source: .actions(job: try #require(JobID(id)), run: try #require(RunID(9001))))
}

// The PR of the tests with its CI state and the checks of its head.
private func withChecks(_ ci: CIState, _ checks: [HeadCheck]) throws -> PullRequest {
    let rollup: Rollup =
        switch ci {
        case .passed: .passed
        case .running: .running
        case .failing: .failing
        }
    return try R.pull(
        "owner-a/repo-a#1", ci: ci,
        checks: HeadChecks(rollup: rollup, checks: checks, onHead: true))
}

// A stored ask on an item of the PR, with the user's answer once they've sent it back.
private func asked(_ ask: Ask, answer: String? = nil) -> Question {
    Question(
        text: "The reviewer wants the jobs read-only.", ask: ask, place: "src/a.swift line 4",
        at: R.at(-5), answer: answer, seenUntil: R.at(-5))
}

// One ask of each proposal kind: a held change, a ticket edit, a held reply and a choice.
private func proposalAsks() throws -> [Ask] {
    let held = HeldChange(
        owner: try R.node("PRRT_1"), commit: try R.commit("d"), base: try R.commit("c"),
        message: "ci: read-only jobs", paths: [".github/workflows/ci.yml"],
        stat: DiffStat(files: 1, added: 1, removed: 0))
    let ticket = TicketEdit(
        key: "OPS-1", field: .criteria, change: "add the read-only rule",
        reply: "I've added that to the ticket.")
    let choices = [
        Choice(label: "Keep", suggested: true), Choice(label: "Drop", suggested: false),
    ]
    return [.change(held), .ticket(ticket), .reply("It's needed."), .choices(choices)]
}
