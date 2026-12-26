// A submission of your draft (SubmissionList, SubmissionChecks; docs/behaviour/reviews.md, "A
// submission"): what goes and in which order, what it does when it stops anywhere, and what holds
// it. There's no window and no write here. A small GitHub of the test's own takes the place of the
// one that will send, so the rules are tried in the order that one will ask for them.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("a submission of your draft", .testTimeLimit)
struct SubmissionTests {
    private let headHex = ReviewData.headHex
    private let baseHex = ReviewData.baseHex
    private let tipHex = String(repeating: "d", count: 40)
    private let newTipHex = String(repeating: "e", count: 40)

    // MARK: - The values

    private func now(target: String = "main") throws -> PRNow {
        PRNow(
            key: try ReviewData.pr(), head: try ReviewData.commit(headHex), target: target,
            tip: try ReviewData.commit(tipHex))
    }

    private func look(
        head: String? = nil, target: String = "main", tip: String? = nil, bases: [String]? = nil
    ) throws -> FullBases {
        FullBases(
            head: try ReviewData.commit(head ?? headHex), tip: try ReviewData.commit(tip ?? tipHex),
            base: ReviewedBase(
                branch: target, mergeBases: try (bases ?? [baseHex]).map(ReviewData.commit)))
    }

    // The same as what an approval takes along.
    private func shown(_ bases: FullBases) throws -> ComparisonShown {
        try #require(
            ComparisonShown(
                Comparison(scope: .all, bases: bases, files: [], says: .all, target: .same)))
    }

    private func note(
        _ text: String, commit: String? = nil, side: DiffSide = .right, finished: Bool = true
    ) throws -> DraftNote {
        DraftNote(
            anchor: Anchor(
                commit: try ReviewData.commit(commit ?? headHex),
                base: try ReviewData.commit(baseHex),
                place: FindingPlace(path: "src/a.swift", line: 12, side: side, startLine: nil),
                text: "let two = 3"),
            text: text, finished: finished)
    }

    private func tick(_ conversation: String) throws -> ResolveTick {
        ResolveTick(
            conversation: try ReviewData.node(conversation), lastSeen: Rows.at(-5))
    }

    private func reply(_ conversation: String, _ text: String, finished: Bool = true) throws
        -> DraftReply
    {
        DraftReply(
            conversation: try ReviewData.node(conversation), lastSeen: Rows.at(-10),
            text: text, finished: finished)
    }

    // One of each: two replies, the first with its resolve, a resolve with no reply, a comment and
    // a summary, and beside them a comment whose box is still open.
    private func draft() throws -> ReviewDraft {
        var draft = ReviewDraft()
        draft.replies = [try reply("t1", "It does now."), try reply("t2", "Rename this first.")]
        draft.resolves = [try tick("t3"), try tick("t1")]
        draft.comments = [try note("Use `<`."), try note("Not done", finished: false)]
        draft.summary = "Two points."
        return draft
    }

    private func list(
        _ draft: ReviewDraft, _ decision: SubmissionDecision?, isOwn: Bool = false,
        base: String? = nil, push: MadeFixes? = nil, request: [String] = [], shows: Bool = true,
        account: String = Rows.viewer
    ) throws -> Result<Submission, SubmissionProblem> {
        var now = try now()
        if let from = push?.push.from {
            now = PRNow(key: now.key, head: from, target: "main", tip: now.tip)
        }
        let request = try request.map {
            AskedReviewer(login: $0, id: try ReviewData.node("U_\($0)"))
        }
        return Submission.list(
            draft, decision, on: now, mergeBases: [try ReviewData.commit(base ?? baseHex)],
            account: account, isOwn: isOwn, known: ["r0"], fixes: push, request: request,
            at: Rows.now, shows: { _ in shows })
    }

    // The draft's fixes as one commit, which is the head of the other tests, on the old one.
    private func made(_ draft: ReviewDraft, mayHold: OutgoingCheck.Hit? = nil) throws -> MadeFixes {
        MadeFixes(
            draft: draft.fixes,
            push: SentPush(
                from: try ReviewData.commit(ReviewData.oldHex), to: try ReviewData.commit(headHex),
                fixes: draft.fixes.map {
                    SentFix(id: $0.id, commit: $0.commit, name: "fix: two", paths: ["src/a.swift"])
                }, message: "fix: two", paths: ["src/a.swift"], isSigned: false),
            mayHold: mayHold)
    }

    private func fix(_ owner: String) throws -> DraftFix {
        DraftFix(id: try ReviewData.node(owner), commit: try ReviewData.commit(newTipHex))
    }

    // The draft with a list of all of it open.
    private func open(_ decision: SubmissionDecision, whole: Bool = true) throws -> SavedReview {
        var review = SavedReview()
        review.draft = try draft()
        if whole { review.draft.include(try fix("t1")) }
        let list = try list(
            review.draft, decision, push: whole ? try made(review.draft) : nil,
            request: whole ? ["user-b"] : [])
        let started = review.start(try list.get())
        #expect(started)
        return review
    }

    private func fresh(_ change: (inout FreshPR) -> Void = { _ in }) throws -> FreshPR {
        var fresh = FreshPR(
            account: Rows.viewer, id: try ReviewData.node("PR_node7"),
            url: "https://github.com/Owner-A/Repo-A/pull/7", author: "user-a",
            headSHA: try ReviewData.commit(headHex), target: "main",
            checks: HeadChecks(rollup: .passed, onHead: true, testMerge: .none), toCome: .none)
        change(&fresh)
        return fresh
    }

    private func reading(
        tip: String? = nil, bases: FullBases? = nil, isOnTop: Bool? = nil,
        reviews: [String]? = ["r0"],
        _ change: (inout FreshPR) -> Void = { _ in }
    ) throws -> SubmissionReading {
        var conversations: [NodeID: ConversationStanding] = [:]
        for name in ["t1", "t2", "t3"] { conversations[try ReviewData.node(name)] = .open }
        let tip = try ReviewData.commit(tip ?? tipHex)
        let fresh = try fresh {
            $0.tip = tip
            change(&$0)
        }
        return SubmissionReading(
            fresh: fresh, tip: tip, bases: bases,
            isOnTop: isOnTop, reviews: reviews, conversations: conversations)
    }

    // An approval on its own, with nothing sent.
    private func approval() throws -> Submission {
        try list(ReviewDraft(), .approve(try shown(look()))).get()
    }

    // #expect of a step that changes the value, which the macro itself can't call.
    private func holds(_ isTrue: Bool, _ at: SourceLocation = #_sourceLocation) {
        #expect(isTrue, sourceLocation: at)
    }

    // MARK: - What goes

    // Push, each reply with its own resolve, the ticks with no reply, the review, the request.
    @Test func theOrderIsAlwaysTheSame() throws {
        var fixed = try draft()
        fixed.include(try fix("t1"))
        let list = try list(
            fixed, .approve(try shown(look())), push: try made(fixed), request: ["user-b"]
        ).get()
        let steps = list.operations.map { operation in
            switch operation.content {
            case .push: "push"
            case .reply(let reply): "reply \(reply.conversation.text)"
            case .resolve(let tick): "resolve \(tick.conversation.text)"
            case .review(let review): "\(review.verdict) \(review.comments.count) \(review.body)"
            case .request(let people): "request \(people.map(\.login))"
            case nil: "?"
            }
        }
        expectEqual(
            steps,
            [
                "push", "reply t1", "resolve t1", "reply t2", "resolve t3",
                "approve 1 Two points.", "request [\"user-b\"]",
            ])
        #expect(list.operations.allSatisfy { $0.state == .notSent } && list.commit.hex == headHex)
        let draft = try draft()
        #expect(draft.finishedCount == 4 && draft.unfinishedCount == 1)
    }

    // A tick waits for the reply that's still being written, and a draft of only replies needs no
    // decision and makes no review.
    @Test func whatIsNotFinishedStaysBehind() throws {
        var draft = ReviewDraft()
        draft.replies = [try reply("t1", "Half a", finished: false), try reply("t2", "Yes.")]
        draft.resolves = [try tick("t1")]
        let list = try list(draft, nil).get()
        expectEqual(list.operations.map(\.kind), ["reply"])
        // The same with one that's finished in that conversation.
        draft.replies.append(try reply("t1", "Yes."))
        try expectEqual(self.list(draft, nil).get().operations.map(\.kind), ["reply", "reply"])
    }

    @Test func aDraftThatCannotGoSaysWhy() throws {
        let look = try look()
        let old = try note("Old", commit: ReviewData.oldHex)
        let long = String(repeating: "x", count: ReviewResult.maxReviewBody + 1)
        func problem(
            _ decision: SubmissionDecision?, isOwn: Bool = false, shows: Bool = true,
            _ change: (inout ReviewDraft) throws -> Void
        ) throws -> SubmissionProblem? {
            var draft = ReviewDraft()
            try change(&draft)
            guard case .failure(let problem) = try list(draft, decision, isOwn: isOwn, shows: shows)
            else { return nil }
            return problem
        }
        let blank = try note(" ")
        let twice = [try reply("t1", "A"), try reply("t1", "B")]
        let thread = try ReviewData.node("t1")
        try expectEqual(problem(.comment) { _ in }, .nothingToSend)
        try expectEqual(problem(nil) { $0.summary = "S" }, .noDecision)
        try expectEqual(problem(.requestChanges) { $0.comments = [try note("A")] }, .needsSummary)
        try expectEqual(problem(.comment) { $0.comments = [blank] }, .blank(blank.id))
        try expectEqual(problem(.comment) { $0.summary = long }, .tooLong(nil))
        try expectEqual(problem(.comment) { $0.comments = [old] }, .notPlaced([old.id]))
        try expectEqual(problem(.comment) { $0.replies = twice }, .twoReplies(thread))
        try expectEqual(problem(.approve(try shown(look)), isOwn: true) { _ in }, .ownPR)
        try expectEqual(problem(.requestChanges, isOwn: true) { $0.summary = "S" }, .ownPR)
        #expect(try problem(.approve(try shown(look))) { _ in } == nil)
        let fine = try note("A")
        try expectEqual(
            problem(.comment, shows: false) { $0.comments = [fine] }, .notInDiff([fine.id]))
        // The approval was chosen on another comparison than the one that's on the screen now.
        let others = [
            try self.look(target: "basket-v2"), try self.look(head: ReviewData.oldHex),
            try self.look(bases: [ReviewData.oldHex]),
        ]
        for other in others {
            try expectEqual(problem(.approve(try shown(other))) { _ in }, .notLooked)
        }
    }

    // MARK: - Stopping halfway

    // GitHub, and the disk of a Bifrost that can be killed after any save and any write.
    private struct World {
        struct Killed: Error {}

        var disk: Data
        // Each thing that's on GitHub, once for each time it was written.
        var written: [String] = []
        var refuses: String?
        // How many saves and writes are left before Bifrost is killed.
        var left = Int.max

        init(_ review: SavedReview, _ pr: PRKey) throws {
            disk = try JSONEncoder().encode(review.json(pr))
        }

        func review() throws -> SavedReview {
            guard case .review(let review) = SavedReview.read(disk) else {
                throw Killed()
            }
            return review
        }

        mutating func save(_ review: SavedReview, _ pr: PRKey) throws {
            disk = try JSONEncoder().encode(review.json(pr))
            try step()
        }

        mutating func write(_ name: String) throws {
            written.append(name)
            try step()
        }

        private mutating func step() throws {
            left -= 1
            if left == 0 { throw Killed() }
        }
    }

    private func name(_ operation: Submission.Operation) -> String {
        switch operation.content {
        case .reply(let reply): "reply \(reply.conversation.text)"
        case .resolve(let tick): "resolve \(tick.conversation.text)"
        default: operation.kind
        }
    }

    // One click: it sends from the top until something isn't confirmed.
    private func click(_ world: inout World) throws {
        let pr = try ReviewData.pr()
        var review = try world.review()
        while case .notSent(let next)? = review.submission?.next {
            holds(review.willSend(next.id, before: [], at: Rows.now))
            try world.save(review, pr)
            let name = name(next)
            if world.refuses == name {
                holds(review.settle(next.id, .refused("No.")))
                try world.save(review, pr)
                return
            }
            try world.write(name)
            holds(review.settle(next.id, .there("id \(name)")))
            try world.save(review, pr)
        }
    }

    // Check again: reads until the one in doubt is settled.
    private func check(_ world: inout World) throws {
        var (review, reads) = (try world.review(), EmptyReads())
        guard case .inDoubt(let operation)? = review.submission?.next else { return }
        let name = name(operation)
        for wait in [30.0, 45, 60] {
            let sight: SubmissionSight =
                world.written.contains(name) ? .there("id \(name)") : .missing
            let outcome = reads.outcome(
                of: sight, for: operation, at: Rows.now.addingTimeInterval(wait))
            guard let outcome else { continue }
            holds(review.settle(operation.id, outcome))
            try world.save(review, try ReviewData.pr())
            return
        }
        Issue.record("\(name) stayed in doubt.")
    }

    // Seven things go, with a save before and after each, so there are 21 places to be killed. At
    // each: all before one of them is confirmed, that one is in doubt or not sent, and nothing
    // after it has gone. Ten starts change nothing. Then Check again and one click send what's
    // left, and at the end GitHub has each of them once and the draft only what wasn't finished.
    @Test(arguments: 1...21) func aKillAnywhereSendsNothingTwice(_ steps: Int) throws {
        let pr = try ReviewData.pr()
        var world = try World(try open(.approve(try shown(look()))), pr)
        let all = try world.review().submission?.operations.map(name) ?? []
        expectEqual(all.count, 7)
        world.left = steps
        #expect(throws: World.Killed.self) { try click(&world) }
        world.left = .max

        let review = try world.review()
        let confirmed = steps / 3
        let states = try #require(review.submission).operations.map(\.state)
        #expect(states.prefix(confirmed).allSatisfy { $0 == .confirmed })
        let isInDoubt = steps % 3 != 0
        if isInDoubt { expectEqual(states[confirmed], .sent) }
        #expect(states.dropFirst(confirmed + (isInDoubt ? 1 : 0)).allSatisfy { $0 == .notSent })
        expectEqual(world.written, Array(all.prefix((steps + 1) / 3)))
        let count = SubmissionCount(
            sent: confirmed, notConfirmed: isInDoubt,
            notSent: 7 - confirmed - (isInDoubt ? 1 : 0))
        expectEqual(review.submissionCount, (confirmed == 7 ? nil : count))
        for _ in 1...10 {
            try expectEqual(world.review(), review)
        }

        if isInDoubt {
            // A click sends nothing while one is in doubt.
            let before = world.written
            try click(&world)
            expectEqual(world.written, before)
            try check(&world)
        }
        try click(&world)
        expectEqual(world.written, all)
        let end = try world.review()
        #expect(end.submission?.next == .done && end.submissionCount == nil)
        #expect(end.draft.comments.map(\.text) == ["Not done"] && end.draft.replies.isEmpty)
        #expect(end.draft.summary.isEmpty && end.draft.resolves.isEmpty && end.earlier.isEmpty)
        expectEqual(end.held, HeldBySubmission())
    }

    // With a second click while the first one runs, the second finds that one in doubt or gone, and
    // a second Submit finds a list that's open.
    @Test func aSecondClickDoesNothing() throws {
        var review = try open(.comment)
        guard case .notSent(let first)? = review.submission?.next else {
            Issue.record("Nothing to send.")
            return
        }
        holds(review.willSend(first.id, before: [], at: Rows.now))
        let sent = review
        holds(!review.willSend(first.id, before: [], at: Rows.now))
        let another = try list(
            review.draft, .comment, push: try made(review.draft)
        ).get()
        holds(!review.start(another) && review == sent)
        holds(review.settle(first.id, .there("x")))
        let after = review
        holds(!review.settle(first.id, .missing) && !review.takeOut(first.id))
        expectEqual(review, after)
    }

    // A refused reply holds everything after it, the approval above all. Taken out, it's back in
    // the draft with its tick, and one more click sends the rest.
    @Test func anApprovalNeverPassesARefusedReply() throws {
        let pr = try ReviewData.pr()
        for refused in ["reply t1", "resolve t1", "reply t2", "resolve t3"] {
            var world = try World(try open(.approve(try shown(look())), whole: false), pr)
            world.refuses = refused
            for _ in 1...3 { try click(&world) }
            #expect(!world.written.contains("review") && !world.written.contains(refused))
            var review = try world.review()
            guard case .notSent(let next)? = review.submission?.next else {
                Issue.record("\(refused) isn't what's next.")
                continue
            }
            #expect(name(next) == refused && next.reason == "No.")
            expectEqual(review.submissionCount?.notConfirmed, false)
            let draft = review.draft
            holds(review.takeOut(next.id) && review.draft == draft)
            try world.save(review, pr)
            try click(&world)
            let end = try world.review()
            #expect(world.written.last == "review" && end.submission?.next == .done)
            let left = ["reply t1": ["It does now."], "reply t2": ["Rename this first."]]
            expectEqual(end.draft.replies.map(\.text), left[refused] ?? [])
            // The resolve of a reply that was taken out hasn't gone either.
            if refused == "reply t1" { #expect(!world.written.contains("resolve t1")) }
        }
    }

    // What the list holds is locked, and what you do beside it goes with the next one. Something
    // that changed all the same isn't what went, so it stays.
    @Test func whatGoesIsWhatLeavesTheDraft() throws {
        var review = try open(.comment, whole: false)
        let draft = review.draft
        #expect(review.held.items.contains(draft.comments[0].id) && review.held.summary)
        #expect(!review.held.items.contains(draft.comments[1].id))
        expectEqual(review.held.conversations.count, 3)
        review.draft.comments[0].text = "Use `<=`."
        review.draft.comments.append(try note("Later"))
        review.draft.replies[1].text = "Changed"
        while case .notSent(let next)? = review.submission?.next {
            holds(review.willSend(next.id, before: [], at: Rows.now))
            holds(review.settle(next.id, .there("x")))
        }
        // What you change while it goes is still yours to send.
        expectEqual(review.draft.comments.map(\.text), ["Use `<=`.", "Not done", "Later"])
        expectEqual(review.draft.replies.map(\.text), ["Changed"])
        #expect(!review.isSpent)
        review.draft = ReviewDraft()
        #expect(review.isSpent)
    }

    // MARK: - In doubt

    // GitHub has other words than the ones that went. With its ID they went as this review, so they
    // leave the draft and stay as earlier text, and the rest waits until you've looked. Without one
    // everything stays until you say which it is.
    // What the sheet shows is what goes, so it has the side and all of the lines.
    @Test func aCommentSaysWhereItGoes() {
        func placed(_ side: DiffSide, from start: Int? = nil) -> String {
            DraftComment(path: "src/a.swift", line: 12, side: side, startLine: start, body: "Why?")
                .placed
        }
        expectEqual(placed(.right), "src/a.swift line 12\nWhy?")
        expectEqual(placed(.left), "src/a.swift old line 12\nWhy?")
        expectEqual(placed(.right, from: 8), "src/a.swift lines 8 to 12\nWhy?")
        expectEqual(placed(.left, from: 8), "src/a.swift old lines 8 to 12\nWhy?")
    }

    @Test func otherWordsOnGitHubLoseNothing() throws {
        var review = try open(.comment)
        while case .notSent(let next)? = review.submission?.next, next.kind != "review" {
            holds(review.willSend(next.id, before: [], at: Rows.now))
            holds(review.settle(next.id, .there("x")))
        }
        guard case .notSent(let sent)? = review.submission?.next else {
            Issue.record("The review isn't next.")
            return
        }
        holds(review.willSend(sent.id, before: [], at: Rows.now))
        let texts = ["Two points.", "src/a.swift line 12\nUse `<`."]

        var unclear = review
        holds(unclear.settle(sent.id, .differs(nil)) && unclear.draft == review.draft)
        expectEqual(unclear.submissionCount?.notConfirmed, true)
        // On your word it goes again as it was, and so it does once what looked like it has gone.
        var again = unclear
        holds(again.isNotThere(sent.id) && again.draft == review.draft && again.earlier.isEmpty)
        guard case .notSent? = again.submission?.next else {
            Issue.record("The review can't go again.")
            return
        }
        var gone = unclear
        holds(gone.settle(sent.id, .missing) && gone == again)
        var found = unclear
        holds(found.settle(sent.id, .there("r1")) && found.earlier.isEmpty)
        holds(unclear.isThere(sent.id) && unclear.earlier == texts)
        expectEqual(unclear.draft.comments.map(\.text), ["Not done"])

        holds(review.settle(sent.id, .there("r1")))
        holds(!review.settle(sent.id, .differs("r2")))
        holds(review.settle(sent.id, .differs("r1")) && review.earlier == texts)
        expectEqual(
            review.submissionCount, SubmissionCount(sent: 6, notConfirmed: false, notSent: 1))
        holds(review.isThere(sent.id) && review.earlier == texts)
        guard case .notSent(let last)? = review.submission?.next else {
            Issue.record("The request isn't next.")
            return
        }
        expectEqual(last.kind, "request")
    }

    // What you dismissed in a result isn't worth keeping once your review of that commit went. A
    // result about another commit isn't what you reviewed.
    @Test func aReviewOfYourDraftIsOfTheResultToo() throws {
        var review = SavedReview()
        review.draft.comments = [try note("Use `<`.")]
        for commit in [headHex, ReviewData.oldHex] {
            let bug = ReviewData.finding(.bug, line: 4, body: "Off by one.", onDiff: true)
            var run = ReviewRun(
                ReviewOutcome(
                    recommendation: .comment, reason: "Why.", note: "", summary: "",
                    findings: [bug]),
                id: commit, commit: try ReviewData.commit(commit), at: Rows.at(-5), diff: "")
            run.findings[0].state = .dismissed
            review.keep(run)
        }
        let only = try list(review.draft, .comment).get()
        holds(review.start(only))
        guard case .notSent(let next)? = review.submission?.next else { return }
        holds(review.willSend(next.id, before: [], at: Rows.now))
        #expect(!review.runs.contains { $0.isSpent })
        holds(review.settle(next.id, .there("r1")))
        #expect(review.runs.map(\.sent) == [true, false] && review.runs[0].isSpent)
    }

    // "It isn't there" is believed after two whole reads half a minute apart, the first no sooner
    // than that after the write. A read that failed in between starts it again.
    @Test func onlyTwoWholeReadsSayItIsNotThere() throws {
        var review = try open(.comment, whole: false)
        guard case .notSent(let next)? = review.submission?.next else { return }
        holds(review.willSend(next.id, before: [], at: Rows.now))
        let sent = try #require(review.submission?.operations.first)
        func outcomes(_ reads: [(Double, SubmissionSight)]) -> [SubmissionOutcome?] {
            var empty = EmptyReads()
            return reads.map {
                empty.outcome(of: $0.1, for: sent, at: Rows.now.addingTimeInterval($0.0))
            }
        }
        expectEqual(
            outcomes([(1, .missing), (30, .missing), (59, .missing), (60, .missing)]),
            [nil, nil, nil, .missing])
        expectEqual(
            outcomes([(30, .missing), (50, .notKnown), (61, .missing), (91, .missing)]),
            [nil, nil, nil, .missing])
        expectEqual(outcomes([(1, .there("c1"))]), [.there("c1")])
        // Something else of yours there doesn't say it sooner, as yours may only be late.
        expectEqual(outcomes([(1, .changed), (30, .changed), (59, .changed)]), [nil, nil, nil])
        expectEqual(outcomes([(30, .changed), (60, .changed)]), [nil, .differs(nil)])
        expectEqual(outcomes([(30, .missing), (60, .changed)]), [nil, .differs(nil)])
        expectEqual(outcomes([(30, .changed), (60, .missing)]), [nil, .missing])
        // A resolve can go twice without harm, so one read is enough.
        let resolve = try #require(review.submission?.operations.first { $0.kind == "resolve" })
        var empty = EmptyReads()
        let outcome = empty.outcome(of: .missing, for: resolve, at: Rows.now)
        expectEqual(outcome, .missing)
    }

    // What one read of the conversation says of a reply with no answer.
    @Test func aReplyIsFoundByWhereItIsAndWhatWasThereBefore() throws {
        var review = try open(.comment, whole: false)
        guard case .notSent(let next)? = review.submission?.next else { return }
        holds(review.willSend(next.id, before: ["mine"], at: Rows.now))
        var sent = try #require(review.submission?.operations.first)
        typealias Comment = ConversationNow.Comment
        let mine = Comment(id: "mine", author: Rows.viewer, text: "It does now.")
        func sight(_ new: [Comment], whole: Bool = true, old: [Comment]? = nil) -> SubmissionSight {
            .reply(
                sent, by: "VIEWER-a",
                in: ConversationNow(
                    isResolved: false, comments: (old ?? [mine]) + new, isWhole: whole))
        }
        func comment(
            _ text: String, by author: String = Rows.viewer, visible: Bool? = true
        ) -> Comment {
            Comment(id: "new", author: author, text: text, isVisible: visible)
        }
        expectEqual(sight([comment("It does now.\r\n")]), .there("new"))
        expectEqual(sight([comment("It does now.", visible: false)]), .hidden("new"))
        expectEqual(sight([comment("It does now.", visible: nil)]), .notKnown)
        // The one from before isn't it, nor is somebody else's. A new one of yours with other words
        // can be, as GitHub may have changed them.
        expectEqual(sight([]), .missing)
        expectEqual(sight([comment("It does now.", by: "user-b")]), .missing)
        expectEqual(sight([comment("It did.")]), .changed)
        // A cut read has to reach what was there before.
        expectEqual(sight([], whole: false), .missing)
        expectEqual(sight([comment("X", by: "user-b")], whole: false, old: []), .notKnown)
        expectEqual(SubmissionSight.reply(sent, by: Rows.viewer, in: nil), .notKnown)
        // One in your pending review goes by its ID: shown later it's there, thrown away it's not.
        sent.githubID = "new"
        expectEqual(sight([comment("It does now.", visible: false)]), .hidden("new"))
        expectEqual(sight([comment("Edited since")]), .there("new"))
        #expect(sight([]) == .missing && sight([], whole: false) == .notKnown)
    }

    // You said the same there last week. That one is never taken for the new one, which hasn't been
    // tried, or everything after it would go with the answer missing.
    @Test func anOldReplyWithTheSameWordsIsNotIt() throws {
        var review = try open(.approve(try shown(look())), whole: false)
        guard case .notSent(let next)? = review.submission?.next else { return }
        func sight(_ operation: Submission.Operation?, _ ids: [String]) throws -> SubmissionSight {
            .reply(
                try #require(operation), by: Rows.viewer,
                in: ConversationNow(
                    isResolved: false,
                    comments: ids.map {
                        ConversationNow.Comment(id: $0, author: Rows.viewer, text: "It does now.")
                    }, isWhole: true))
        }
        try expectEqual(sight(next, ["old"]), .missing)
        let before = review
        holds(!review.settle(next.id, .there("old")) && !review.settle(next.id, .hidden("old")))
        expectEqual(review, before)
        holds(review.willSend(next.id, before: ["old"], at: Rows.now))
        let sent = review.submission?.operations.first
        try expectEqual(sight(sent, ["old"]), .missing)
        try expectEqual(sight(sent, ["old", "new"]), .there("new"))
    }

    // An older comment of yours that you edit to the same words is still the older one.
    @Test func anOlderCommentEditedToTheSameWordsIsNotIt() throws {
        var review = try open(.comment, whole: false)
        guard case .notSent(let next)? = review.submission?.next else { return }
        holds(review.willSend(next.id, before: ["old"], at: Rows.now))
        let sent = try #require(review.submission?.operations.first)
        func now(_ text: String) -> ConversationNow {
            ConversationNow(
                isResolved: false,
                comments: [ConversationNow.Comment(id: "old", author: Rows.viewer, text: text)],
                isWhole: true)
        }
        for text in ["Said before.", "It does now."] {
            expectEqual(SubmissionSight.reply(sent, by: Rows.viewer, in: now(text)), .missing)
        }
    }

    // It got no answer, two reads didn't have it, and then it turns up after all. The look before
    // the next try finds it, after a restart too, and a try that goes all the same doesn't take it
    // for an old one.
    @Test func aReplyThatTurnsUpLateGoesOnce() throws {
        let pr = try ReviewData.pr()
        var world = try World(try open(.approve(try shown(look())), whole: false), pr)
        var review = try world.review()
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: ["old"], at: Rows.now))
        holds(review.settle(first.id, .missing))
        try world.save(review, pr)
        review = try world.review()
        guard case .notSent(let again)? = review.submission?.next else {
            Issue.record("It isn't what's next.")
            return
        }
        #expect(again.id == first.id && again.before == ["old"] && again.sentAt == nil)
        let now = ConversationNow(
            isResolved: false,
            comments: ["old", "late"].map {
                ConversationNow.Comment(id: $0, author: Rows.viewer, text: "It does now.")
            }, isWhole: true)
        expectEqual(SubmissionSight.reply(again, by: Rows.viewer, in: now), .there("late"))
        var tried = review
        holds(tried.willSend(first.id, before: ["old", "late"], at: Rows.now))
        let sent = try #require(tried.submission?.operations.first)
        expectEqual(SubmissionSight.reply(sent, by: Rows.viewer, in: now), .there("late"))
        holds(review.settle(first.id, .there("late")))
        expectEqual(review.submission?.operations.first?.state, .confirmed)
        expectEqual(review.draft.replies.map(\.text), ["Rename this first."])
    }

    // Taken out and edited, it's another write. The first one can still turn up, and it isn't taken
    // for this one, but you get to see it.
    @Test func oneYouEditedSinceIsAnotherWrite() throws {
        var review = SavedReview()
        review.draft.replies = [try reply("t1", "Done.")]
        holds(review.start(try list(review.draft, nil).get()))
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: [], at: Rows.now))
        holds(review.settle(first.id, .missing) && review.takeOut(first.id))
        review.draft.replies[0].text = "Done, and tested."
        holds(review.start(try list(review.draft, nil).get()))
        guard case .notSent(let again)? = review.submission?.next else { return }
        let late = ConversationNow.Comment(id: "late", author: Rows.viewer, text: "Done.")
        let now = ConversationNow(isResolved: false, comments: [late], isWhole: true)
        expectEqual(SubmissionSight.reply(again, by: Rows.viewer, in: now), .changed)
        expectEqual(review.draft.replies.map(\.text), ["Done, and tested."])
    }

    // The same when you take it out after the two reads and submit it again, with a restart in
    // between: the look before the write finds the first one, and it goes once. Once it's there
    // nothing of the try is kept.
    @Test(arguments: [false, true]) func oneYouTookOutIsStillLookedFor(_ isReview: Bool) throws {
        let pr = try ReviewData.pr()
        let commit = try ReviewData.commit(headHex)
        var review = SavedReview()
        if isReview {
            review.draft.comments = [try note("Use `<`.")]
        } else {
            review.draft.replies = [try reply("t1", "Done.")]
        }
        let decision: SubmissionDecision? = isReview ? .comment : nil
        holds(review.start(try list(review.draft, decision).get()))
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: ["old"], at: Rows.now))
        holds(review.settle(first.id, .missing) && review.takeOut(first.id))
        #expect(review.submission == nil && review.tried.values.map(\.self) == [["old"]])

        review = try World(review, pr).review()
        holds(review.start(try list(review.draft, decision).get()))
        guard case .notSent(let again)? = review.submission?.next else {
            Issue.record("It isn't what's next.")
            return
        }
        #expect(again.id != first.id && again.before == ["old"])
        let sight: SubmissionSight
        if isReview {
            sight = .review(
                again, on: commit,
                in: ["old", "late"].map {
                    OwnReview(
                        id: $0, state: .commented, commit: headHex, body: "",
                        comments: [
                            OwnReview.Comment(path: "src/a.swift", line: 12, body: "Use `<`.")
                        ], isReply: false)
                }, limit: 20)
        } else {
            sight = .reply(
                again, by: Rows.viewer,
                in: ConversationNow(
                    isResolved: false,
                    comments: ["old", "late"].map {
                        ConversationNow.Comment(id: $0, author: Rows.viewer, text: "Done.")
                    }, isWhole: true))
        }
        expectEqual(sight, .there("late"))
        holds(review.settle(again.id, .there("late")))
        #expect(review.submission?.next == .done && review.tried.isEmpty && review.isSpent)
    }

    // What was there of yours says nothing about somebody else who signs in. Their own old review
    // with the same words would be taken for the new one, which then never went. Yours is still
    // looked for when you're back.
    @Test(arguments: [false, true]) func anotherAccountHasNoTriesOfYours(_ isReview: Bool) throws {
        var review = SavedReview()
        if isReview {
            review.draft.comments = [try note("Use `<`.")]
        } else {
            review.draft.replies = [try reply("t1", "Done.")]
        }
        let decision: SubmissionDecision? = isReview ? .comment : nil
        func start(_ account: String) throws -> Submission.Operation? {
            holds(review.start(try list(review.draft, decision, account: account).get()))
            guard case .notSent(let next)? = review.submission?.next else { return nil }
            return next
        }
        let first = try #require(try start(Rows.viewer))
        holds(review.willSend(first.id, before: ["old"], at: Rows.now))
        holds(review.settle(first.id, .missing) && review.takeOut(first.id))

        let other = try #require(try start("user-b"))
        #expect(other.before == nil)
        // With no try of theirs, nothing of theirs can be it.
        holds(!review.settle(other.id, .there("theirs")) && review.takeOut(other.id))
        // GitHub doesn't mind the case of a login.
        try expectEqual(#require(try start(Rows.viewer.uppercased())).before, ["old"])
    }

    // One that never went has nothing to be looked for.
    @Test func oneThatNeverWentLeavesNoTrace() throws {
        var review = try open(.comment, whole: false)
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.takeOut(first.id))
        #expect(review.tried.isEmpty)
    }

    // The reply has left the draft by then, so only the list can say what you'd seen there. A
    // question somebody asked since has to count as new after a restart too.
    @Test func whatYouHadSeenOutlastsARestart() throws {
        let pr = try ReviewData.pr()
        var review = try open(.comment, whole: false)
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: [], at: Rows.now))
        holds(review.settle(first.id, .there("mine")))
        let operations = try #require(try World(review, pr).review().submission?.operations)
        func minutes(_ time: Date) -> Int { Int(time.timeIntervalSince(Rows.now) / 60) }
        let seen = operations.compactMap { operation -> String? in
            switch operation.content {
            case .reply(let reply): "\(reply.conversation.text) \(minutes(reply.lastSeen))"
            case .resolve(let tick): "\(tick.conversation.text) \(minutes(tick.lastSeen))"
            default: nil
            }
        }
        expectEqual(seen, ["t1 -10", "t1 -5", "t2 -10", "t3 -5"])
    }

    // What one read of the conversation says to somebody who had seen it up to a moment. An edit
    // counts like a new comment, whoever made it, and so does a second comment from that very
    // second, until you've been shown it. The reply of this list is no news.
    @Test func whatIsNewSinceYouLooked() throws {
        let seen = Rows.at(-10)
        func comment(_ id: String, _ time: Date, edited: Date? = nil) throws -> PRComment {
            var comment = try Rows.comment(id, by: Rows.person("user-b"), at: time)
            comment.editedAt = edited
            return comment
        }
        func standing(
            _ comments: [PRComment], resolved: Bool? = false, cut: Bool = false,
            reply: String? = nil, shown: [String: Date] = [:]
        ) throws -> ConversationStanding {
            var thread = try Rows.thread("t1", by: Rows.person("user-b"), resolved: resolved)
            thread.comments = comments
            thread.commentsCut = cut
            return ConversationStanding(
                thread, lastSeen: seen, reply: try reply.map(ReviewData.node),
                shown: Dictionary(
                    uniqueKeysWithValues: try shown.map { (try ReviewData.node($0.key), $0.value) })
            )
        }
        let first = try comment("c1", Rows.at(-30))
        let last = try comment("c2", seen)
        try expectEqual(standing([first, last]), .open)
        try expectEqual(standing([first, last, comment("c3", Rows.at(-9))]), .newComment)
        // Edited since, the last one and one further back.
        try expectEqual(standing([first, comment("c2", seen, edited: Rows.at(-1))]), .newComment)
        let edited = try comment("c1", Rows.at(-30), edited: Rows.at(-1))
        try expectEqual(standing([edited, last]), .newComment)
        try expectEqual(standing([edited, last], shown: ["c1": Rows.at(-1)]), .open)
        try expectEqual(standing([edited, last], shown: ["c1": Rows.at(-2)]), .newComment)
        // An edit from before you looked was on the screen.
        try expectEqual(standing([comment("c1", Rows.at(-30), edited: seen)]), .open)
        // Two from the same second, a new one or an edit.
        let twin = try comment("c3", seen)
        try expectEqual(standing([first, last, twin]), .newComment)
        try expectEqual(standing([comment("c1", Rows.at(-30), edited: seen), last]), .newComment)
        try expectEqual(standing([first, last, twin], shown: ["c3": seen]), .open)
        // Your own answer from this list, but not a question after it.
        let mine = try comment("mine", Rows.at(-2))
        try expectEqual(standing([first, last, mine]), .newComment)
        try expectEqual(standing([first, last, mine], reply: "mine"), .open)
        try expectEqual(
            standing([first, last, mine, comment("c4", Rows.at(-1))], reply: "mine"),
            .newComment)
        try expectEqual(standing([first, last], resolved: true), .resolved)
        try expectEqual(standing([first, last], resolved: nil), .notKnown)
        try expectEqual(standing([first, last], cut: true), .notKnown)
    }

    // The three answers of GitHub that need their own case: a pending review that's there already
    // takes the reply in, the conversation was resolved meanwhile, and it's gone.
    @Test func theThreeSpecialAnswersOfGitHub() throws {
        var review = try open(.approve(try shown(look())), whole: false)
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: [], at: Rows.now))
        holds(review.settle(first.id, .hidden("c1")))
        #expect(review.submissionCount?.notConfirmed == true && review.draft.replies.count == 2)
        guard case .inDoubt(let hidden)? = review.submission?.next else {
            Issue.record("A reply nobody sees counts as sent.")
            return
        }
        holds(!review.willSend(hidden.id, before: [], at: Rows.now))
        holds(review.settle(first.id, .there("c1")) && review.draft.replies.count == 1)

        guard case .notSent(let resolve)? = review.submission?.next else { return }
        let list = try #require(review.submission)
        let (t1, t2) = (try ReviewData.node("t1"), try ReviewData.node("t2"))
        var now = try reading()
        // Resolved meanwhile: the resolve is done, and a reply waits for you.
        now.conversations[t1] = .resolved
        #expect(list.hold(now, of: try ReviewData.pr(), .next, look: nil) == nil)
        expectEqual(
            SubmissionSight.resolve(
                ConversationNow(isResolved: true, comments: [], isWhole: true)), .there(nil))
        expectEqual(SubmissionSight.resolve(nil), .notKnown)
        holds(review.settle(resolve.id, .there(nil)))
        for standing in [ConversationStanding.resolved, .newComment, .gone, .notKnown] {
            now.conversations[t2] = standing
            let hold = review.submission?.hold(
                now, of: try ReviewData.pr(), .next, look: try look())
            expectEqual(hold, .conversation(t2, standing))
        }
        now.conversations[t2] = nil
        expectEqual(
            review.submission?.hold(now, of: try ReviewData.pr(), .next, look: nil),
            .conversation(t2, .notKnown))
    }

    // Your answer is there and its resolve is next, and by then somebody has asked something new.
    // The conversation stays open for that, whatever is checked, and the approval waits too.
    @Test func aNewQuestionHoldsTheResolve() throws {
        let (pr, look) = (try ReviewData.pr(), try look())
        var review = try open(.approve(try shown(look)), whole: false)
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: [], at: Rows.now))
        holds(review.settle(first.id, .there("mine")))
        let left = try #require(try World(review, pr).review().submission)
        guard case .notSent(let next) = left.next else { return }
        expectEqual(next.kind, "resolve")
        let thread = try ReviewData.node("t1")
        var asked = try reading()
        asked.conversations[thread] = .newComment
        for scope in [Submission.CheckScope.everything, .next] {
            expectEqual(
                left.hold(asked, of: pr, scope, look: look), .conversation(thread, .newComment))
        }
        // A tick with no reply of yours is no different.
        let other = try ReviewData.node("t3")
        asked = try reading()
        asked.conversations[other] = .newComment
        expectEqual(
            left.hold(asked, of: pr, .everything, look: look), .conversation(other, .newComment))
    }

    // Bifrost stopped with one in doubt, and the pull request changed before you went on. Nothing
    // more goes until you've seen it. What doesn't name a commit can still go once you've taken the
    // review out, and all you wrote for that is in the draft.
    @Test func anInterruptedOneMeetsAChangedPullRequest() throws {
        let (pr, look) = (try ReviewData.pr(), try look())
        var review = try open(.approve(try shown(look)), whole: false)
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: [], at: Rows.now))
        review = try World(review, pr).review()
        let head = try ReviewData.commit(ReviewData.oldHex)
        guard case .inDoubt(let doubt)? = review.submission?.next else {
            Issue.record("It isn't in doubt.")
            return
        }
        holds(!review.willSend(doubt.id, before: [], at: Rows.now))
        holds(review.settle(doubt.id, .there("mine")))
        let changes: [(SubmissionHold, SubmissionReading)] = [
            (.newCommit(head), try reading { $0.headSHA = head }),
            (.targetChanged("basket-v2"), try reading { $0.target = "basket-v2" }),
            (.closed, try reading { $0.state = .merged }),
        ]
        for (hold, reading) in changes {
            expectEqual(review.submission?.hold(reading, of: pr, .everything, look: look), hold)
        }
        let whole = try draft()
        expectEqual(review.draft.comments.map(\.text), whole.comments.map(\.text))
        expectEqual(review.draft.summary, whole.summary)

        let last = try #require(review.submission?.operations.last)
        holds(last.kind == "review" && review.takeOut(last.id))
        #expect(
            review.submission?.hold(changes[0].1, of: pr, .everything, look: nil) == nil)
        while case .notSent(let next)? = review.submission?.next {
            holds(review.willSend(next.id, before: [], at: Rows.now))
            holds(review.settle(next.id, .there("x")))
        }
        #expect(review.submission?.next == .done && review.draft.replies.isEmpty)
        #expect(review.draft.comments.count == 2 && review.draft.summary == whole.summary)
        // On the new commit the comment has to be placed first.
        expectEqual(
            review.draft.notPlaced(on: head, base: try ReviewData.commit(baseHex)).count, 2)
    }

    // A reply goes again on your word once the reads have said it isn't there and you've seen the
    // comment that is. While it's only in doubt your word isn't enough.
    @Test func onlyYouCanSendAReplyInDoubtAgain() throws {
        var review = try open(.comment, whole: false)
        guard case .notSent(let first)? = review.submission?.next else { return }
        holds(review.willSend(first.id, before: [], at: Rows.now))
        holds(!review.isNotThere(first.id))
        holds(review.settle(first.id, .differs(nil)) && review.draft.replies.count == 2)
        holds(!review.willSend(first.id, before: [], at: Rows.now))
        holds(review.isNotThere(first.id))
        holds(review.willSend(first.id, before: [], at: Rows.now))
    }

    @Test func aReviewIsFoundByItsContent() throws {
        var review = SavedReview()
        review.draft.comments = [try note("Use `<`.")]
        let only = try list(review.draft, .comment).get()
        holds(review.start(only))
        guard case .notSent(let next)? = review.submission?.next else { return }
        holds(review.willSend(next.id, before: ["r0"], at: Rows.now))
        let sent = try #require(review.submission?.operations.first)
        let commit = try ReviewData.commit(headHex)
        func own(
            _ id: String, _ text: String, isReply: Bool = false, cut: Bool = false
        ) -> OwnReview {
            OwnReview(
                id: id, state: .commented, commit: headHex, body: "",
                comments: cut
                    ? nil : [OwnReview.Comment(path: "src/a.swift", line: 12, body: text)],
                isReply: isReply)
        }
        func sight(_ new: [OwnReview], old: Bool = true, limit: Int = 20) -> SubmissionSight {
            .review(
                sent, on: commit, in: (old ? [own("r0", "Use `<`.")] : []) + new, limit: limit)
        }
        expectEqual(sight([own("r1", "Use `<`.")]), .there("r1"))
        #expect(sight([own("r1", "Use `<`.", isReply: true)]) == .missing && sight([]) == .missing)
        expectEqual(sight([own("r1", "Other")]), .changed)
        expectEqual(sight([own("r1", "", cut: true)]), .notKnown)
        expectEqual(sight([own("r1", "A reply", isReply: true)], old: false, limit: 1), .notKnown)
        expectEqual(SubmissionSight.review(sent, on: commit, in: nil, limit: 20), .notKnown)
        // One from before that says the same isn't one that has never been tried.
        expectEqual(
            SubmissionSight.review(next, on: commit, in: [own("r0", "Use `<`.")], limit: 20),
            .missing)
    }

    // MARK: - What holds it

    // Everything that's left is checked before the first write, so nothing goes with an approval
    // that can't. After that a reply doesn't care about the commit any more.
    @Test func theFirstReadChecksAllOfIt() throws {
        let pr = try ReviewData.pr()
        let look = try look()
        var review = try open(.approve(try shown(look)), whole: false)
        let list = try #require(review.submission)
        let commit = try ReviewData.commit(ReviewData.oldHex)
        let pushed = try reading { $0.headSHA = commit }
        let pending = PendingDraft(id: try ReviewData.node("p1"), body: "", commit: nil)
        #expect(list.hold(try reading(), of: pr, .everything, look: look) == nil)
        expectEqual(list.hold(pushed, of: pr, .everything, look: look), .newCommit(commit))
        #expect(list.hold(pushed, of: pr, .next, look: look) == nil)
        expectEqual(list.hold(try reading(), of: pr, .everything, look: nil), .notLooked)
        let cases: [(SubmissionHold, SubmissionReading)] = [
            (.otherAccount, try reading { $0.account = "user-b" }),
            (.closed, try reading { $0.state = .merged }),
            (.otherPR, try reading { $0.url = "https://github.com/Owner-A/Repo-A/pull/8" }),
            (.pendingReview, try reading { $0.pending = pending }),
        ]
        for (hold, reading) in cases {
            expectEqual(list.hold(reading, of: pr, .everything, look: look), hold)
            expectEqual(list.hold(reading, of: pr, .next, look: look), hold)
        }
        // A push of this list goes on the head from before it, and the review on the one it made.
        // Only the author's own pull request takes one.
        review = try open(.comment)
        let whole = try #require(review.submission)
        let own = try reading { ($0.headSHA, $0.author) = (commit, Rows.viewer) }
        #expect(whole.hold(own, of: pr, .everything, look: nil) == nil)
        expectEqual(whole.hold(pushed, of: pr, .everything, look: nil), .notYours)
        let head = try ReviewData.commit(headHex)
        let later = try reading { $0.author = Rows.viewer }
        expectEqual(whole.hold(later, of: pr, .everything, look: nil), .newCommit(head))
    }

    // MARK: - The fixes

    // A reply about a fix can't go without it, and the fixes only go as the one commit they were
    // put together into on this head. Something in them that may be secret needs its own click.
    @Test func theFixesGoTogetherOrNotAtAll() throws {
        var draft = ReviewDraft()
        draft.replies = [try reply("t1", "Fixed.")]
        draft.replies[0].fix = try ReviewData.node("t1")
        try expectEqual(list(draft, nil), .failure(.fixNotIncluded(draft.replies[0].id)))
        draft.include(try fix("t1"))
        try expectEqual(list(draft, nil), .failure(.fixesNotReady))
        let first = try made(draft)
        let kinds = try list(draft, nil, push: first).get().operations.map(\.kind)
        expectEqual(kinds, ["fixes", "reply"])
        #expect(ReviewDraft(draft.json) == draft && draft.texts == ["Fixed.", "1 fix to push"])
        // Seen again after it was made again, it's another one.
        draft.include(DraftFix(id: try ReviewData.node("t1"), commit: first.push.from))
        expectEqual(draft.fixes.count, 1)
        try expectEqual(list(draft, nil, push: first), .failure(.fixesNotReady))

        var secret = try made(draft, mayHold: .token)
        try expectEqual(list(draft, nil, push: secret), .failure(.mayHold(.token)))
        secret.isAccepted = true
        try expectEqual(list(draft, nil, push: secret).get().operations.count, 2)
        // A comment on the lines from before the fix has no place on the new commit yet.
        let old = try note("Old", commit: ReviewData.oldHex)
        draft.comments = [old]
        try expectEqual(list(draft, .comment, push: made(draft)), .failure(.notPlaced([old.id])))
    }

    // GitHub made the commit itself, so the rest is about that one, in the same save. The fix
    // leaves the draft, and a reply that's still to go has nothing to wait for.
    @Test func theRestIsAboutTheCommitThatGotThere() throws {
        var review = try open(.comment)
        review.draft.replies[1].fix = try ReviewData.node("t1")
        guard case .notSent(let push)? = review.submission?.next else { return }
        expectEqual(review.held.fixes, [try ReviewData.node("t1")])
        holds(!review.takeOut(push.id) && !review.settle(push.id, .there(newTipHex)))
        holds(review.willSend(push.id, before: [], at: Rows.now))
        expectEqual(review.held.fixes.count, 1)
        holds(review.settle(push.id, .there(newTipHex)))
        let made = try ReviewData.commit(newTipHex)
        #expect(review.submission?.commit == made && review.held.fixes.isEmpty)
        expectEqual(review.submission?.operations.first?.push?.to, made)
        #expect(review.draft.fixes.isEmpty && review.draft.replies.allSatisfy { $0.fix == nil })
        guard case .notSent(let reply)? = review.submission?.next else {
            Issue.record("The reply isn't next.")
            return
        }
        expectEqual(reply.kind, "reply")

        // GitHub can still give the commit from before the push for a moment.
        let list = try #require(review.submission)
        let only = list.operations.filter { $0.kind != "reply" && $0.kind != "resolve" }
        var rest = list
        rest.operations = only
        let pr = try ReviewData.pr()
        let from = try ReviewData.commit(ReviewData.oldHex)
        let early = try reading { ($0.headSHA, $0.author) = (from, Rows.viewer) }
        expectEqual(rest.hold(early, of: pr, .next, look: nil), .notShown)
        let there = try reading { ($0.headSHA, $0.author) = (made, Rows.viewer) }
        #expect(rest.hold(there, of: pr, .next, look: nil) == nil)
    }

    // A push that was refused takes the whole list back to the draft, as nothing after it went.
    @Test func aRefusedPushOpensTheDraftAgain() throws {
        var review = try open(.comment)
        let draft = review.draft
        guard case .notSent(let push)? = review.submission?.next else { return }
        holds(review.willSend(push.id, before: [], at: Rows.now))
        holds(!review.putBack())
        holds(review.settle(push.id, .refused("No.")) && review.putBack())
        #expect(review.submission == nil && review.draft == draft)
        expectEqual(review.held, HeldBySubmission())
    }

    // Only a full list of who's been asked says anything about somebody who isn't in it.
    @Test func aRequestIsThereOnceEverybodyIsAsked() throws {
        let people = try ["b", "c"].map { AskedReviewer(login: $0, id: try ReviewData.node($0)) }
        expectEqual(SubmissionSight.request(people, in: nil), .notKnown)
        expectEqual(SubmissionSight.request(people, in: [people[0].id]), .missing)
        expectEqual(SubmissionSight.request(people, in: Set(people.map(\.id))), .there(nil))
    }

    // A review of yours the sheet didn't know may say the same, and one nobody read may be there.
    @Test func anotherReviewOfYoursHoldsIt() throws {
        let (pr, look, list) = (try ReviewData.pr(), try look(), try approval())
        let known = try reading(reviews: ["r0", "r7"])
        expectEqual(list.hold(known, of: pr, .next, look: look), .otherReview("r7"))
        expectEqual(
            list.hold(try reading(reviews: nil), of: pr, .next, look: look), .otherReview(nil))
        #expect(list.hold(try reading(reviews: []), of: pr, .next, look: look) == nil)
    }

    // The table of what an approval needs, one line for each row that the rules can answer. The
    // look is what's on the screen, and a restart or something that ended it leaves none.
    @Test func anApprovalNeedsALookThatStillHolds() throws {
        let (pr, list, look) = (try ReviewData.pr(), try approval(), try look())
        func hold(_ reading: SubmissionReading, _ look: FullBases?) -> SubmissionHold? {
            list.hold(reading, of: pr, .next, look: look)
        }
        #expect(hold(try reading(), look) == nil)
        // Never opened, a restart since, or it couldn't be shown.
        expectEqual(hold(try reading(), nil), .notLooked)
        // The target's another branch, and only the read knows. Then Bifrost has heard as well.
        let moved = try reading { $0.target = "basket-v2" }
        expectEqual(hold(moved, look), .targetChanged("basket-v2"))
        expectEqual(hold(try reading(), try self.look(target: "basket-v2")), .notLooked)
        // A new commit after the look.
        let old = try ReviewData.commit(ReviewData.oldHex)
        expectEqual(hold(try reading { $0.headSHA = old }, look), .newCommit(old))
        expectEqual(hold(try reading(), try self.look(head: ReviewData.oldHex)), .notLooked)
        // You've opened the comparison with another merge base since you chose to approve.
        let newer = try self.look(tip: newTipHex, bases: [ReviewData.oldHex])
        expectEqual(hold(try reading(tip: newTipHex), newer), .basesChanged)
        // More than one merge base.
        let several = try self.look(bases: [baseHex, ReviewData.oldHex])
        expectEqual(hold(try reading(), several), .severalBases)
        // The target only moved on: the same merge base goes, and nothing else does.
        func after(_ bases: FullBases?, onTop: Bool?) throws -> SubmissionHold? {
            hold(try reading(tip: newTipHex, bases: bases, isOnTop: onTop), look)
        }
        #expect(try after(try self.look(tip: newTipHex), onTop: true) == nil)
        try expectEqual(after(nil, onTop: true), .targetNotKnown)
        try expectEqual(after(try self.look(tip: newTipHex), onTop: nil), .targetNotKnown)
        try expectEqual(after(try self.look(tip: newTipHex), onTop: false), .targetRewritten)
        // Worked out for the tip before this one.
        try expectEqual(after(look, onTop: true), .targetNotKnown)
        let other = try self.look(tip: newTipHex, bases: [ReviewData.oldHex])
        try expectEqual(after(other, onTop: true), .basesChanged)
        var unread = try reading()
        unread.tip = nil
        expectEqual(hold(unread, look), .targetNotKnown)
        // The last read has another tip than the one that was looked at, or none.
        let later = try ReviewData.commit(newTipHex)
        expectEqual(hold(try reading { $0.tip = later }, look), .targetMoved)
        expectEqual(hold(try reading { $0.tip = nil }, look), .targetNotKnown)
        // CI turns red, starts again or can't be read.
        let checks: [(HeadChecks, PendingChecks, ApproveRefusal)] = [
            (HeadChecks(rollup: .failing, onHead: true), .none, .ciFailing),
            (HeadChecks(rollup: .running, onHead: true), .none, .ciRunning),
            (HeadChecks(rollup: .passed, onHead: true, testMerge: .none), .unread, .checksUnread),
            (HeadChecks(rollup: .passed, onHead: true, testMerge: .none), .running, .ciRunning),
        ]
        for (checks, toCome, refusal) in checks {
            let reading = try reading {
                $0.checks = checks
                $0.toCome = toCome
            }
            expectEqual(hold(reading, look), .approval(refusal))
        }
    }

    // Old lines are lines of the merge base, so a comment there needs the one it was written on, at
    // the click and right before the write. A comment on a new line doesn't mind.
    @Test func aCommentOnAnOldLineNeedsItsMergeBase() throws {
        let pr = try ReviewData.pr()
        var draft = ReviewDraft()
        draft.comments = [try note("Old", side: .left)]
        guard case .failure(let problem) = try list(draft, .comment, base: ReviewData.oldHex) else {
            Issue.record("A comment that isn't placed went along.")
            return
        }
        expectEqual(problem, .notPlaced([draft.comments[0].id]))
        let left = try list(draft, .comment).get()
        func hold(_ list: Submission, _ bases: FullBases?) throws -> SubmissionHold? {
            list.hold(
                try reading(tip: newTipHex, bases: bases), of: pr, .everything, look: nil)
        }
        #expect(try hold(left, try look(tip: newTipHex)) == nil)
        try expectEqual(hold(left, nil), .targetNotKnown)
        try expectEqual(hold(left, try look()), .targetNotKnown)
        let other = try look(tip: newTipHex, bases: [ReviewData.oldHex])
        try expectEqual(hold(left, other), .basesChanged)
        // Another target with the same merge base leaves the old lines where they were.
        let moved = try look(target: "basket-v2", tip: newTipHex)
        try expectEqual(hold(left, moved), .targetNotKnown)
        let changed = try reading(tip: newTipHex, bases: moved) { $0.target = "basket-v2" }
        #expect(left.hold(changed, of: pr, .everything, look: nil) == nil)
        // With another one, the old side of the comment is another version of the file.
        let elsewhere = try look(target: "basket-v2", tip: newTipHex, bases: [ReviewData.oldHex])
        let altered = try reading(tip: newTipHex, bases: elsewhere) { $0.target = "basket-v2" }
        expectEqual(left.hold(altered, of: pr, .everything, look: nil), .basesChanged)
        draft.comments = [try note("New")]
        #expect(try hold(try list(draft, .comment, base: ReviewData.oldHex).get(), nil) == nil)
        // With no comparison on the screen nothing says which lines the old ones are.
        draft.comments.append(try note("Old", side: .left))
        let blind = Submission.list(
            draft, .comment, on: try now(), mergeBases: [], account: Rows.viewer, isOwn: false,
            known: [], at: Rows.now, shows: { _ in true })
        expectEqual(blind, .failure(.notPlaced([draft.comments[1].id])))
    }

    // An approval that leaves out something this Bifrost can't read would say more than you know.
    @Test func aDraftWithMoreInItIsNotApproved() throws {
        let more = try #require(ReviewDraft(["comments": [["id": "later"]], "summary": "S"]))
        #expect(more.hasUnread)
        try expectEqual(list(more, .approve(try shown(look()))), .failure(.unread))
        try expectEqual(list(more, .comment).get().operations.count, 1)
        let field = try #require(ReviewDraft(["summary": "S", "labels": ["bug"]]))
        #expect(field.hasUnread)
        try expectEqual(list(field, .approve(try shown(look()))), .failure(.unread))
    }

    // Without a comparison a comment still goes, and with two merge bases so does Request changes.
    // They name the commit, so another target doesn't hold them either.
    @Test func aCommentNeedsNoLook() throws {
        let pr = try ReviewData.pr()
        for decision in [SubmissionDecision.comment, .requestChanges] {
            var draft = ReviewDraft()
            draft.summary = "S"
            let list = try list(draft, decision).get()
            var reading = try reading { $0.checks = HeadChecks(rollup: .failing, onHead: true) }
            reading.tip = nil
            #expect(list.hold(reading, of: pr, .everything, look: nil) == nil)
            reading.fresh.target = "basket-v2"
            #expect(list.hold(reading, of: pr, .everything, look: nil) == nil)
        }
    }

    // MARK: - The file

    // A list from a later Bifrost, or one that's out of order, sends nothing and keeps all it has.
    @Test func aListThisBifrostCannotReadSendsNothing() throws {
        let pr = try ReviewData.pr()
        func changed(_ change: (inout [JSONValue]) throws -> Void) throws -> SavedReview {
            var file = try #require(try open(.comment, whole: false).json(pr).object)
            var submission = try #require(file["submission"]?.object)
            var operations = try #require(submission["operations"]?.array)
            try change(&operations)
            submission["operations"] = .array(operations)
            file["submission"] = .object(submission)
            let data = try JSONEncoder().encode(JSONValue.object(file))
            guard case .review(let review) = SavedReview.read(data) else {
                throw World.Killed()
            }
            expectEqual(review.json(pr), .object(file))
            return review
        }
        func set(_ index: Int, _ name: String, _ value: JSONValue) -> (inout [JSONValue]) throws
            -> Void
        {
            { operations in
                var operation = try #require(operations[index].object)
                operation[name] = value
                operations[index] = .object(operation)
            }
        }
        let odd: [(inout [JSONValue]) throws -> Void] = [
            set(1, "kind", "file comment"), set(2, "state", "paused"), set(2, "state", "confirmed"),
            set(0, "content", ["conversation": "t1"]), { $0.swapAt(0, $0.count - 1) },
            { $0.append($0[0]) }, { $0.removeAll() },
        ]
        for change in odd {
            var review = try changed(change)
            #expect(review.submission?.next == .unreadable && review.submission?.isOpen == true)
            #expect(review.submissionCount?.notConfirmed == true && !review.isSpent)
            let before = review
            for operation in review.submission?.operations ?? [] {
                holds(!review.willSend(operation.id, before: [], at: Rows.now))
                holds(!review.takeOut(operation.id))
            }
            expectEqual(review, before)
        }
        let fine = try changed(set(1, "later", 5))
        #expect(fine.submission?.next != .unreadable)
    }

    // The review of a run, which an older build could send by itself, isn't a list, and no list
    // starts beside one that's open.
    @Test func theReviewOfARunIsNotAList() throws {
        var review = SavedReview()
        review.draft.summary = "S"
        review.send(
            Submission(
                SentReview(.comment, run: "r1", findings: [], body: "S", comments: []),
                account: Rows.viewer, commit: try ReviewData.commit(headHex), before: [],
                at: Rows.now))
        expectEqual(review.submission?.isOpen, true)
        expectEqual(review.submission?.next, .unreadable)
        expectEqual(
            review.submissionCount, SubmissionCount(sent: 0, notConfirmed: true, notSent: 0))
        var list = try list(review.draft, .comment).get()
        holds(!review.start(list))
        // And a list is never taken for one, not even with a single review.
        list.operations[0].state = .sent
        list.operations[0].sentAt = Rows.now
        #expect(list.review == nil && list.isOpen)
    }
}
