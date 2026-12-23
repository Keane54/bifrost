// With BIFROST_PICTURES=1 these save what the review window looks like to .build/pictures/window,
// at the size of a laptop and of a large screen, for a person to look at beside the design. A
// picture isn't compared, as macOS draws most of it.
import AppKit
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostWindows

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
struct ReviewPictures {
    private static let sizes = [NSSize(width: 1280, height: 800), NSSize(width: 1800, height: 1100)]
    private static let now = Workspace.now

    private static func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-60 * minutes) }

    private static func hex(_ digit: String) -> String { String(repeating: digit, count: 40) }

    private static func thread(
        _ id: String, line: Int?, _ said: [(String, String, Double)], isOutdated: Bool = false
    ) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: false, path: "Sources/File1.swift",
                line: line, reviewID: nil,
                comments: try said.enumerated().map { index, one in
                    PRComment(
                        id: try #require(NodeID("\(id)_\(index)")), databaseID: index + 1,
                        author: Author(login: one.0, isBot: false, association: .member),
                        body: one.1, createdAt: ago(one.2))
                }), isOutdated: isOutdated, diffHunk: "", viewerCanReply: true, side: .right,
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
        let folder = try TemporaryFolder()
        let store = try await ReviewsStore.open(
            layout: ReviewsLayout(
                folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory)),
            log: Recorder<StoreEvent>())
        let pr = try #require(
            workspace.source.list.queue.rows.first { $0.id.number == number }).id
        let item = try #require(NodeID("T_1"))
        let question = Question(
            text: "Keep the point with the account.",
            ask: .change(
                HeldChange(
                    owner: item, commit: try #require(CommitID(hex("1"))),
                    base: try #require(CommitID(hex("a"))),
                    message: "fix(checkout): keep the last point with the account",
                    paths: ["Sources/File1.swift"],
                    stat: DiffStat(files: 1, added: 12, removed: 4))),
            line: nil, place: "Sources/File1.swift line 24", kind: .thread, at: now,
            seenUntil: now)
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.questions[item] = question
            state.prs[pr] = prState
        }
        workspace.links.proposals = { pr in
            _ = folder
            return ProposalsFlow(
                pr: pr, store: store,
                links: ProposalsLinks(
                    apply: { _, _ in [:] }, rework: { _, _ in false }, redoTicket: { _ in false },
                    answer: { _ in false }, answerCI: { _ in false }, ciQuestion: { nil },
                    applying: { [] }, lacksWorkflowScope: { false }, board: { .none },
                    patch: { _ in .text("") }))
        }
    }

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
        workspace.source.agent = .idle
        workspace.reviewed = [try #require(PRKey(text: "Owner/checkout-api#1284"))]
        let compare = workspace.links.compare
        workspace.links.compare = { now, scope in
            var made = try await compare(now, scope)
            guard scope == .sinceReview else { return made }
            made.says = .since
            made.commits = NewCommits(
                count: 3,
                titles: [
                    "Keep the attempt open when the provider times out",
                    "Round the refundable amount once, at the end",
                    "Require the key, and test two requests at once",
                ], at: Workspace.now.addingTimeInterval(-7200))
            return made
        }
        workspace.head.read.author = "refunds-developer"
        workspace.head.read.headRef = "refund-attempts-with-an-idempotency-key"
        workspace.files = 15
        workspace.talk.author = "refunds-developer"
        workspace.talk.body = body
        let place = "Could two requests with the same key both get here before the first one has "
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

    @Test func overviewAndChecks() async throws {
        let passed = Self.failing.map { ($0.0, CheckOutcome.passed) }
        for size in Self.sizes {
            try await save("overview-open", size, open: 1284, Self.fill)
            try await save("overview-yours", size, open: 919) {
                $0.head = try Self.head(
                    .dirty, .conflicting, .failing, Self.failing, decision: .changesRequested)
                let said = "The last point is kept per browser and not per customer. Could it be "
                    + "with the account instead?"
                $0.talk.reviews = [
                    PRReview(
                        id: try #require(NodeID("R_1")), databaseID: 1,
                        author: Author(login: "payments-dev", isBot: false, association: .member),
                        state: .changesRequested, body: said, submittedAt: Self.ago(185),
                        commit: Self.hex("a"), url: nil)
                ]
                try await Self.addFix($0, number: 919)
            }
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

    private func save(
        _ name: String, _ size: NSSize, open number: Int? = nil,
        section: ReviewSection = .overview, isTable: Bool = false,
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
        }
        if isTable { workspace.page.wantsTable = true }
        await review.settle {
            review.split.content.section == workspace.page.section
                && review.split.main.all.view.isHidden != workspace.page.showsTable
        }
        review.window.layoutIfNeeded()
        let image = try #require(Snapshot.image(of: review.split.view, background: .black))
        let folder = try Repo.root().appending(path: ".build/pictures/window")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(
            to: folder.appending(path: "\(name)-\(Int(size.width)).png"))
    }
}
