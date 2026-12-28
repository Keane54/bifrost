// The queue in the pictures of the review window. It goes from GitHub's answer through the same
// rules as in the app, so a picture never shows a row that can't be there.
import BifrostFoundation
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
struct PictureQueue {
    static let you = "user-a"
    private static let head = String(repeating: "a", count: 40)

    private var toReview: [PullRequest] = []
    private var mine: [PullRequest] = []
    private var state = ReviewsState()
    // The ones an agent has a fix ready for.
    private var fixed: Set<PRKey> = []
    // The pull request that's open has the key the test gave it.
    private let first: PRKey?

    static func make(first: PRKey? = nil) throws -> PRQueue {
        var made = PictureQueue(first: first)
        made.state.turnedOnAt = ago(14 * 24 * 60)
        try made.addRequests()
        try made.addYours()
        try made.addReviewed()
        return made.queue()
    }

    private init(first: PRKey?) { self.first = first }

    private static func ago(_ minutes: Double) -> Date {
        Workspace.now.addingTimeInterval(-60 * minutes)
    }

    private func queue() -> PRQueue {
        let answer = PollAnswer(viewer: Self.you, toReview: toReview, mine: mine)
        let (config, now) = (ReviewsConfig(), Workspace.now)
        let requests = ReviewRows.toReview(answer, state, config, now: now)
        let yours = ReviewRows.mine(answer, state, config, now: now).map { row in
            guard fixed.contains(row.id), case .mine(let status, _) = row.state else { return row }
            var row = row
            row.state = .mine(status, .proposals(proposals: 1, questions: 0))
            return row
        }
        let taken = Set((requests + yours).map(\.id))
        return PRQueue.make(
            PRQueueFacts(
                toReview: requests, mine: yours,
                reviewed: ReviewRows.reviewed(state, config, excluding: taken, now: now),
                closed: ReviewRows.closed(state, config, excluding: taken, now: now),
                answer: answer, state: state))
    }

    // MARK: - What GitHub says

    private static func key(_ repo: String, _ number: Int) throws -> PRKey {
        try #require(PRKey(text: "Owner/\(repo)#\(number)"))
    }

    // opened: how many minutes ago you last looked at it, or nil for never.
    private mutating func pull(
        _ repo: String, _ number: Int, _ title: String, by author: String, asked: Double,
        opened: Double? = nil, size: (Int, Int), failed: [String] = [], isRunning: Bool = false
    ) throws -> PullRequest {
        let key = try Self.key(repo, number)
        if let opened { state.opened[key] = Self.ago(opened) }
        let checks = failed.map {
            HeadCheck(name: $0, outcome: .failed("FAILURE"), source: .status)
        }
        let ci: CIState = failed.isEmpty ? isRunning ? .running : .passed : .failing
        return PullRequest(
            key: key, title: title, author: author, isDraft: false, additions: size.0,
            deletions: size.1, createdAt: Self.ago(asked + 600), updatedAt: Self.ago(asked),
            reviewDecision: nil, requestedUsers: [], requestedTeams: [], isDirectRequest: true,
            requestedAt: Self.ago(asked), reviews: [], decisions: [], threads: [], comments: [],
            failedChecks: failed.count, ci: ci,
            checks: HeadChecks(rollup: failed.isEmpty ? .passed : .failing, checks: checks),
            headRef: "feature", headSHA: Self.head, baseRef: "main", baseSHA: "", mergeable: nil,
            isCrossRepository: false, viewerPendingReviewID: nil, viewerReviews: [], approvals: 0,
            truncatedThreads: false, truncatedReviews: false, truncatedComments: false,
            truncatedChecks: false, mergeStatus: nil, mergeSettings: nil)
    }

    private static func author(_ login: String) -> Author {
        Author(login: login, isBot: false, association: .member)
    }

    private static func review(
        _ id: Int, by login: String, _ state: ReviewState, _ minutes: Double
    ) throws -> PRReview {
        PRReview(
            id: try #require(NodeID("R_\(id)")), databaseID: id, author: author(login),
            state: state, body: "", submittedAt: ago(minutes), commit: head, url: nil)
    }

    private static func thread(
        _ id: Int, by login: String, _ minutes: Double
    ) throws -> PRThread {
        PRThread(
            id: try #require(NodeID("T_\(id)")), resolved: false, path: "src/a.ts", line: 4,
            reviewID: nil,
            comments: [
                PRComment(
                    id: try #require(NodeID("C_\(id)")), databaseID: id, author: author(login),
                    body: "Is this still needed?", createdAt: ago(minutes), url: nil)
            ])
    }

    // MARK: - For review

    private mutating func addRequests() throws {
        toReview = [
            try pull(
                "warehouse-sync", 342,
                "Reserve stock when an order is paid and not when it is placed",
                by: "stock-team-lead", asked: 1500, opened: 60, size: (3, 1)),
            try pull(
                "checkout-api", 1288, "Fix VAT on gift cards", by: "tax-rules-dev", asked: 1020,
                opened: 60, size: (7, 1), failed: ["build", "lint", "unit-tests", "type-check"]),
            try pull(
                "checkout-api", 1291,
                "Move every amount from decimal numbers to whole minor units, in the API, the "
                    + "nightly jobs and the monthly reports",
                by: "payments-dev", asked: 300, size: (12_400, 8220)),
            try pull(
                "checkout-api", 1284,
                "Make refunds safe to retry, so that a customer isn\u{2019}t paid back twice when "
                    + "the provider takes too long to answer",
                by: "refunds-developer", asked: 130, size: (3808, 43),
                failed: ["integration-tests"]),
            try pull(
                "storefront", 911,
                "Load the delivery slots for the chosen postcode before the basket opens, and "
                    + "keep the last ones when the request fails",
                by: "delivery-web-dev", asked: 35, size: (15, 6), isRunning: true),
            try pull(
                "platform-config", 77,
                "Rotate the signing keys of the webhook endpoints every ninety days",
                by: "platform-maintainer", asked: 2900, opened: 60, size: (7, 0)),
            try pull(
                "platform-config", 81,
                "Rename PAYMENTS_PROVIDER_WEBHOOK_SIGNING_SECRET to PAYMENTS_WEBHOOK_SECRET",
                by: "platform-maintainer", asked: 1010, opened: 60, size: (2, 2),
                failed: ["config-check"]),
            try pull(
                "web-shop", 407, "Patch the tools that make the small images", by: "deps-owner",
                asked: 1440, size: (2, 2)),
        ]
        toReview[7].isDraft = true
        for at in toReview.indices {
            if toReview[at].key.repo.name == "platform-config" {
                toReview[at].isDirectRequest = false
                toReview[at].requestedTeams = ["payments-team"]
            } else {
                toReview[at].requestedUsers = [Self.you]
            }
            if toReview[at].key.number == 1284 {
                toReview[at].viewerReviews = [
                    ViewerOpinion(
                        state: .changesRequested, commit: String(repeating: "b", count: 40),
                        submittedAt: Self.ago(1440))
                ]
                if let first { toReview[at].key = first }
                // The agent looked at it before the last push.
                state.prs[toReview[at].key, default: PRState()].recommendation =
                    RecommendationMark(
                        value: .requestChanges, why: "One thing is open",
                        headSHA: try #require(CommitID(String(repeating: "b", count: 40))),
                        reviewID: nil, at: Self.ago(1400))
            }
        }
    }

    // MARK: - Your own

    private mutating func addYours() throws {
        let you = Self.you
        var points = try pull(
            "storefront", 919,
            "Let customers choose a collection point at checkout, and remember the one they used "
                + "last for the next order",
            by: you, asked: 180, opened: 240, size: (137, 6),
            failed: ["lint", "unit-tests"])
        points.mergeable = .conflicting
        points.decisions = [try Self.review(1, by: "payments-dev", .changesRequested, 185)]
        points.threads = [try Self.thread(1, by: "payments-dev", 180)]
        fixed = [points.key]

        var name = try pull(
            "checkout-api", 1286, "Name the item of an order that could not be refunded", by: you,
            asked: 70, opened: 90, size: (11, 2))
        name.threads = [try Self.thread(2, by: "refunds-developer", 70)]

        var history = try pull(
            "storefront", 903,
            "Show partial refunds in the order history, with the amount that can still be refunded",
            by: you, asked: 49, opened: 30, size: (64, 2), failed: ["unit-tests"])
        history.decisions = [try Self.review(2, by: "delivery-web-dev", .approved, 400)]

        var brand = try pull(
            "checkout-api", 1279, "Return the brand of the card with a saved payment method",
            by: you, asked: 1450, opened: 30, size: (24, 0))
        brand.decisions = [try Self.review(3, by: "refunds-developer", .approved, 1440)]
        var memory = try pull(
            "platform-config", 78, "Give the nightly export 2 GB of memory", by: you, asked: 120,
            size: (1, 1))
        memory.decisions = [try Self.review(4, by: "platform-maintainer", .approved, 120)]
        let settings = MergeSettings(allowed: [.squash], viewerDefault: .squash)
        (brand.mergeStatus, memory.mergeStatus) = (.clean, .clean)
        (brand.mergeSettings, memory.mergeSettings) = (settings, settings)

        var total = try pull(
            "storefront", 915,
            "Tell screen readers the new total when a quantity in the basket changes",
            by: you, asked: 12, opened: 5, size: (3, 1))
        total.requestedUsers = ["delivery-web-dev"]
        var export = try pull(
            "platform-config", 74, "Keep the exports of the last ninety days", by: you, asked: 120,
            opened: 5, size: (9, 4), isRunning: true)
        export.checks.checks = (0..<9).map {
            HeadCheck(name: "check-\($0)", outcome: $0 < 6 ? .running : .passed, source: .status)
        }
        var queues = try pull(
            "warehouse-sync", 345,
            "Try one queue for each warehouse instead of one for all of them",
            by: you, asked: 900, opened: 5, size: (7, 1))
        queues.isDraft = true
        var limits = try pull(
            "checkout-api", 1290, "Keep the limits of a card with the customer it belongs to",
            by: you, asked: 300, opened: 5, size: (52, 9))
        (limits.requestedUsers, limits.mergeStatus) = (["payments-dev", "tax-rules-dev"], .blocked)
        var stock = try pull(
            "warehouse-sync", 349, "Reserve stock when an order is paid", by: you, asked: 300,
            opened: 5, size: (140, 22))
        stock.mergeStatus = .blocked
        var steps = try pull(
            "storefront", 921, "Write down how a release is made", by: you, asked: 1, opened: 0,
            size: (80, 0))
        steps.mergeStatus = .unknown
        mine = [
            points, name, history, brand, memory, total, export, queues, limits, stock, steps,
        ]
    }

    // MARK: - The ones you've reviewed

    private mutating func addReviewed() throws {
        func mark(
            _ title: String, by author: String, _ verdict: ReviewVerdict, _ minutes: Double,
            since: CommitsSince = .none, closure: PRClosure? = nil
        ) -> ReviewedMark {
            ReviewedMark(
                title: title, author: author, verdict: verdict, reviewedAt: Self.ago(minutes),
                updatedAt: Self.ago(minutes), since: since, closure: closure,
                closedAt: closure == nil ? nil : Self.ago(minutes))
        }
        state.reviewed = [
            try Self.key("checkout-api", 1270): mark(
                "Send the receipt from a queue, so that a slow mail server never holds up the "
                    + "payment",
                by: "payments-dev", .requestChanges, 1500),
            try Self.key("web-shop", 398): mark(
                "Move the release tools to their next major version", by: "deps-owner",
                .requestChanges, 1440, since: .count(2)),
            try Self.key("warehouse-sync", 331): mark(
                "Stop the sync when more than a tenth of the stock would change at once",
                by: "stock-team-lead", .approve, 1020),
            try Self.key("warehouse-sync", 347): mark(
                "Show the reason beside every order that couldn\u{2019}t be sent",
                by: "stock-team-lead", .comment, 1200, since: .count(2)),
            try Self.key("storefront", 898): mark(
                "Keep the search filters in the address, so a filtered page can be shared",
                by: "delivery-web-dev", .approve, 1380),
            try Self.key("checkout-api", 1262): mark(
                "Remove the old basket", by: "payments-dev", .approve, 5000, closure: .merged),
            try Self.key("checkout-api", 1255): mark(
                "Try the new basket with two currencies", by: "payments-dev", .comment, 6000,
                closure: .closed),
        ]
    }
}
