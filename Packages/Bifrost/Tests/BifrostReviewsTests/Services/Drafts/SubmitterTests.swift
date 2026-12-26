// Sending your draft (Submitter; docs/behaviour/reviews.md, "A submission") on a GitHub of the
// test's own, which keeps what it took. No test reaches GitHub, so they show what Bifrost does with
// an answer and not which one GitHub gives.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// Three conversations of the PR, your reviews on it, and what GitHub does with the next write of a
// kind: "push", "reply", "resolve", "review" or "request". It's also the branch the fixes go to,
// whose own rules are in FixJourneyTests.
@MainActor
private final class World: FixWork {
    struct Comment {
        var id: String
        var author = "user-b"
        var text = "Why?"
        var at = Rows.at(-60)
        var state = "SUBMITTED"
    }
    struct Thread {
        var comments: [Comment]
        var resolved = false
    }
    enum Answer { case refused, lostAndTaken, lostAndNotTaken, hidden }

    static let tip = String(repeating: "d", count: 40)

    private(set) var f: FlowFixture
    private(set) var submitter: Submitter
    let turns = PRTurns()
    var threads = ["t1", "t2", "t3"].reduce(into: [String: Thread]()) {
        $0[$1] = Thread(comments: [Comment(id: "\($1)-c1")])
    }
    var reviews: [OwnReview] = []
    var target = "main"
    var author = "user-a"
    // The head of the branch, and the commit GitHub makes of a push when it signs.
    var head: CommitID
    var signs: CommitID?
    // Somebody else pushes right before the next push gets there.
    var isBeaten = false
    // Why the rounds don't let the fixes go.
    var stopsFixes: String?
    // The conversations the last look at the fixes left out.
    var leftOut: Set<String>?
    // The people GitHub lists as asked for a review.
    var requested: Set<String> = []
    // Their latest decisions.
    var decided = ["U_b": "CHANGES_REQUESTED", "U_c": "CHANGES_REQUESTED"]
    // The commits whose cards went, and the people the rounds know were asked.
    private(set) var landed: [CommitID] = []
    private(set) var asked: [String] = []
    var tip = World.tip
    var checks = "SUCCESS"
    // Runs while Git looks at the target, which has only moved on.
    var onGit: () -> Void = {}
    // False once the target has another history.
    var isOnTop = true
    var next: [String: Answer] = [:]
    // The conversations GitHub doesn't read out.
    var unreadable: Set<String> = []
    // Bifrost quits while a write of this kind is on its way, and GitHub has it or not.
    var quitsAt: (kind: String, isTaken: Bool)?
    // How many more reads still give the head from before the push.
    var oldReads = 0
    // Runs once GitHub has a write.
    var onTaken: (String) -> Void = { _ in }
    // Everything GitHub took, in order.
    private(set) var taken: [String] = []
    // The file of the PR as the quit left it. From then on the Bifrost before it reaches nothing.
    private var left: Data?

    // Whether fixes may be pushed, for the submitters made from now on.
    var sendsFixes = true

    init(sends: Bool = true, sendsFixes: Bool = true) async throws {
        self.sendsFixes = sendsFixes
        f = try await FlowFixture()
        head = f.head
        submitter = Submitter(
            sends: false, sendsFixes: false,
                files: f.store.files, github: f.client, writes: f.writes, turns: turns,
            pause: {})
        connect(sends: sends)
    }

    private func made(_ f: FlowFixture, sends: Bool) -> Submitter {
        Submitter(
            sends: sends, sendsFixes: sendsFixes,
                files: f.store.files, github: f.client, writes: f.writes, turns: turns,
            target: { [unowned self] now, _ in
                onGit()
                guard let base = try? ReviewData.commit(ReviewData.baseHex) else { return nil }
                return TargetNow(
                    bases: FullBases(
                        head: now.head, tip: now.tip,
                        base: ReviewedBase(branch: now.target, mergeBases: [base])),
                    isOnTop: isOnTop)
            },
            pause: {}, ended: { [polls = f.polls] in polls.record(true) },
            log: .lines(f.lines),
            now: { [wall = f.wall] in wall.now })
    }

    // Bifrost starts again, on the file as the quit left it.
    func restart() async throws {
        let time = f.wall.now
        await ended(f.store.close())
        if let left { try left.write(to: f.layout.reviewFile(f.pr)) }
        left = nil
        f = try await FlowFixture(earlier: f.folder)
        f.wall.now = time
        connect(sends: true)
    }

    private func connect(sends: Bool) {
        submitter = made(f, sends: sends)
        submitter.fixes = self
        f.github.onQuery = { [unowned self] in answer($0) }
        f.github.onWrite = { [unowned self] in take($0) }
    }

    private func answer(_ query: GitHubQuery) -> Result<Data, GitHubError>? {
        if left != nil { return .failure(.timedOut) }
        switch query.name {
        case SubmissionQueries.conversationName:
            guard case .string(let id)? = query.variables["id"], !unreadable.contains(id) else {
                return .failure(.timedOut)
            }
            guard let thread = threads[id] else {
                return .success(
                    Data(#"{"data":{"node":null},"errors":[{"type":"NOT_FOUND"}]}"#.utf8))
            }
            let comments: [JSONValue] = thread.comments.map {
                [
                    "id": .string($0.id), "databaseId": 1,
                    "author": ["login": .string($0.author), "__typename": "User"],
                    "authorAssociation": "MEMBER", "body": .string($0.text),
                    "createdAt": .string($0.at.formatted(.iso8601)), "lastEditedAt": .null,
                    "url": .null, "state": .string($0.state),
                ]
            }
            return .success(
                DraftAnswers.json([
                    "data": [
                        "node": [
                            "id": .string(id), "isResolved": .bool(thread.resolved),
                            "comments": [
                                "totalCount": .int(comments.count), "nodes": .array(comments),
                            ],
                        ]
                    ]
                ]))
        case SubmissionQueries.tipName:
            return .success(
                DraftAnswers.json([
                    "data": [
                        "repository": [
                            "pullRequest": ["baseRef": ["target": ["oid": .string(tip)]]]
                        ]
                    ]
                ]))
        case SubmissionQueries.requestedName:
            let nodes: [JSONValue] = requested.sorted().map {
                ["requestedReviewer": ["__typename": "User", "id": .string($0)]]
            }
            let decisions: [JSONValue] = decided.map {
                [
                    "state": .string($0.value),
                    "author": ["__typename": "User", "id": .string($0.key)],
                ]
            }
            return .success(
                DraftAnswers.json([
                    "data": [
                        "repository": [
                            "pullRequest": [
                                "reviewRequests": [
                                    "totalCount": .int(nodes.count), "nodes": .array(nodes),
                                ],
                                "latestOpinionatedReviews": [
                                    "totalCount": .int(decisions.count),
                                    "nodes": .array(decisions),
                                ],
                            ]
                        ]
                    ]
                ]))
        case DraftQueries.ownReviewsName: return .success(DraftAnswers.ownReviews(reviews))
        case DraftQueries.freshName:
            defer { oldReads = max(0, oldReads - 1) }
            return .success(
                DraftAnswers.fresh(
                    f.pr, author: author, head: oldReads > 0 ? f.head : head, target: target,
                    tip: tip, ci: checks, own: reviews.map(\.id)))
        default: return nil
        }
    }

    private func take(_ write: GitHubWrite) {
        let kind: String
        let name: String
        switch write {
        case .replyToThread(let thread, _): (kind, name) = ("reply", "reply \(thread.text)")
        case .resolveThread(let thread): (kind, name) = ("resolve", "resolve \(thread.text)")
        case .requestReviews(_, let users):
            (kind, name) = ("request", "request \(users.map(\.text).joined(separator: " "))")
        default: (kind, name) = ("review", "review")
        }
        let key = FakeGitHub.key(write)
        let answer = answer(to: kind)
        if answer == .refused || answer == .lostAndNotTaken {
            f.github.answers[key] = .failure(answer == .refused ? .refused("No.") : .timedOut)
            return
        }
        taken.append(name)
        // GitHub's clock isn't the Mac's.
        let submitted = f.wall.now - 2
        defer { onTaken(name) }
        let id = "new-\(taken.count)"
        let data: JSONValue
        switch write {
        case .replyToThread(let thread, let body):
            let state = answer == .hidden ? "PENDING" : "SUBMITTED"
            threads[thread.text]?.comments.append(
                Comment(
                    id: id, author: Rows.viewer, text: body, at: f.wall.now, state: state))
            // GitHub makes a review of its own for each reply.
            reviews.append(
                OwnReview(
                    id: "r-\(id)", state: .commented, commit: f.head.hex, body: "",
                    comments: [.init(path: "src/a.swift", line: 1, body: body)], isReply: true))
            data = ["comment": ["id": .string(id), "state": .string(state)]]
        case .resolveThread(let thread):
            threads[thread.text]?.resolved = true
            data = ["thread": ["id": .string(thread.text), "isResolved": true]]
        case .requestReviews(_, let users):
            requested.formUnion(users.map(\.text))
            data = ["pullRequest": ["id": "PR_node7"]]
        default:
            if let review = DraftAnswers.saved(write, id: id, at: submitted) {
                reviews.append(review)
            }
            data = [
                "pullRequestReview": [
                    "id": .string(id), "state": "X",
                    "submittedAt": .string(submitted.formatted(.iso8601)),
                ]
            ]
        }
        f.github.answers[key] =
            answer == .lostAndTaken
            ? .failure(.timedOut)
            : .success(DraftAnswers.json(["data": .object([write.mutation ?? "": data])]))
    }

    // What becomes of the next write of the kind, and the quit in the middle of it.
    private func answer(to kind: String) -> Answer? {
        guard let quit = quitsAt, quit.kind == kind else { return next.removeValue(forKey: kind) }
        quitsAt = nil
        left = try? Data(contentsOf: f.layout.reviewFile(f.pr))
        return quit.isTaken ? .lostAndTaken : .lostAndNotTaken
    }

    // MARK: - The branch

    func putTogether(
        _ fixes: [DraftFix], on head: CommitID, of pr: PRKey
    ) async -> Result<MadeFixes, FixProblem> { .failure(.notRead) }

    func refusal(
        of push: SentPush, on pr: PRKey, checked: Set<NodeID>, shown: [NodeID: Date]
    ) async -> String? {
        leftOut = Set(checked.map(\.text))
        return stopsFixes
    }

    func push(
        _ push: SentPush, on pr: PRKey, sends: Bool
    ) async throws(PushRefusal) -> CommitID {
        if left != nil { throw .git("It has quit.") }
        let made = signs ?? push.to
        if head == made { return made }
        guard sends else { throw .unknown("") }
        if isBeaten { head = tipCommit }
        if head != push.from { throw .moved }
        let answer = answer(to: "push")
        if answer == .refused { throw .refused("protected") }
        if answer == .lostAndNotTaken { throw .unknown("no answer") }
        head = made
        taken.append("push")
        onTaken("push")
        if answer == .lostAndTaken { throw .unknown("no answer") }
        return made
    }

    func landed(_ push: SentPush, on pr: PRKey) async {
        if left == nil, landed.last != push.to { landed.append(push.to) }
    }

    func asked(_ people: [AskedReviewer], for commit: CommitID, on pr: PRKey) async {
        if left != nil { return }
        asked += people.map(\.login)
        await f.store.asked(people, for: commit, on: pr)
    }

    func askedAlready(for commit: CommitID, on pr: PRKey) -> Set<String> {
        f.store.askedAlready(for: commit, on: pr)
    }

    private var tipCommit: CommitID { (try? ReviewData.commit(Self.tip)) ?? f.head }

    // MARK: - The person

    var pr: PRKey { f.pr }
    var saved: SavedReview { f.store.files[f.pr] }
    var stop: SubmissionStop? { submitter.stop(f.pr) }
    var states: [Submission.Operation.State] { saved.submission?.operations.map(\.state) ?? [] }

    // The comparison of the PR with main that's on the screen.
    func look(target: String = "main") throws -> ComparisonShown {
        let bases = FullBases(
            head: f.head, tip: try ReviewData.commit(Self.tip),
            base: ReviewedBase(
                branch: target, mergeBases: [try ReviewData.commit(ReviewData.baseHex)]))
        return try #require(
            ComparisonShown(
                Comparison(scope: .all, bases: bases, files: [], says: .all, target: .same)))
    }

    // A reply with its resolve, a reply, a comment and a summary, all finished.
    func write() async throws {
        func reply(_ id: String, _ text: String) throws -> DraftReply {
            DraftReply(
                conversation: try ReviewData.node(id), lastSeen: Rows.at(-60), text: text,
                finished: true)
        }
        var draft = ReviewDraft()
        draft.replies = [try reply("t1", "It does now."), try reply("t2", "Rename this first.")]
        draft.resolves = [
            ResolveTick(conversation: try ReviewData.node("t1"), lastSeen: Rows.at(-60))
        ]
        draft.comments = [
            DraftNote(
                anchor: Anchor(
                    commit: f.head, base: try ReviewData.commit(ReviewData.baseHex),
                    place: FindingPlace(
                        path: "src/a.swift", line: 12, side: .right, startLine: nil),
                    text: "let two = 3"),
                text: "Use `<`.", finished: true)
        ]
        draft.summary = "Two points."
        #expect(await f.store.files.save(pr) { $0.draft = draft })
    }

    func list(_ decision: SubmissionDecision?, target: String = "main") throws -> Submission {
        try Submission.list(
            saved.draft, decision,
            on: PRNow(
                key: pr, head: f.head, target: target, tip: try ReviewData.commit(Self.tip)),
            mergeBases: [try ReviewData.commit(ReviewData.baseHex)], account: Rows.viewer,
            isOwn: false, known: reviews.filter { !$0.isReply }.map(\.id), at: f.wall.now,
            shows: { _ in true }
        ).get()
    }

    // One click on Submit, or on Post remaining when there's a list.
    func click(_ decision: SubmissionDecision? = .comment, _ target: String = "main") async throws {
        let look: ComparisonShown? =
            if case .approve(let shown)? = decision { shown } else { nil }
        if saved.submission?.isOpen == true {
            await submitter.postRemaining(pr, look: look, click: UserClick())
        } else {
            await submitter.submit(
                try list(decision, target: target), for: pr, look: look, click: UserClick())
        }
    }

    // The reads after the next polls, which can say by then that something isn't there.
    func checkLater() async {
        for _ in 1...3 {
            f.wall.now += 31
            await submitter.checkAll()
        }
    }

    // Your last review as "since your review" needs it, at GitHub's time.
    func reviewed() throws -> ReviewedVersion {
        ReviewedVersion(
            commit: f.head,
            base: ReviewedBase(
                branch: "main", mergeBases: [try ReviewData.commit(ReviewData.baseHex)]),
            at: Rows.now - 2)
    }

    // The answer to a reviewer of your own PR: a fix, the reply about it with its resolve, another
    // reply, and one or two people to look again.
    func writeOwn(summary: String = "") async throws {
        author = Rows.viewer
        try await write()
        let owner = try ReviewData.node("t1")
        let fix = DraftFix(id: owner, commit: try ReviewData.commit(ReviewData.oldHex))
        #expect(
            await f.store.files.save(pr) {
                $0.draft.comments = []
                $0.draft.summary = summary
                $0.draft.include(fix)
                $0.draft.replies[0].fix = owner
            })
    }

    func clickOwn(_ people: [String] = ["U_b"]) async throws {
        if saved.submission?.isOpen == true { return try await click() }
        let draft = saved.draft
        let push = SentPush(
            from: head, to: try ReviewData.commit(Self.fixed),
            fixes: draft.fixes.map {
                SentFix(id: $0.id, commit: $0.commit, name: "fix: two", paths: ["src/a.swift"])
            },
            message: "fix: two", paths: ["src/a.swift"], isSigned: signs != nil)
        let list = try Submission.list(
            draft, draft.summary.isEmpty ? nil : .comment,
            on: PRNow(key: pr, head: head, target: target, tip: tipCommit),
            mergeBases: [try ReviewData.commit(ReviewData.baseHex)], account: Rows.viewer,
            isOwn: true, known: [],
            fixes: MadeFixes(draft: draft.fixes, push: push, mayHold: nil),
            request: try people.map { AskedReviewer(login: $0, id: try ReviewData.node($0)) },
            at: f.wall.now, shows: { _ in true }
        ).get()
        await submitter.submit(list, for: pr, click: UserClick())
    }

    static let fixed = String(repeating: "f", count: 40)

    func end() async { await f.end() }
}

private let all = ["reply t1", "resolve t1", "reply t2", "review"]
private let own = ["push", "reply t1", "resolve t1", "reply t2", "request U_b"]

@MainActor
@Suite("Sending your draft", .testTimeLimit)
struct SubmitterTests {
    // A note stays with you, whatever goes and whatever it's about.
    @Test func aPrivateNoteIsInNoWrite() async throws {
        let world = try await World()
        try await world.write()
        let secret = "PRIVATE-NOTE-9b2d"
        let anchor = try #require(world.saved.draft.comments.first?.anchor)
        let notes = [
            PrivateNote(anchor: anchor, text: secret), PrivateNote(anchor: nil, text: secret),
        ]
        #expect(await world.f.store.files.save(world.pr) { $0.notes = notes })
        #expect(!"\(try world.list(.comment))".contains(secret))
        try await world.click(.comment)
        #expect(world.taken == all && world.stop == nil)
        #expect(!"\(world.f.github.calls)".contains(secret))
        #expect("\(world.f.github.calls)".contains("Use `<`."))
        #expect(world.saved.notes == notes && world.saved.draft.isSpent)
        await world.end()
    }

    @Test func oneClickSendsAllOfItInOrder() async throws {
        let world = try await World()
        try await world.write()
        let marked = Recorder<ReviewVerdict>()
        let request = try Rows.pull("Owner-A/Repo-A#7")
        world.f.writes.requested = { _ in request }
        world.f.writes.confirmedReview = { _, review in marked.record(review.verdict) }
        try await world.click(.approve(try world.look()))
        #expect(world.taken == all && world.stop == nil)
        #expect(world.saved.draft.isSpent && world.saved.submissionCount == nil)
        expectEqual(marked.values, [.approve])
        expectEqual(world.saved.lastReview, (try world.reviewed()))
        // Post remaining has nothing left to do.
        await world.submitter.postRemaining(world.pr, click: UserClick())
        expectEqual(world.taken, all)
        await world.end()
    }

    // A quit while a write is on its way, once for each kind, with GitHub having it and not.
    // Nothing goes by itself after the start, nor with a click while it's in doubt. Two looks
    // settle it, one more click sends the rest, and GitHub has each thing once.
    @Test(arguments: ["reply", "resolve", "review"], [true, false])
    func aQuitInTheMiddleSendsNothingTwice(_ kind: String, _ isTaken: Bool) async throws {
        let world = try await World()
        try await world.write()
        world.quitsAt = (kind, isTaken)
        try await world.click()
        let before = world.taken
        try await world.restart()
        expectEqual(world.stop, .notConfirmed)
        expectEqual(world.saved.submissionCount?.notConfirmed, true)
        try await world.click()
        #expect(world.taken == before && world.stop == .notConfirmed)

        await world.checkLater()
        #expect(world.taken == before && world.saved.submissionCount?.notConfirmed != true)
        if !world.saved.draft.isSpent { try await world.click() }
        #expect(world.taken == all && world.stop == nil && world.saved.draft.isSpent)
        expectEqual(world.saved.lastReview?.base, (try world.reviewed()).base)
        await world.end()
    }

    // The second click comes while the first one reads.
    @Test func twoClicksSendOnce() async throws {
        let world = try await World()
        try await world.write()
        let second = Recorder<Bool>()
        world.f.github.onRead = { [unowned world] _ in
            guard second.values.isEmpty else { return }
            second.record(true)
            await world.submitter.postRemaining(world.pr, click: UserClick())
        }
        try await world.click()
        #expect(world.taken == all && second.values == [true])
        await world.end()
    }

    // GitHub refused a reply that's been tried, so the next try looks for it first, and a look that
    // says nothing holds it.
    @Test func notKnownHoldsAnotherTry() async throws {
        let world = try await World()
        try await world.write()
        world.next["reply"] = .refused
        try await world.click()
        #expect(world.taken.isEmpty && world.stop == .refused("GitHub refused the request: No."))
        // Nothing went, so the draft is open again.
        #expect(world.saved.submission == nil && world.saved.draft.replies.count == 2)
        world.unreadable = ["t1"]
        try await world.click()
        #expect(world.taken.isEmpty && world.stop == .readFailed(.timedOut))
        world.unreadable = []
        // It got there after all, or somebody typed the same on github.com meanwhile.
        world.threads["t1"]?.comments.append(
            World.Comment(id: "late", author: Rows.viewer, text: "It does now.", at: Rows.now))
        try await world.click()
        #expect(world.taken == ["resolve t1", "reply t2", "review"] && world.stop == nil)
        await world.end()
    }

    // A refused reply holds the approval, and what went stays out of the draft.
    @Test func anApprovalWaitsForTheReplies() async throws {
        let world = try await World()
        try await world.write()
        let look = try world.look()
        world.onTaken = { [unowned world] in
            if $0 == "resolve t1" { world.next["reply"] = .refused }
        }
        try await world.click(.approve(look))
        expectEqual(world.taken, ["reply t1", "resolve t1"])
        expectEqual(world.saved.submissionCount?.text, "2 sent · 2 not sent")
        expectEqual(world.saved.draft.replies.map(\.text), ["Rename this first."])
        try await world.click(.approve(look))
        #expect(world.taken == all && world.stop == nil)
        await world.end()
    }

    // The decision is on the disk and the look isn't, so after a restart nothing of a list with an
    // approval goes without a new look, nor with one at another target.
    @Test func approveIsAskedAgain() async throws {
        let world = try await World()
        try await world.write()
        world.quitsAt = ("resolve", true)
        try await world.click(.approve(try world.look()))
        try await world.restart()
        await world.submitter.check(world.pr)
        await world.submitter.postRemaining(world.pr, click: UserClick())
        expectEqual(world.stop, .held(.notLooked))
        world.target = "basket-v2"
        await world.submitter.postRemaining(
            world.pr, look: try world.look(), click: UserClick())
        expectEqual(world.stop, .held(.targetChanged("basket-v2")))
        // Back in the draft, it goes with a new decision.
        world.submitter.putBack(world.pr)
        #expect(world.saved.submissionCount == nil && world.saved.draft.summary == "Two points.")
        expectEqual(world.saved.draft.replies.map(\.text), ["Rename this first."])
        try await world.click(.approve(try world.look(target: "basket-v2")), "basket-v2")
        #expect(world.taken == all && world.stop == nil)
        await world.end()
    }

    // The comparison was of another target, so nothing goes, and the draft's as it was.
    @Test func anotherTargetStopsTheApprovalBeforeAnythingGoes() async throws {
        let world = try await World()
        try await world.write()
        let draft = world.saved.draft
        world.target = "basket-v2"
        try await world.click(.approve(try world.look()))
        #expect(world.stop == .held(.targetChanged("basket-v2")) && world.taken.isEmpty)
        #expect(world.saved.submission == nil && world.saved.draft == draft)
        await world.end()
    }

    // What you'd seen comes from the file, so a question that came since holds the reply after a
    // restart too. Once you've been shown it, it goes.
    @Test func aQuestionSinceYouWroteHoldsTheReply() async throws {
        let world = try await World()
        try await world.write()
        world.threads["t1"]?.comments.append(World.Comment(id: "q", at: Rows.at(-1)))
        try await world.restart()
        try await world.click()
        let thread = try ReviewData.node("t1")
        #expect(world.stop == .held(.conversation(thread, .newComment)) && world.taken.isEmpty)
        expectEqual(world.submitter.conversations[world.pr]?.comments.last?.id.text, "q")
        world.submitter.keep(world.pr)
        // Resolved since, which you haven't been shown.
        world.threads["t2"]?.resolved = true
        try await world.click()
        let other = try ReviewData.node("t2")
        #expect(world.stop == .held(.conversation(other, .resolved)) && world.taken.isEmpty)
        world.submitter.keep(world.pr)
        try await world.click()
        #expect(world.taken == all && world.stop == nil)
        await world.end()
    }

    // A reply is no review, so it leaves no Reviewed mark, and it isn't your
    // last review.
    @Test func onlyRepliesAreNoReview() async throws {
        let world = try await World()
        try await world.write()
        #expect(
            await world.f.store.files.save(world.pr) {
                $0.draft.comments = []
                $0.draft.summary = ""
            })
        let marked = Recorder<ReviewVerdict>()
        let request = try Rows.pull("Owner-A/Repo-A#7")
        world.f.writes.requested = { _ in request }
        world.f.writes.confirmedReview = { _, review in marked.record(review.verdict) }
        try await world.click(nil)
        #expect(world.taken == ["reply t1", "resolve t1", "reply t2"] && marked.values.isEmpty)
        #expect(world.saved.lastReview == nil)
        await world.end()
    }

    // GitHub put the reply in a pending review, so nobody else sees it, and nothing goes on until
    // they do.
    @Test func aReplyInAPendingReviewStopsTheRest() async throws {
        let world = try await World()
        try await world.write()
        world.next["reply"] = .hidden
        try await world.click()
        #expect(world.stop == .hidden && world.taken == ["reply t1"])
        world.threads["t1"]?.comments[1].state = "SUBMITTED"
        await world.submitter.check(world.pr)
        expectEqual(world.states.first, .confirmed)
        try await world.click()
        expectEqual(world.taken, all)
        await world.end()
    }

    // Somebody edited your reply before its answer came, so only you can say that it's there. Your
    // own words are no news to you, so the conversation still closes.
    @Test func aReplyYouRecogniseDoesNotHoldItsResolve() async throws {
        let world = try await World()
        try await world.write()
        world.next["reply"] = .lostAndTaken
        world.onTaken = { [unowned world] _ in
            world.threads["t1"]?.comments[1].text = "It does now, thanks."
            world.onTaken = { _ in }
        }
        try await world.click()
        await world.checkLater()
        #expect(world.stop == .differs && world.taken == ["reply t1"])
        let id = try #require(world.saved.submission?.operations.first?.id)
        world.submitter.isThere(world.pr, id, click: UserClick())
        try await world.click()
        #expect(world.taken == all && world.stop == nil)
        await world.end()
    }

    // GitHub never got your review, and there's another one of yours on the same commit that it
    // can't be told from. On your word it goes again, with your comments where you put them.
    @Test func aReviewThatIsNotThereGoesAgainOnYourWord() async throws {
        let world = try await World()
        try await world.write()
        world.next["review"] = .lostAndNotTaken
        try await world.click()
        world.reviews.append(
            OwnReview(
                id: "other", state: .commented, commit: world.f.head.hex, body: "Hm.",
                comments: []))
        await world.checkLater()
        #expect(world.stop == .differs && world.taken == all.dropLast())
        let draft = world.saved.draft
        let id = try #require(world.saved.submission?.operations.last?.id)
        world.submitter.isNotThere(world.pr, id, click: UserClick())
        #expect(world.saved.draft == draft && draft.comments.count == 1)
        // The list is from before the other review, so what's left goes back to the draft.
        world.submitter.putBack(world.pr)
        try await world.click()
        #expect(world.taken == all && world.stop == nil && world.saved.draft.isSpent)
        await world.end()
    }

    // It waits for whatever else of Bifrost's writes to the PR, and only reads once it's its turn.
    @Test func itWaitsForItsTurn() async throws {
        let world = try await World()
        try await world.write()
        await world.turns.take(world.pr)
        let click = Task { try await world.click() }
        while world.submitter.steps[world.pr] != .waiting { await Task.yield() }
        #expect(world.f.reads.isEmpty)
        world.turns.give(world.pr)
        try await click.value
        #expect(world.taken == all && !world.turns.isTaken(world.pr))
        await world.end()
    }

    // You change your mind while it waits. Nothing of it goes when the turn comes, and another
    // click while the first one still waits sends it all once.
    @Test func aClickThatWaitsCanBeTakenBack() async throws {
        let world = try await World()
        try await world.write()
        let draft = world.saved.draft
        await world.turns.take(world.pr)
        let first = Task { try await world.click() }
        while world.submitter.steps[world.pr] != .waiting { await Task.yield() }
        world.submitter.stopWaiting(world.pr)
        #expect(world.submitter.steps[world.pr] == nil)
        let second = Task { try await world.click() }
        while world.submitter.steps[world.pr] != .waiting { await Task.yield() }
        world.submitter.stopWaiting(world.pr)
        world.turns.give(world.pr)
        try await first.value
        try await second.value
        #expect(world.f.github.calls.isEmpty && !world.turns.isTaken(world.pr))
        #expect(world.saved.draft == draft && world.saved.submission == nil)

        await world.turns.take(world.pr)
        let taken = Task { try await world.click() }
        while world.submitter.steps[world.pr] != .waiting { await Task.yield() }
        world.submitter.stopWaiting(world.pr)
        let kept = Task { try await world.click() }
        while world.submitter.steps[world.pr] != .waiting { await Task.yield() }
        world.turns.give(world.pr)
        try await taken.value
        try await kept.value
        #expect(world.taken == all && world.stop == nil)
        await world.end()
    }

    // The target has moved on, so Git is asked, and CI fails meanwhile. Only the checks as they are
    // after that count.
    @Test func theChecksAreReadAfterGit() async throws {
        let world = try await World()
        try await world.write()
        world.tip = String(repeating: "e", count: 40)
        world.onGit = { [unowned world] in world.checks = "FAILURE" }
        try await world.click(.approve(try world.look()))
        guard case .held(.approval)? = world.stop else {
            Issue.record("It went on: \(String(describing: world.stop))")
            return
        }
        #expect(world.taken.isEmpty)
        world.checks = "SUCCESS"
        world.onGit = {}
        try await world.click(.approve(try world.look()))
        #expect(world.taken == all && world.stop == nil)
        await world.end()
    }

    // The target moves again while Git looks at it, at the first look or at the one right before
    // the approval, and the rest is as good as before. What Git says is about the tip before then,
    // so the approval waits for another click of yours, and Git isn't asked again until you do.
    @Test(arguments: [1, 2]) func anApprovalNeedsTheTipGitLookedAt(_ last: Int) async throws {
        let world = try await World()
        try await world.write()
        world.tip = String(repeating: "e", count: 40)
        var looks = 0
        world.onGit = { [unowned world] in
            looks += 1
            if looks == last { world.tip = String(repeating: "f", count: 40) }
        }
        try await world.click(.approve(try world.look()))
        #expect(looks == last && world.stop == .held(.targetMoved))
        expectEqual(world.taken, (last == 1 ? [] : all.dropLast()))
        try await world.click(.approve(try world.look()))
        #expect(world.taken == all && world.stop == nil)
        await world.end()
    }

    // The same when what's there by then is another history. The next click finds that out.
    @Test func anApprovalStopsWhenTheTargetIsRewrittenMeanwhile() async throws {
        let world = try await World()
        try await world.write()
        world.tip = String(repeating: "e", count: 40)
        world.onGit = { [unowned world] in world.tip = String(repeating: "f", count: 40) }
        try await world.click(.approve(try world.look()))
        #expect(world.taken.isEmpty && world.stop == .held(.targetMoved))
        world.onGit = {}
        world.isOnTop = false
        try await world.click(.approve(try world.look()))
        #expect(world.taken.isEmpty && world.stop == .held(.targetRewritten))
        await world.end()
    }

    // Nothing goes while sending is off, or when the record can't be saved.
    @Test func nothingGoesWithoutARecord() async throws {
        let off = try await World(sends: false)
        try await off.write()
        try await off.click()
        #expect(off.stop == .switchedOff && off.f.github.calls.isEmpty)
        await off.end()

        let world = try await World()
        try await world.write()
        let list = try world.list(.comment)
        await ended(world.f.store.close())
        await world.submitter.submit(list, for: world.pr, click: UserClick())
        #expect(world.stop == .notSaved && world.taken.isEmpty)
        world.f.folder.remove()
    }

    // MARK: - Your own pull request

    // The push first, then the answers, then the request, and the cards of the fixes are gone.
    @Test func aFixAndItsAnswersGoInOneClick() async throws {
        let world = try await World()
        try await world.writeOwn()
        try await world.clickOwn()
        #expect(world.taken == own && world.stop == nil && world.saved.draft.isSpent)
        #expect(world.landed == [try ReviewData.commit(World.fixed)] && world.asked == ["U_b"])
        await world.end()
    }

    // GitHub can give the head from before for a few seconds. The review waits for its commit to
    // show, and one that still doesn't leaves the rest for another click.
    @Test(arguments: [5, 6])
    func theReviewWaitsUntilThePushShows(_ reads: Int) async throws {
        let world = try await World()
        try await world.writeOwn(summary: "All done.")
        world.onTaken = { [unowned world] in if $0 == "reply t2" { world.oldReads = reads } }
        try await world.clickOwn()
        let goes = reads == 5
        expectEqual(world.taken.last, goes ? own.last : "reply t2")
        expectEqual(world.stop, goes ? nil : .held(.notShown))
        await world.end()
    }

    // Fixes have a switch of their own. With only that one off, a draft with a fix in it stays as
    // it is, and GitHub isn't even asked.
    @Test func aFixStaysHereWhileOnlyFixesAreOff() async throws {
        let world = try await World(sendsFixes: false)
        try await world.writeOwn()
        let draft = world.saved.draft
        try await world.clickOwn()
        #expect(world.stop == .fixesOff && world.taken.isEmpty && world.landed.isEmpty)
        #expect(world.f.github.calls.isEmpty)
        #expect(world.saved.draft == draft && world.saved.submission == nil)
        await world.end()
    }

    // The same for the rest of a submission from when it was on: a push that never got there stays
    // here, with its answers. One that did get there is done, so its answers go.
    @Test(arguments: [false, true])
    func theRestOfAnEarlierSubmissionWaitsForItsPush(_ isTaken: Bool) async throws {
        let world = try await World()
        try await world.writeOwn()
        world.quitsAt = ("push", isTaken)
        try await world.clickOwn()
        world.sendsFixes = false
        try await world.restart()
        await world.checkLater()
        try await world.clickOwn()
        expectEqual(world.stop, (isTaken ? nil : .fixesOff))
        expectEqual(world.taken, (isTaken ? own : []))
        await world.end()
    }

    // A conversation the list resolves is only left out of the look at the fixes while it's open.
    // One that gets a reply and no resolve never is.
    @Test(arguments: [false, true])
    func onlyAnOpenConversationIsLeftOut(_ isResolved: Bool) async throws {
        let world = try await World()
        try await world.writeOwn()
        #expect(
            await world.f.store.files.save(world.pr) {
                $0.draft.replies.removeAll { $0.conversation.text == "t1" }
            })
        world.threads["t1"]?.resolved = isResolved
        world.stopsFixes = "It isn't needed."
        try await world.clickOwn([])
        expectEqual(world.leftOut, (isResolved ? [] : ["t1"]))
        #expect(world.taken.isEmpty && world.stop == .fixes("It isn't needed."))
        await world.end()
    }

    // As for the others: a quit while the push or the request is on its way. While the push is in
    // doubt no reply is out, and at the end GitHub has each thing once.
    @Test(arguments: ["push", "request"], [true, false])
    func aQuitInTheMiddleOfYourOwn(_ kind: String, _ isTaken: Bool) async throws {
        let world = try await World()
        try await world.writeOwn()
        world.quitsAt = (kind, isTaken)
        try await world.clickOwn()
        let before = world.taken
        expectEqual(before, Array(own.prefix((kind == "push" ? 0 : 4) + (isTaken ? 1 : 0))))
        try await world.restart()
        expectEqual(world.stop, .notConfirmed)
        try await world.clickOwn()
        #expect(world.taken == before && world.stop == .notConfirmed)

        await world.checkLater()
        #expect(world.taken == before && world.saved.submissionCount?.notConfirmed != true)
        if world.saved.submission?.isOpen == true || !world.saved.draft.isSpent {
            try await world.clickOwn()
        }
        #expect(world.taken == own && world.stop == nil && world.saved.draft.isSpent)
        expectEqual(world.landed, [try ReviewData.commit(World.fixed)])
        await world.end()
    }

    // You pushed it yourself, so asking is all there is to do. Two clicks ask once, and so do the
    // ones after a quit in the middle.
    @Test(arguments: [nil, true, false] as [Bool?])
    func aRequestByItselfGoesOnce(_ isTaken: Bool?) async throws {
        let world = try await World()
        world.author = Rows.viewer
        world.quitsAt = isTaken.map { ("request", $0) }
        try await world.clickOwn()
        if let isTaken {
            try await world.restart()
            try await world.clickOwn()
            #expect(world.stop == .notConfirmed && world.taken.count == (isTaken ? 1 : 0))
            for _ in 1...3 {
                world.f.wall.now += 31
                await world.submitter.checkAll()
            }
        }
        try await world.clickOwn()
        #expect(world.taken == ["request U_b"] && world.stop == nil)
        expectEqual(world.saved.submission?.isOpen, false)
        await world.end()
    }

    // GitHub refuses the push, somebody else's gets there first, or the rounds have a reason. No
    // reply says anything, and the draft is as it was.
    @Test(arguments: ["refused", "beaten", "earlier", "stopped"])
    func aPushThatDoesNotGoLeavesNothingPublic(_ how: String) async throws {
        let world = try await World()
        try await world.writeOwn()
        let draft = world.saved.draft
        switch how {
        case "refused": world.next["push"] = .refused
        case "beaten": world.isBeaten = true
        case "stopped": world.stopsFixes = "CI has passed."
        default:
            world.f.github.onRead = { [unowned world] _ in
                if let other = try? ReviewData.commit(World.tip) { world.head = other }
            }
        }
        try await world.clickOwn()
        #expect(world.taken.isEmpty && world.landed.isEmpty)
        #expect(world.saved.submission == nil && world.saved.draft == draft)
        let expected: SubmissionStop =
            switch how {
            case "refused": .refused(PushRefusal.refused("").inSubmission)
            case "beaten": .refused(PushRefusal.moved.inSubmission)
            case "stopped": .fixes("CI has passed.")
            default: .held(.newCommit(try ReviewData.commit(World.tip)))
            }
        expectEqual(world.stop, expected)
        await world.end()
    }

    // GitHub makes the commit when it signs, so the review goes on that one, and it's the one your
    // last review was of.
    @Test func theReviewGoesOnTheSignedCommit() async throws {
        let world = try await World()
        try await world.writeOwn(summary: "All done.")
        let made = try ReviewData.commit(String(repeating: "1", count: 40))
        world.signs = made
        try await world.clickOwn()
        expectEqual(world.taken, ["push", "reply t1", "resolve t1", "reply t2", "review", own[4]])
        let commits = world.f.github.calls.compactMap { call -> CommitID? in
            if case .write(.reviewCommit(_, let commit, _, _, _, _)) = call { commit } else { nil }
        }
        #expect(commits == [made] && world.saved.lastReview?.commit == made)
        expectEqual(world.landed, [made])
        await world.end()
    }

    // Somebody who's been asked by now isn't asked again, and with nobody left nothing goes.
    @Test func onlyWhoHasNotBeenAskedIsAsked() async throws {
        let world = try await World()
        try await world.writeOwn()
        world.requested = ["U_b"]
        try await world.clickOwn(["U_b", "U_c"])
        #expect(world.taken.last == "request U_c" && world.stop == nil)

        let other = try await World()
        try await other.writeOwn()
        other.requested = ["U_b"]
        try await other.clickOwn()
        #expect(other.taken == Array(own.dropLast()) && other.stop == nil)
        #expect(other.saved.submissionCount == nil)
        await world.end()
        await other.end()
    }

    // While the rest goes, one of the people on the sheet approves and somebody who isn't on it
    // asks for changes. Only who was ticked and still needs asking is asked, and kept as asked.
    @Test func onlyWhoWasTickedAndStillNeedsItIsAsked() async throws {
        let world = try await World()
        try await world.writeOwn()
        world.onTaken = {
            if $0 == "reply t2" {
                world.decided = [
                    "U_b": "DISMISSED", "U_c": "APPROVED", "U_d": "CHANGES_REQUESTED",
                ]
            }
        }
        try await world.clickOwn(["U_b", "U_c"])
        #expect(world.taken == own && world.stop == nil && world.asked == ["U_b"])
        #expect(world.saved.submissionCount == nil)
        await world.end()
    }

    // With nobody left to ask nothing goes, and it says why until you remove it.
    @Test func withNobodyLeftNoRequestGoes() async throws {
        let world = try await World()
        try await world.writeOwn()
        world.decided = ["U_b": "APPROVED", "U_d": "CHANGES_REQUESTED"]
        try await world.clickOwn()
        #expect(world.taken == Array(own.dropLast()) && world.asked.isEmpty)
        expectEqual(world.stop, .held(.nobodyToAsk))
        guard case .notSent(let request)? = world.saved.submission?.next else {
            Issue.record("the request isn't waiting")
            return
        }
        world.submitter.takeOut(world.pr, request.id)
        #expect(world.saved.submissionCount == nil && world.stop == nil)
        await world.end()
    }

    // The request didn't get there and Bifrost quit. Somebody else has asked for changes by the
    // next start, and Post remaining still only asks who was ticked.
    @Test func thePeopleHoldThroughARestart() async throws {
        let world = try await World()
        try await world.writeOwn()
        world.next["request"] = .refused
        try await world.clickOwn()
        expectEqual(world.taken, Array(own.dropLast()))
        try await world.restart()
        world.decided["U_d"] = "CHANGES_REQUESTED"
        try await world.click()
        #expect(world.taken == own && world.stop == nil)
        await world.end()
    }

    // A submission that asked somebody leaves no round to ask them for the same push, also when
    // GitHub made the commit. They've answered by then, so GitHub doesn't list them any more.
    @Test(arguments: [false, true])
    func aRoundAsksNobodyTheSubmissionAsked(_ isSigned: Bool) async throws {
        let world = try await World()
        try await world.writeOwn()
        let made = try ReviewData.commit(isSigned ? String(repeating: "1", count: 40) : World.fixed)
        if isSigned { world.signs = made }
        try await world.clickOwn()
        expectEqual(world.taken, own)

        func toAsk(on head: CommitID) throws -> [String] {
            let full = FullPR(
                key: world.pr, author: Rows.viewer, headSHA: head,
                decisions: [
                    .init(
                        login: "U_b", userID: try ReviewData.node("U_b"), isBot: false,
                        state: .changesRequested)
                ])
            let asked = world.f.store.state.prs[world.pr]?.askedReviewers ?? [:]
            return ReviewerRules.reviewersToAsk(full, viewer: Rows.viewer, open: [], asked: asked)
                .map(\.login)
        }
        #expect(try toAsk(on: made).isEmpty)
        // The next push is a new one.
        try expectEqual(toAsk(on: ReviewData.commit(World.tip)), ["U_b"])
        await world.end()
    }

    // The other way round: the push is there, a reply stopped, and a round asked somebody for that
    // push before you went on. They've answered already, and they aren't asked a second time.
    @Test func theSubmissionAsksNobodyARoundAsked() async throws {
        let world = try await World()
        try await world.writeOwn()
        world.next["reply"] = .refused
        try await world.clickOwn(["U_b", "U_c"])
        #expect(world.taken == ["push"] && world.asked.isEmpty)
        let asked = AskedReviewer(login: "U_b", id: try ReviewData.node("U_b"))
        await world.f.store.asked([asked], for: try ReviewData.commit(World.fixed), on: world.pr)
        try await world.clickOwn()
        #expect(world.taken == Array(own.dropLast()) + ["request U_c"] && world.stop == nil)
        await world.end()
    }
}
