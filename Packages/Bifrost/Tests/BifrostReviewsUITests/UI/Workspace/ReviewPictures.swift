// With BIFROST_PICTURES=1 these save what the review window looks like to .build/pictures/window,
// at the size of a laptop and of a large screen, for a person to look at beside the design. A
// picture isn't compared, as macOS draws most of it.
import AppKit
import BifrostFoundation
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostLook
@testable import BifrostReviews
@testable import BifrostReviewsUI
@testable import BifrostSessions

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
struct ReviewPictures {
    private static let sizes = [
        NSSize(width: 1280, height: 800), NSSize(width: 1800, height: 1100),
    ]
    private static let now = Workspace.now

    private static func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-60 * minutes) }

    private static func hex(_ digit: String) -> String { String(repeating: digit, count: 40) }

    private static func thread(
        _ id: String, line: Int?, _ said: [(String, String, Double)], isOutdated: Bool = false,
        of review: String? = nil, code: String = "", isResolved: Bool = false
    ) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: isResolved, path: "Sources/File1.swift",
                line: line, reviewID: review.flatMap(NodeID.init),
                comments: try said.enumerated().map { index, one in
                    PRComment(
                        id: try #require(NodeID("\(id)_\(index)")), databaseID: index + 1,
                        author: Author(login: one.0, isBot: false, association: .member),
                        body: one.1, createdAt: ago(one.2))
                }), isOutdated: isOutdated, diffHunk: code, viewerCanReply: true, side: .right,
            viewerCanResolve: true)
    }

    private static func workspace() throws -> Workspace {
        let workspace = try Workspace()
        workspace.source.list.account = "user-a"
        // The button is on, and nothing opens the sheet here.
        workspace.links.submission = { _, _, _ in nil }
        workspace.source.list.queue = try PictureQueue.make()
        let commit = try #require(CommitID(hex("a")))
        workspace.talk = FullPR(
            key: try Workspace.key(1),
            body: "One customer in five asks for collection. They can now choose a point near a "
                + "postcode, and the last one is there again for the next order.\n\nThe list comes "
                + "from the new address of the API. Paying at the point is for later.",
            author: "user-a",
            headSHA: commit,
            threads: [
                try thread(
                    "T_1", line: 24,
                    [
                        (
                            "payments-dev",
                            "What happens on a shared computer? The next person sees "
                                + "where the last one collects their orders.", 29
                        )
                    ]),
                try thread(
                    "T_2", line: nil,
                    [
                        (
                            "delivery-web-dev",
                            "Isn\u{2019}t there one of these in the returns page?", 900
                        ),
                        ("user-a", "There is, but it\u{2019}s tied to the form there.", 880),
                    ], isOutdated: true),
            ],
            decisions: [
                .init(login: "payments-dev", userID: nil, isBot: false, state: .changesRequested),
                .init(login: "delivery-web-dev", userID: nil, isBot: false, state: .approved),
            ], requested: ["platform-maintainer"])
        return workspace
    }

    // The agent has a fix for the first conversation.
    private static func addFix(_ workspace: Workspace, number: Int) async throws {
        let fix = try change("T_1", "1", "fix(checkout): keep the last point with the account")
        try await add(
            [("T_1", "Keep the point with the account.", .change(fix))], workspace, number: number)
    }

    private static func change(
        _ owner: String, _ commit: String, _ message: String
    ) throws -> HeldChange {
        HeldChange(
            owner: try #require(NodeID(owner)), commit: try #require(CommitID(hex(commit))),
            base: try #require(CommitID(hex("a"))), message: message,
            paths: ["Sources/File1.swift"], stat: DiffStat(files: 1, added: 12, removed: 4))
    }

    // What the agent has for these conversations.
    private static func add(
        _ asks: [(id: String, text: String, ask: Ask)], _ workspace: Workspace, number: Int,
        typed: String? = nil, refuses: Bool = false, change: (inout Question) -> Void = { _ in }
    ) async throws {
        let folder = try TemporaryFolder()
        let store = try await ReviewsStore.open(
            layout: ReviewsLayout(
                folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory)),
            log: Recorder<StoreEvent>())
        let pr = try #require(
            workspace.source.list.queue.rows.first { $0.id.number == number }
        ).id
        for (id, text, ask) in asks {
            let item = try #require(NodeID(id))
            var question = Question(
                text: text, ask: ask, line: nil, place: "Sources/File1.swift line 24",
                author: "payments-dev", body: "Does this still hold on a shared computer?",
                kind: .thread, at: now, seenUntil: now)
            change(&question)
            await store.update { state in
                var prState = state.prs[pr] ?? PRState()
                prState.questions[item] = question
                state.prs[pr] = prState
            }
        }
        let flow = ProposalsFlow(
            pr: pr, store: store,
            links: ProposalsLinks(
                apply: { _, _, _ in [:] }, rework: { _, _ in false }, redoTicket: { _ in false },
                answer: { _ in !refuses }, answerCI: { _ in false }, ciQuestion: { nil },
                applying: { [] }, lacksWorkflowScope: { false },
                board: { BoardFacts(name: "Tracker") { _ in true } },
                patch: { _ in .text(patch) }))
        if let typed, let first = asks.first.flatMap({ NodeID($0.id) }) {
            flow.somethingElse(.item(first))
            flow.askForChanges(.item(first))
            flow.setDraft(.item(first), typed)
            if refuses { await flow.send(.item(first)) }
        }
        workspace.links.proposals = { one in
            _ = folder
            return one == pr ? flow : nil
        }
    }

    // One that can be shown, so that a fix can be applied.
    private static let patch = """
        diff --git a/Sources/File1.swift b/Sources/File1.swift
        index 1111111..2222222 100644
        --- a/Sources/File1.swift
        +++ b/Sources/File1.swift
        @@ -24 +24 @@
        -store.keep(point, for: .browser)
        +store.keep(point, for: .account)

        """

    // The lines the first conversation is about.
    private static func addCode(_ workspace: Workspace) {
        workspace.talk.threads[0].diffHunk =
            "@@ -23 +23,2 @@\n let store = PointStore()\n+store.keep(point, for: .browser)"
    }

    // The list's row has a fix, and these have something else.
    private static func dropFix(_ workspace: Workspace) {
        workspace.source.list.queue = PRQueue(
            workspace.source.list.queue.rows.map { row in
                var row = row
                row.others.removeAll { $0.about == .fixes }
                return row
            })
    }

    private static let question =
        "Should the collection point stay when somebody signs out as well? The comment says the "
        + "last customer\u{2019}s point shouldn\u{2019}t show on a shared computer, and the ticket "
        + "only asks for it to be there again for the next order, which could be weeks later and "
        + "from another browser."

    private static func head(
        _ status: MergeStatus?, _ mergeable: Mergeable?, _ rollup: Rollup,
        _ checks: [(String, CheckOutcome)], decision: ReviewDecision? = nil, isPart: Bool = false
    ) throws -> PRHead {
        PRHead(
            read: HeadRead(
                author: "user-a", headRef: "collection-points",
                head: try #require(CommitID(hex("a"))), mergeable: mergeable,
                checks: HeadChecks(
                    rollup: rollup,
                    checks: checks.map {
                        HeadCheck(
                            name: $0.0, outcome: $0.1, source: .status,
                            url: URL(string: "https://example.com"),
                            passedAs: $0.0 == "docs" ? .skipped : nil,
                            need: $0.0 == "docs" || $0.0 == "lint" ? .notRequired : .required)
                    }, onHead: true, testMerge: .none)),
            status: status, decision: decision, isPart: isPart)
    }

    private static let failing: [(String, CheckOutcome)] = [
        ("unit-tests", .failed("FAILURE")), ("lint", .failed("TIMED_OUT")), ("build", .running),
        ("type-check", .passed), ("licences", .passed), ("docs", .passed),
    ]

    // Somebody else's, with everything a real one can have at once.
    private static func fill(_ workspace: Workspace) throws {
        let checks: [(String, CheckOutcome)] = [
            ("integration-tests", .failed("FAILURE")), ("lint", .failed("TIMED_OUT")),
            ("build", .running), ("unit-tests", .passed), ("type-check", .passed),
            ("docs", .passed), ("licences", .passed), ("migrations", .passed),
        ]
        workspace.head = try head(
            .behind, .mergeable, .failing, checks, decision: .changesRequested)
        workspace.source.agent = AgentFacts()
        workspace.reviewed = [try #require(PRKey(text: "Owner/checkout-api#1284"))]
        let compare = workspace.links.compare
        let commits = try Workspace.newCommits([
            "Keep the attempt open when the provider times out",
            "Round the refundable amount once, at the end",
            "Require the key, and test two requests at once",
        ])
        workspace.links.compareCommit = { pr, commit in
            Workspace.comparison(
                try Workspace.facts(pr), files: 2, lines: LineChange(old: 1..<4, new: 1..<24))
        }
        workspace.links.commitSize = { _, _ in DiffStat(files: 2, added: 46, removed: 6) }
        workspace.links.compare = { now, scope in
            var made = try await compare(now, scope)
            guard scope == .sinceReview else { return made }
            made.says = .since
            made.commits = commits
            return made
        }
        workspace.head.read.author = "refunds-developer"
        workspace.head.read.headRef = "refund-attempts-with-an-idempotency-key"
        workspace.files = 15
        workspace.talk.author = "refunds-developer"
        workspace.talk.body = body
        let place =
            "Could two requests with the same key both get here before the first one has "
            + "written its row? I\u{2019}d expect the second to wait."
        workspace.talk.threads = [
            try thread(
                "T_1", line: 24,
                [
                    ("user-a", place, 1500),
                    (
                        "refunds-developer",
                        "> Could two requests with the same key both get here\n\nThey could, so "
                            + "there\u{2019}s a **unique index** now and the second one gets a "
                            + "`409`. Does the storefront show something sensible for that, or "
                            + "should I send a text along with it?", 120
                    ),
                ]),
            try thread(
                "T_2", line: 71,
                [
                    ("user-a", "This rounds each line, so the sum can be a penny off.", 1500),
                    ("refunds-developer", "Good catch, it rounds once at the end now.", 125),
                ]),
            try thread(
                "T_3", line: nil,
                [
                    ("user-a", "Is this still called from the nightly job?", 1500),
                    ("refunds-developer", "Not any more, see the last commit.", 128),
                ], isOutdated: true),
            try thread(
                "T_4", line: 90,
                [("tax-rules-dev", "Do we need to tell the support team about this?", 1300)]),
        ]
        func review(_ login: String, _ state: ReviewState, _ digit: String) throws -> PRReview {
            PRReview(
                id: try #require(NodeID("R_\(digit)")), databaseID: 1,
                author: Author(login: login, isBot: false, association: .member), state: state,
                body: "", submittedAt: ago(1400), commit: hex(digit), url: nil)
        }
        let given: [(String, ReviewState, String)] = [
            ("user-a", .changesRequested, "b"), ("payments-dev", .approved, "c"),
            ("tax-rules-dev", .commented, "d"), ("stock-team-lead", .approved, "a"),
        ]
        workspace.talk.reviews = try given.map { try review($0.0, $0.1, $0.2) }
        workspace.talk.decisions = given.map {
            .init(login: $0.0, userID: nil, isBot: false, state: $0.1)
        }
        let commit = try #require(CommitID(hex("a")))
        func finding(_ file: Int, _ line: Int, _ body: String) -> Finding {
            Finding(
                kind: .minor,
                place: FindingPlace(path: "Sources/File\(file).swift", line: line, side: .right),
                body: body, onDiff: true)
        }
        let findings = [
            finding(
                1, 24,
                "Two requests with one key both reach the insert\n\nThe check before it "
                    + "isn\u{2019}t in the same transaction, so both can see no row."),
            finding(
                2, 9,
                "An attempt can stay pending for good\n\nNothing moves it on when the "
                    + "process stops between the insert and the call."),
        ]
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "one thing is open", note: "",
                summary: "", findings: findings),
            id: "run", commit: commit, at: ago(60), diff: "",
            base: ReviewedBase(
                branch: "main", mergeBases: [try #require(CommitID(hex("b")))]))
        run.findings = findings.enumerated().map { at, finding in
            SavedFinding(
                id: "F\(at)", finding,
                lines: finding.place.map { "let line\($0.line) = \($0.line)" })
        }
        var saved = SavedReview()
        saved.keep(run)
        for file in 3..<9 {
            saved.viewed["Sources/File\(file).swift"] = ViewedMark(old: nil, new: hex("a"))
        }
        workspace.source.reviews[try #require(PRKey(text: "Owner/checkout-api#1284"))] = saved
    }

    // What's been said as in the mockup: by review, with the code, and with something of a bot.
    private static func converse(_ workspace: Workspace) throws {
        try fill(workspace)
        func review(
            _ id: String, _ login: String, _ state: ReviewState, _ minutes: Double, _ text: String
        ) throws -> PRReview {
            PRReview(
                id: try #require(NodeID(id)), databaseID: 1,
                author: Author(login: login, isBot: id == "R_bot", association: .member),
                state: state, body: text, submittedAt: ago(minutes), commit: hex("b"), url: nil)
        }
        workspace.talk.reviews = [
            try review(
                "R_you", "user-a", .changesRequested, 1440,
                "The idea is right, but two requests at the same moment both get through. Please "
                    + "close that gap before this goes in."),
            try review("R_sql", "tax-rules-dev", .commented, 1020, ""),
            try review("R_ok", "payments-dev", .approved, 900, ""),
            try review(
                "R_bot", "code-review[bot]", .commented, 1500,
                "**1 open issue**, 1 file not reviewed\n\n- one\n- two\n- three\n- four\n- five"),
        ]
        workspace.talk.comments = [
            PRComment(
                id: try #require(NodeID("G_1")), databaseID: 9,
                author: Author(login: "refunds-developer", isBot: false, association: .member),
                body: "I\u{2019}ve pushed three commits for the points above. The migration is "
                    + "still to do, I\u{2019}ll split it off tomorrow.", createdAt: ago(120))
        ]
        workspace.talk.threads = [
            try thread(
                "T_1", line: 53,
                [
                    (
                        "user-a",
                        "Two requests with one key can both find nothing here, and then both "
                            + "insert. The unique index stops the second, but it comes out as a "
                            + "500.", 1440
                    ),
                    (
                        "refunds-developer",
                        "You\u{2019}re right. I catch the clash now and answer `409`, the same as "
                            + "checkout does for a key that\u{2019}s in use.", 300
                    ),
                    (
                        "tax-rules-dev",
                        "The storefront already shows something sensible for a `409`, so "
                            + "that\u{2019}s enough.", 180
                    ),
                ], of: "R_you",
                code: "@@ -50,3 +51,3 @@ func refund()\n let row = try await attempts.find(key)\n"
                    + "+if row?.state == .open { throw Conflict(key) }\n"
                    + "+return try await attempts.insert(key, .open)"),
            try thread(
                "T_2", line: 88,
                [("user-a", "Is `minor` always filled in for old orders?", 1439)], of: "R_you",
                code: "@@ -88,1 +88,1 @@\n-let total = lines.map(\\.price).sum()\n"
                    + "+let total = lines.map(\\.minor).sum()"),
            try thread(
                "T_3", line: 12, [("user-a", "A typo.", 1438)], of: "R_you", isResolved: true),
            try thread(
                "T_4", line: nil,
                [("tax-rules-dev", "This locks refunds while the index is built.", 1020)],
                isOutdated: true, of: "R_sql",
                code: "@@ -0,0 +25,2 @@\n+CREATE UNIQUE INDEX refund_attempts_key\n"
                    + "+  ON refund_attempts (idempotency_key);"),
            try thread(
                "T_5", line: 7, [("code-review[bot]", "This `await` is never used.", 1500)],
                of: "R_bot", code: "@@ -7 +7 @@\n+await flush()"),
        ]
    }

    private static let body = """
        ## Why

        When the provider takes too long, the shop shows an error and the support team tries the \
        refund again. Sometimes the first one had gone through, and the customer is paid back \
        twice. It happened eleven times in November.

        ## What changes

        - Every refund starts with a row in `refund_attempts`, written **before** the provider \
        hears of it
        - A second request with the same key finds that row and gets the first answer
        - After a timeout we ask the provider what happened, and only then send it again
        - The refundable amount is rounded once, at the end, and not for every line
        - The nightly job no longer retries by itself
        - `POST /refunds` answers `409` while the first attempt is still running

        ## How it was tested

        | Case | Before | Now |
        | --- | --- | --- |
        | Timeout, refund went through | Paid twice | Paid once |
        | Timeout, refund didn't go through | Paid once | Paid once |
        | Two clicks at the same moment | Paid twice | `409` for the second |

        ## Before the merge

        - [x] The migration has run on staging
        - [x] The storefront sends the header
        - [ ] The support team knows about the new message
        - [ ] The alert for pending attempts is on

        See [the notes about the provider](https://example.com/notes) for the time limits.
        """

    // MARK: - The pictures

    @Test func theQueueAndTheTable() async throws {
        for size in Self.sizes {
            try await save("table", size, isTable: true) { _ in }
            try await save("queue", size, open: 1284) { _ in }
            try await save("queue-end", size, open: 1270) { _ in }
            try await save("queue-search", size, open: 1284) { workspace in
                workspace.page.search = "refund"
                workspace.page.repo = RepoName(owner: "Owner", name: "checkout-api")
            }
            try await save("waiting", size, open: 407) { workspace in
                workspace.source.list.queue = PRQueue(
                    try PictureQueue.make().rows.filter { !$0.group.isYourMove })
            }
            try await save("nothing-new", size) { workspace in
                workspace.source.list.queue = PRQueue(
                    try PictureQueue.make().rows.filter { !$0.group.isYourMove })
            }
            try await save("empty", size) { $0.source.list.queue = PRQueue() }
            try await save("offline", size, open: 919) { $0.source.list.problem = .timedOut }
            try await save("error", size, open: 1284) { workspace in
                workspace.links.head = { _ in throw Workspace.NotThere() }
                workspace.links.talk = { _ in throw Workspace.NotThere() }
            }
            try await save("unreachable", size) { workspace in
                workspace.source.list.queue = PRQueue()
                workspace.source.list.lastPoll = nil
                workspace.source.list.problem = .timedOut
            }
        }
    }

    // One you open before Bifrost has read it, and the same one once it's there.
    @Test func overviewWhileItLoads() async throws {
        for size in Self.sizes {
            let workspace = try Self.workspace()
            let answered = TestSignal()
            workspace.links.head = { [head = workspace.head] _ in
                _ = await answered.value(within: testWaitLimit)
                return head
            }
            workspace.links.talk = { [talk = workspace.talk] _ in
                _ = await answered.value(within: testWaitLimit)
                return talk
            }
            let review = workspace.window()
            defer { review.window.close() }
            review.window.setContentSize(size)
            let row = try #require(
                workspace.source.list.queue.rows.first { $0.id.number == 1284 })
            workspace.page.open(row.id)
            func save(_ name: String) throws {
                review.window.layoutIfNeeded()
                let image = try #require(Snapshot.image(of: review.split.view, background: .black))
                try write(image, "\(name)-\(Int(size.width))")
            }
            // SwiftUI gives a test nothing of a scroll view, so it can't look for the word.
            await review.settle { workspace.page.facts.isReading }
            try await Task.sleep(for: LoadingText.delay * 2)
            try save("overview-loading")
            answered.send()
            await review.settle { workspace.page.facts.isRead }
            try save("overview-loaded")
        }
    }

    // The list at its narrowest, with something in every place of a row.
    @Test func theNarrowestList() async throws {
        let size = NSSize(width: 1280, height: 2300)
        try await save("queue-narrow", size, open: 1284, listWidth: 280) { workspace in
            workspace.source.list.queue = PRQueue(
                workspace.source.list.queue.rows.enumerated().map { at, row in
                    var row = row
                    row.isWorking = at % 3 == 0
                    if row.id.number == 903 {
                        row.reason = PRReason("Fix ready", about: .fixes)
                        row.others = []
                    }
                    return row
                }, isPart: true)
            workspace.page.fold(.waiting)
            workspace.page.fold(.drafts)
            workspace.page.fold(.merged)
            workspace.page.fold(.closed)
            for number in [1284, 1286] {
                let pr = try #require(PRKey(text: "Owner/checkout-api#\(number)"))
                var saved = SavedReview()
                saved.draft.summary = "One thing is open."
                workspace.source.reviews[pr] = saved
            }
        }
        try await save("offline-narrow", size, open: 919, listWidth: 280) {
            $0.source.list.problem = .timedOut
        }
    }

    @Test func overviewAndChecks() async throws {
        let passed = Self.failing.map { ($0.0, CheckOutcome.passed) }
        // The narrowest the window usually is, and the usual one.
        for size in [NSSize(width: 900, height: 800), NSSize(width: 1280, height: 800)] {
            try await save("overview-open", size, open: 1284, Self.fill)
            // Tall enough for all that opens in it.
            let tall = NSSize(width: size.width, height: 1200)
            try await save("overview-rows", tall, open: 1284) {
                try Self.fill($0)
                try Self.unfold($0, 1284, commit: true)
            }
            try await save("overview-yours-rows", tall, open: 919) {
                try await Self.fillYours($0)
                try Self.setAgent($0, 919, .mine(.comments, .waiting), nil)
                try Self.unfold($0, 919)
            }
            try await save("overview-replaced", size, open: 1284) {
                try Self.fill($0)
                let compare = $0.links.compare
                let commits = try Workspace.newCommits(
                    ["build(deps): bump release-kit from 25.1.0 to 26.0.3"], isReplaced: true)
                $0.links.compare = { now, scope in
                    var made = try await compare(now, scope)
                    if scope == .sinceReview { made.commits = commits }
                    return made
                }
            }
            try await save("files-since", size, open: 1284, section: .files, Self.fill)
            try await save("files-commit", size, open: 1284, section: .files, step: 2, Self.fill)
            try await save("overview-yours", size, open: 919, Self.fillYours)
            try await save("overview-met", size, open: 1279) {
                $0.head = try Self.head(.clean, .mergeable, .passed, passed, decision: .approved)
                $0.talk.threads = []
                $0.talk.requested = []
                $0.talk.decisions = [
                    .init(login: "payments-dev", userID: nil, isBot: false, state: .approved)
                ]
            }
            try await save("overview-pending", size, open: 74) {
                $0.head = try Self.head(
                    .blocked, .unknown, .running, [("build", .running), ("lint", .passed)],
                    decision: .reviewRequired)
                $0.talk.decisions = []
            }
            try await save("overview-unknown", size, open: 1284) {
                $0.head = try Self.head(nil, nil, .unread, [], isPart: true)
                $0.talk.author = "refunds-developer"
            }
            try await save("checks", size, open: 919, section: .checks) {
                $0.head = try Self.head(
                    .dirty, .conflicting, .failing, Self.failing, decision: .changesRequested)
            }
        }
    }

    // Your own, that somebody wants changed and that can't be merged yet.
    private static func fillYours(_ workspace: Workspace) async throws {
        workspace.head = try Self.head(
            .dirty, .conflicting, .failing, Self.failing, decision: .changesRequested)
        let said =
            "The last point is kept per browser and not per customer. Could it be "
            + "with the account instead?"
        workspace.talk.reviews = [
            PRReview(
                id: try #require(NodeID("R_1")), databaseID: 1,
                author: Author(login: "payments-dev", isBot: false, association: .member),
                state: .changesRequested, body: said, submittedAt: Self.ago(185),
                commit: Self.hex("a"), url: nil)
        ]
        try await Self.addFix(workspace, number: 919)
    }

    // The rows of Overview opened, and the newest but one of the commits.
    private static func unfold(
        _ workspace: Workspace, _ number: Int, commit: Bool = false
    ) throws {
        let page = workspace.page
        page.open(
            try #require(workspace.source.list.queue.rows.first { $0.id.number == number }).id)
        for fold in [TalkFold.merge, .commits, .said] { page.fold(fold) }
        if commit { page.fold(.commit(try #require(CommitID(String(repeating: "2", count: 40))))) }
    }

    // On a window far taller than any screen, so all of them are there.
    @Test func theConversations() async throws {
        for size in [NSSize(width: 900, height: 2600), NSSize(width: 1280, height: 2600)] {
            try await save("talks", size, open: 1284, section: .feedback, Self.converse)
            try await save("talks-all", size, open: 1284, section: .feedback) { workspace in
                try Self.converse(workspace)
                let page = workspace.page
                page.open(try #require(PRKey(text: "Owner/checkout-api#1284")))
                await page.facts.talkRead?.value
                page.talkFolds.start(page.pr)
                page.talkFolds.showsAll = true
                let agents = page.agentCards
                for item in page.talkItems(page.talkCards, agents).dropLast() {
                    page.talkFolds.fold(item.fold, false)
                }
                page.talkFolds.go(to: NodeID("T_2"))
            }
        }
    }

    // The HTML that bots write, with its folds closed and one of them open.
    @Test func htmlInAComment() throws {
        let fold = """
            <details>
            <summary><strong>What changed</strong> in <code>4 files</code></summary>

            Updates packages to patched versions.

            <table><tr><th>Package</th><th>From</th><th>To</th></tr>
            <tr><td><code>image-tools</code></td><td>9.1</td><td><b>9.2</b><br>patched</td></tr>
            </table>

            <details><summary>Commits</summary>One, two</details>
            </details>
            """
        let text = """
            **No open issues** \u{1F389}

            <strong>1 file not reviewed</strong>
            <ul>
            <li><strong><code>pnpm-lock.yaml</code></strong>: Generated file</li>
            </ul>

            <script>alert(1)</script>

            <h3>Bug fixes</h3>
            <ol start="3"><li>Reads <code>List&lt;String&gt;</code> again
            (<a href="https://github.com/a/b/issues/1">#1</a>)</li>
            <li><a href="javascript:alert(1)">Not a link</a></li></ol>
            <blockquote>Said before</blockquote>

            \(fold)

            The end.
            """
        let open = try #require(ProseMarkdown.blocks(fold, hidesHints: true).first)
        let view = NSHostingView(
            rootView: VStack(alignment: .leading, spacing: 24) {
                Prose(text, hidesHints: true)
                ProseFold(fold: open, isQuiet: false, isOpen: true)
            }.padding(20).frame(width: 560).background(Look.page.color))
        view.frame = NSRect(x: 0, y: 0, width: 560, height: 760)
        let window = NSWindow(
            contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        window.layoutIfNeeded()
        try write(#require(Snapshot.image(of: view, background: .black)), "html")
    }

    private func write(_ image: CGImage, _ name: String) throws {
        let folder = try Repo.root().appending(path: ".build/pictures/window")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    // Every state of the agent, in the narrowest window as well.
    // A bug, a minor, a nit without a title, one that's in the draft and one whose lines are gone.
    @Test func theFindings() async throws {
        let key = try #require(PRKey(text: "Owner/checkout-api#1284"))
        let commit = try #require(CommitID(Self.hex("a")))
        func finding(_ kind: FindingKind, _ file: Int, _ line: Int, _ body: String) -> Finding {
            Finding(
                kind: kind,
                place: FindingPlace(path: "Sources/File\(file).swift", line: line, side: .right),
                body: body, onDiff: true)
        }
        let all = [
            finding(
                .bug, 1, 24,
                "Two requests with one key both reach the insert\n\nThe check before it "
                    + "isn\u{2019}t in the same transaction, so both can see no row."),
            finding(
                .minor, 2, 9,
                "An attempt can stay pending for good\n\nNothing moves it on when the "
                    + "process stops between the insert and the call."),
            finding(.nit, 2, 31, "This name says refund, but it\u{2019}s about any payment."),
            finding(
                .minor, 1, 40,
                "The amount is rounded twice\n\nOnce for each line and once for the sum."),
            finding(.nit, 1, 52, "The old name is still in this comment."),
        ]
        let rules = [
            ("a", "Provider timeouts go to the support team", "A refund gives up too soon"),
            ("b", "Errors of this API have no codes", "The new address has no error code"),
        ].map { ReviewRule(id: $0, text: $1, finding: "", title: $2, number: 1270) }
        for width in [900.0, 1280] {
            try await save(
                "feedback-findings", NSSize(width: width, height: 2000), open: 1284,
                section: .feedback
            ) {
                try Self.fill($0)
                var saved = try #require($0.source.reviews[key])
                var run = ReviewRun(
                    ReviewOutcome(
                        recommendation: .requestChanges, reason: "one thing is open", note: "",
                        summary: "The key is right, but two requests can still get past it.",
                        findings: all),
                    id: "run-2", commit: commit, at: Self.ago(30), diff: "",
                    base: ReviewedBase(
                        branch: "main", mergeBases: [try #require(CommitID(Self.hex("b")))]))
                run.findings = all.enumerated().map { at, one in
                    var one = one
                    if at == 0 { one.rule = "a" }
                    return SavedFinding(
                        id: "G\(at)", one, lines: one.place.map { "let line\($0.line) = 1" })
                }
                saved.keep(run)
                for rule in rules { $0.source.rules.add(rule, to: key.repo) }
                $0.page.open(key)
                $0.page.findings.ruling.showsRules = true
                $0.page.findings.edit(rules[1])
                saved.mark("G4", .dismissed)
                let place = try #require(all[3].place)
                saved.draft.comments = [
                    DraftNote(
                        anchor: Anchor(
                            commit: commit, base: try #require(CommitID(Self.hex("b"))),
                            place: place, text: "let line40 = 40"),
                        text: all[3].body, finished: true, finding: "G3")
                ]
                $0.source.reviews[key] = saved
            }
        }
        // The dismissed ones are behind Huginn's menu in the page.
        var nit = all[4]
        nit.rule = "b"
        let saved = [all[1], nit].map { SavedFinding(id: "D", $0, lines: nil).ruled(by: ["b"]) }
        let workspace = try Self.workspace()
        for rule in rules { workspace.source.rules.add(rule, to: key.repo) }
        let page = workspace.page
        page.open(key)
        let view = NSHostingView(
            rootView: VStack(spacing: 20) {
                ForEach(saved.indices, id: \.self) {
                    DismissedView(saved: saved[$0], findings: page.findings)
                }
            }.writingLook().padding(20).frame(width: 760).background(Look.page.color))
        view.frame = NSRect(x: 0, y: 0, width: 760, height: 300)
        let window = NSWindow(
            contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        window.layoutIfNeeded()
        try write(#require(Snapshot.image(of: view, background: .black)), "findings-dismissed")
    }

    @Test func theAgent() async throws {
        let theirs: [(String, ToReviewState, AgentFacts.Session?)] = [
            ("none", .waitingForYou, nil), ("queued", .queued, nil),
            ("working", .reviewing, .open), ("done", .draftReady, .open),
            ("old", .newCommits, .open), ("failed", .failed("The session ran into an error."), nil),
            ("asked", .failed(RoundFailure.blocked.message(for: .review)), .open),
        ]
        for size in [NSSize(width: 900, height: 700)] + Self.sizes {
            for (name, state, session) in theirs {
                for section in [ReviewSection.feedback, .overview] {
                    try await agent(
                        Self.name(name, section), size, open: 1284, .toReview(state), session,
                        section: section
                    ) { workspace in
                        if name == "none" || name == "queued" { workspace.source.reviews = [:] }
                    }
                }
            }
            let yours: [(String, ClaudeState, AgentFacts.Session?)] = [
                ("comments", .waiting, nil), ("fixing", .fixing(2), .open),
                ("question", .proposals(proposals: 0, questions: 1), .open),
                ("fixes", .proposals(proposals: 2, questions: 0), .open),
                ("conflicts", .conflicts(nil), nil), ("resolved", .mergeReady(nil), .open),
            ]
            for (name, state, session) in yours {
                for section in [ReviewSection.feedback, .overview] {
                    try await agent(
                        Self.name("yours-\(name)", section), size, open: 919,
                        .mine(.comments, state), session, section: section
                    ) { workspace in
                        guard name == "question" else { return }
                        try await Self.add(
                            [("T_1", Self.question, .question(.asked))], workspace, number: 919)
                    }
                }
            }
            try await agent(
                "agent-files", size, open: 1284, .toReview(.draftReady), .open, section: .files
            ) { _ in }
        }
    }

    private static func name(_ name: String, _ section: ReviewSection) -> String {
        section == .overview ? "agent-\(name)-overview" : "agent-\(name)"
    }

    // Huginn's card has the question with its answers, and so has the conversation.
    @Test func theAgentsQuestion() async throws {
        let choices = Ask.choices([
            Choice(
                label: "Keep it with the account",
                detail: "It\u{2019}s there in every browser, and never for anybody else.",
                suggested: true),
            Choice(
                label: "Keep it in the browser",
                detail: "The next one at a shared computer still sees it.", suggested: false),
            Choice(label: "Forget it when somebody signs out", suggested: false),
        ])
        let cases: [(name: String, id: String, ask: Ask, typed: String?, refuses: Bool)] = [
            ("choices", "T_1", choices, nil, false),
            ("else", "T_1", choices, "With the account, and only for a month.", false),
            ("failed", "T_1", choices, "With the account, and only for a month.", true),
            ("plain", "T_1", .question(.asked), nil, false),
            ("stray", "T_gone", choices, nil, false),
        ]
        for width: CGFloat in [900, 1280] {
            for one in cases {
                try await agent(
                    "question-\(one.name)", NSSize(width: width, height: 1500), open: 919,
                    .mine(.comments, .proposals(proposals: 0, questions: 1)), .open
                ) { workspace in
                    Self.addCode(workspace)
                    try await Self.add(
                        [(one.id, Self.question, one.ask)], workspace, number: 919,
                        typed: one.typed, refuses: one.refuses)
                }
            }
        }
    }

    // The one there is, opened in Huginn's card, and two with a line for each, of which the first
    // is in your draft.
    @Test func theFixes() async throws {
        let one = try Self.change(
            "T_1", "1", "fix(checkout): keep the last point with the account")
        let two = try Self.change(
            "T_2", "2", "fix(checkout): forget the point when somebody signs out")
        for width: CGFloat in [900, 1280] {
            for (name, fixes) in [("open", [one]), ("two", [one, two])] {
                for section in [ReviewSection.feedback, .overview] {
                    let state = ClaudeState.proposals(proposals: fixes.count, questions: 0)
                    try await agent(
                        Self.name("fix-\(name)", section), NSSize(width: width, height: 1100),
                        open: 919, .mine(.comments, state), .open, section: section
                    ) { workspace in
                        Self.addCode(workspace)
                        Self.dropFix(workspace)
                        try await Self.add(
                            fixes.map { ($0.owner.text, "Keep it.", .change($0)) }, workspace,
                            number: 919)
                        try Self.show(fixes, workspace)
                    }
                }
            }
        }
    }

    private static func show(_ fixes: [HeldChange], _ workspace: Workspace) throws {
        workspace.links.sendsFixes = true
        workspace.links.fix = { pr, change, head in
            let fix = SentFix(
                id: change.owner, commit: change.commit, name: FixText.name(change.message),
                paths: change.paths)
            let push = SentPush(
                from: head.read.head, to: change.commit, fixes: [fix], message: change.message,
                paths: change.paths, isSigned: false)
            let changes = Workspace.comparison(try Workspace.facts(pr), files: 1)
            return .success(FixShown(push: push, comparison: changes))
        }
        let row = try #require(
            workspace.source.list.queue.rows.first { $0.id.number == 919 })
        let first = try #require(fixes.first)
        if fixes.count == 1 {
            workspace.page.open(row.id)
            workspace.page.fixes.showInCard(.item(first.owner))
        } else {
            workspace.source.reviews[row.id, default: SavedReview()].draft.fixes = [
                DraftFix(id: first.owner, commit: first.commit)
            ]
        }
    }

    private static let reply =
        "It\u{2019}s kept per account on purpose: the ticket asks for the same point on the next "
        + "order from any browser. On a shared computer the next person signs in to their own "
        + "account, so they get their own point and never see this one.\n\n"
        + "`PointStore` reads it with the account\u{2019}s ID, and there\u{2019}s nothing left in "
        + "the browser after a sign-out."

    // What it has ready to be posted, in its place and in the states where it has more to say.
    @Test func whatTheAgentHasReady() async throws {
        let long = (1...6).map { "\($0). \(Self.reply)" }.joined(separator: "\n\n")
        let cases: [(name: String, id: String, ask: Ask, typed: String?, refuses: Bool)] = [
            ("reply", "T_1", .reply(Self.reply), nil, false),
            ("reply-long", "T_1", .reply(long), nil, false),
            ("reply-revise", "T_1", .reply(Self.reply), "Say it in one sentence.", true),
            ("reply-stray", "T_gone", .reply(Self.reply), nil, false),
        ]
        for width: CGFloat in [900, 1280] {
            for one in cases {
                try await agent(
                    "ready-\(one.name)", NSSize(width: width, height: 1500), open: 919,
                    .mine(.comments, .proposals(proposals: 1, questions: 0)), .open
                ) { workspace in
                    workspace.links.sendsFixes = true
                    workspace.source.agent?.row?.replies = 1
                    Self.addCode(workspace)
                    Self.dropFix(workspace)
                    try await Self.add(
                        [(one.id, Self.question, one.ask)], workspace, number: 919,
                        typed: one.typed, refuses: one.refuses)
                }
            }
        }
    }

    private static let criteria =
        "Given a customer who chose a collection point\n"
        + "- it is chosen again for their next order\n"
        + "- it can be changed on the checkout page"

    private static func edit(
        _ change: (inout TicketEdit) -> Void = { _ in }
    ) -> Ask {
        var edit = TicketEdit(
            key: "SHOP-0808", field: .criteria, change: "say that it goes with the account",
            reply: "It goes with the account. I\u{2019}ve added that to SHOP-0808.",
            texts: TicketTexts(
                current: criteria,
                new: criteria.replacingOccurrences(
                    of: "their next order", with: "the next order of the same account")
                    + "\n- nobody else at the same computer sees it"))
        change(&edit)
        return .ticket(edit)
    }

    // An edit of the ticket, in every state it can be in, and with a reply somewhere else.
    @Test func theTicketEdit() async throws {
        let rest = (1...14).map { "\n- it says so in every language, case \($0)" }.joined()
        let cases: [(name: String, id: String, ask: Ask, isOld: Bool)] = [
            ("ready", "T_1", Self.edit(), false),
            ("stray", "T_gone", Self.edit(), false),
            (
                "long", "T_1",
                Self.edit {
                    $0.texts?.current += rest
                    $0.texts?.new += rest + "\n- and it can be read out"
                }, false
            ),
            ("reading", "T_1", Self.edit { $0.texts = nil }, false),
            ("unread", "T_1", Self.edit { ($0.texts, $0.prepareFailed) = (nil, true) }, false),
            ("old", "T_1", Self.edit(), true),
            ("doubtful", "T_1", Self.edit { $0.doubtful = true }, false),
        ]
        for one in cases {
            try await ready("ticket-\(one.name)", replies: 0) { workspace in
                try await Self.add(
                    [(one.id, Self.question, one.ask)], workspace, number: 919
                ) { question in
                    question.outOfDate = one.isOld
                    question.line = "say that the point goes with the account."
                }
            }
        }
        try await ready("ticket-and-reply", replies: 1) { workspace in
            try await Self.add(
                [
                    ("T_1", Self.question, Self.edit()),
                    ("T_2", Self.question, .reply(Self.reply)),
                ], workspace, number: 919)
        }
    }

    private func ready(
        _ name: String, replies: Int, _ change: (Workspace) async throws -> Void
    ) async throws {
        let state = RowState.mine(.comments, .proposals(proposals: replies + 1, questions: 0))
        for width: CGFloat in [900, 1280] {
            try await agent(
                name, NSSize(width: width, height: 1700), open: 919, state, .open
            ) { workspace in
                workspace.links.sendsFixes = true
                workspace.source.agent?.row?.replies = replies
                workspace.source.agent?.row?.ticketEdits = 1
                Self.addCode(workspace)
                Self.dropFix(workspace)
                try await change(workspace)
            }
        }
    }

    // The session in each of its two places, with a few lines where the terminal is.
    @Test func theSession() async throws {
        let states: [(String, ToReviewState, SessionState)] = [
            ("working", .reviewing, .working), ("done", .draftReady, .idle),
            ("asks", .reviewing, .needsYou), ("talked", .draftReady, .idle),
            ("failed", .draftReady, .idle),
        ]
        for size in [NSSize(width: 900, height: 700)] + Self.sizes {
            for (name, state, session) in states {
                for isBeside in [false, true] {
                    let place = isBeside ? "beside" : "under"
                    var seat: FakeSeat?
                    try await save(
                        "session-\(name)-\(place)", size, open: 1284,
                        section: session == .idle ? .files : .overview, hasSession: true
                    ) { workspace in
                        try Self.setAgent(
                            workspace, 1284, .toReview(state), name == "asks" ? .needsYou : .open)
                        if name == "talked" || name == "failed" {
                            workspace.source.agent?.update = FindingsUpdate(
                                canStart: true, hasFailed: name == "failed")
                        }
                        workspace.page.files.choices.sessionIsBeside = isBeside
                        let made = try FakeSeat(workspace, session)
                        made.chats[try FakeSeat.id(1)] = FakeTerminal(try FakeSeat.id(1))
                        seat = made
                    }
                    withExtendedLifetime(seat) {}
                }
            }
        }
    }

    private func agent(
        _ name: String, _ size: NSSize, open number: Int, _ state: RowState,
        _ session: AgentFacts.Session?, section: ReviewSection = .feedback,
        _ change: (Workspace) async throws -> Void
    ) async throws {
        try await save(name, size, open: number, section: section) { workspace in
            try Self.setAgent(workspace, number, state, session)
            // The fixture's run is of the newest commit.
            if name.contains("old") {
                workspace.head.read.head = try #require(CommitID(Self.hex("c")))
            }
            try await change(workspace)
        }
    }

    private static func setAgent(
        _ workspace: Workspace, _ number: Int, _ state: RowState, _ session: AgentFacts.Session?
    ) throws {
        if case .toReview = state { try fill(workspace) }
        let listed = try #require(
            workspace.source.list.queue.rows.first { $0.id.number == number })
        var row = try AgentWorkTests.row(state, id: listed.id)
        if case .mine = state { row.waiting = 2 }
        row.waitingFrom = ["payments-dev", "delivery-web-dev"]
        row.waitingAt = ago(4)
        row.resolvable = state == .mine(.comments, .conflicts(nil))
        if state == .mine(.comments, .mergeReady(nil)) {
            let commit = try #require(CommitID(hex("a")))
            row.merge = WaitingMerge(
                commit: commit, head: commit, base: commit, branch: "collection-points",
                target: "main", files: ["src/basket.ts"])
        }
        var facts = AgentFacts(row: row, session: session, since: ago(3))
        facts.others = 3
        workspace.source.agent = facts
        if session != nil { workspace.links.openSession = { _ in {} } }
    }

    private func save(
        _ name: String, _ size: NSSize, open number: Int? = nil,
        section: ReviewSection = .overview, isTable: Bool = false, step: Int = 0,
        hasSession: Bool = false, listWidth: CGFloat? = nil,
        _ change: (Workspace) async throws -> Void
    ) async throws {
        let workspace = try Self.workspace()
        try await change(workspace)
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(size)
        if let number {
            let row = try #require(
                workspace.source.list.queue.rows.first { $0.id.number == number })
            workspace.page.open(row.id)
            workspace.page.section = section
            _ = try? await workspace.page.facts.headRead?.value
            await workspace.page.facts.talkRead?.value
            await review.settle { workspace.page.facts.talk != nil }
            // Overview reads the files a little later, and the clock stands still here.
            workspace.page.files.load()
            await workspace.page.files.loading?.value
            for _ in 0..<step {
                workspace.page.steps.neighbour(1).map { workspace.page.show(commit: $0) }
                await workspace.page.steps.loading?.value
            }
            if step > 0 { await review.settle { review.code?.hasLines == true } }
            let fixes = workspace.page.fixes
            if fixes.cardID != nil {
                await review.settle { fixes.code.shown.first?.diff != nil }
            }
        }
        if isTable { workspace.page.wantsTable = true }
        if hasSession { workspace.page.openSession() }
        await review.settle {
            review.split.content.section == workspace.page.section
                && review.split.main.all.view.isHidden != workspace.page.showsTable
        }
        let steps = workspace.page.steps
        if let commit = steps.list.first(where: {
            !workspace.page.talkFolds.isFolded(.commit($0.id), usually: true)
        }) {
            await review.settle { steps.changed[commit.id].map { $0 != .loading } == true }
        }
        review.window.layoutIfNeeded()
        if let listWidth {
            review.split.splitView.setPosition(listWidth, ofDividerAt: 0)
            review.window.layoutIfNeeded()
        }
        let image = try #require(Snapshot.image(of: review.split.view, background: .black))
        try write(image, "\(name)-\(Int(size.width))")
    }
}
