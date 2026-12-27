import AppKit
import BifrostTestSupport
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// Pictures of Files on a made-up pull request, for a person to compare with the design. They go in
// .build/pictures, and only when BIFROST_PICTURES is 1.
@Suite("pictures of Files", .serialized, .tags(.window))
@MainActor
struct FilesPictureTests {
    // Every line starts with what it is: a space, a plus or a minus.
    private struct Text {
        var old: [String] = []
        var new: [String] = []
        var changes: [LineChange] = []

        init(_ text: String) {
            var start: (old: Int, new: Int)?
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let here = (old: old.count + 1, new: new.count + 1)
                switch line.first {
                case "-":
                    start = start ?? here
                    old.append(String(line.dropFirst()))
                case "+":
                    start = start ?? here
                    new.append(String(line.dropFirst()))
                default:
                    close(&start)
                    old.append(String(line.dropFirst()))
                    new.append(String(line.dropFirst()))
                }
            }
            close(&start)
        }

        private mutating func close(_ start: inout (old: Int, new: Int)?) {
            guard let from = start else { return }
            changes.append(
                LineChange(
                    old: from.old..<(old.count + 1), new: from.new..<(new.count + 1),
                    heading: "export class RefundService {"))
            start = nil
        }
    }

    private static let service = """
         import { log } from '../log';
         import type { Order } from '../orders/order';
         import type { ProviderClient } from '../payments/provider-client';

         // Gives a customer their money back, once for each request.
         export class RefundService {
           constructor(
             private readonly orders: OrderRepository,
             private readonly refunds: RefundRepository,
             private readonly provider: ProviderClient,
           ) {}

           async refund(input: RefundInput): Promise<Refund> {
             const order = await this.orders.get(input.orderId);
             const attempt = await this.refunds.attempt(input.key);

             switch (attempt.state) {
               case 'succeeded':
                 return refunds.getByAttempt(attempt.id);
               case 'failed':
                 throw new RefundRejected(attempt.failureCode);
               case 'pending':
                 throw new RefundInProgress(attempt.key);
        +      case 'unknown': {
        +        // We never heard back last time. Ask what happened before trying it again.
        +        const found = await provider.findRefund(order.paymentId, attempt.key);
        +        return found ? this.settle(order, attempt, found) : this.send(order, attempt);
        +      }
             }
           }

           private total(order: Order): number {
             let total = 0;
             for (const line of order.lines) {
               total += line.amount;
             }
             return total;
           }

           private async send(order: Order, attempt: RefundAttempt) {
             try {
               const result = await provider.refund({
                 currency: order.currency,
                 idempotencyKey: attempt.key,
               });
        -      const refund = await refunds.complete(attempt, result.id);
        -      log.info('refund.created', { orderId: order.id, refundId: refund.id });
        -      return refund;
        +      return await this.settle(order, attempt, result);
             } catch (error) {
        -      if (error instanceof ProviderError) {
        +      if (error instanceof ProviderTimeout) {
        +        await this.refunds.markUnknown(attempt.id);
        +        throw new RefundInProgress(attempt.key);
        +      }
        +      if (error instanceof ProviderError && error.code !== 408) {
                 await this.refunds.markFailed(attempt.id, error.code);
               }
               throw error;
             }
           }
         }
        """

    private static let small = """
         export interface RefundAttempt {
           id: string;
        -  state: 'pending' | 'succeeded' | 'failed';
        +  state: 'pending' | 'succeeded' | 'failed' | 'unknown';
           key: string;
         }
        """

    private static let files: [(path: String, text: String)] = [
        ("db/migrations/20261218_0930_refund_attempts_unknown.sql", small),
        ("src/refunds/types.ts", small),
        ("src/refunds/refund-service.ts", service),
        ("src/refunds/refund-repository.ts", service),
        ("src/refunds/idempotency.ts", small),
        ("src/payments/provider-client.ts", service),
        ("src/payments/provider-errors.ts", "+export class ProviderTimeout extends Error {}"),
        ("src/orders/order-totals.ts", small),
        ("test/refunds/refund-service.test.ts", service),
        ("docs/refunds.md", small),
    ]
    private static let main = "src/refunds/refund-service.ts"

    private func workspace() throws -> Workspace {
        let workspace = try Workspace(rows: 6)
        workspace.source.list.account = "user-a"
        workspace.links.submission = { _, _, _ in nil }
        let texts = Dictionary(uniqueKeysWithValues: Self.files.map { ($0.path, Text($0.text)) })
        workspace.reviewed = [try Workspace.key(1)]
        workspace.links.compare = { now, scope in
            let files = Self.files.map {
                ChangedFile(
                    path: $0.path, old: "old", new: "new",
                    hunks: [Hunk(left: 1...200, right: 1...200)])
            }
            let same = ChangedFile(
                path: "src/refunds/index.ts", old: "old", new: "new", state: .unchanged)
            let shown = files.map { file in
                var compared = ComparedFile(
                    RawEntry(
                        path: file.path, old: "reviewed", new: file.new, oldMode: .file,
                        newMode: .file, changedType: false), [])
                compared.changes = texts[file.path]?.changes ?? []
                return (file.path, compared)
            }
            return Comparison(
                scope: scope,
                bases: FullBases(
                    head: now.head, tip: now.tip,
                    base: ReviewedBase(branch: "main", mergeBases: [now.tip])),
                files: files + [same], says: scope == .all ? .all : .since, target: .same,
                from: now.tip.hex, shown: Dictionary(uniqueKeysWithValues: shown), unread: [])
        }
        workspace.links.diff = { _, file, _ in
            guard let text = texts[file.path],
                let diff = FileDiff(old: text.old, new: text.new, changes: text.changes)
            else { throw Workspace.NotThere() }
            return diff
        }
        for (at, file) in Self.files.enumerated() where at != 6 {
            workspace.review.viewed[file.path] = ViewedMark(
                old: "old", new: at < 2 ? "new" : "before")
        }
        workspace.source.list.queue = try PictureQueue.make(first: try Workspace.key(1))
        try say(workspace)
        return workspace
    }

    private func say(_ workspace: Workspace) throws {
        func comment(_ id: String, _ who: String, _ text: String) throws -> PRComment {
            PRComment(
                id: try #require(NodeID(id)), databaseID: 1,
                author: Author(login: who, isBot: false, association: .member), body: text,
                createdAt: Workspace.now.addingTimeInterval(-7200))
        }
        func thread(
            _ id: String, _ path: String, _ line: Int, from start: Int? = nil, isResolved: Bool,
            _ comments: [PRComment]
        ) throws -> FullThread {
            FullThread(
                thread: PRThread(
                    id: try #require(NodeID(id)), resolved: isResolved, path: path, line: line,
                    comments: comments),
                isOutdated: false, diffHunk: "", viewerCanReply: true, side: .right,
                startLine: start, viewerCanResolve: true)
        }
        workspace.talk.threads = [
            try thread(
                "T1", Self.main, 30, from: 28, isResolved: false,
                [
                    try comment(
                        "C1", "refunds-developer",
                        "What happens when the provider answers after we've asked? It may be in "
                            + "the list by then, but not settled yet."),
                    try comment(
                        "C2", "user-a",
                        "It's settled then, as `settle()` asks for it again:\n```ts\n"
                            + "const found = await provider.findRefund(id, key);\n"
                            + "if (!found) return;\n```\nI'll add a test for `RefundInProgress`."),
                ]),
            try thread(
                "T2", "src/refunds/types.ts", 3, isResolved: true,
                [try comment("C3", "user-a", "Could this be an enum?")]),
        ]
        let head = workspace.talk.headSHA
        let body =
            "An attempt can stay pending for good\n\nNothing moves an attempt on when the process "
            + "stops between the insert and the call, so every retry after that gets a `409`."
        let finding = Finding(
            kind: .minor, place: FindingPlace(path: Self.main, line: 23, side: .right),
            body: body, onDiff: true)
        // From the line that settles it to the last one that has changed.
        let new = Text(Self.service).new
        let start = try #require(new.firstIndex { $0.contains("return await this.settle") }) + 1
        let end = try #require(new.firstIndex { $0.contains("error.code !== 408") }) + 1
        let settled = Finding(
            kind: .bug,
            place: FindingPlace(path: Self.main, line: end, side: .right, startLine: start),
            body: "A refund that settles twice\n\nWhen `settle()` itself times out, the attempt is "
                + "marked as unknown although the money has gone back.",
            onDiff: true, rule: "r")
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "one thing is open", note: "",
                summary: "", findings: [finding]),
            id: "run", commit: head, at: Workspace.now, diff: "",
            base: ReviewedBase(
                branch: "main",
                mergeBases: [try #require(CommitID(String(repeating: "b", count: 40)))]))
        run.findings = [
            SavedFinding(id: "F1", finding, lines: Text(Self.service).new[22]),
            SavedFinding(id: "F2", settled, lines: nil),
        ]
        workspace.review.keep(run)
        workspace.source.agent = AgentFacts()
    }

    // The bar with the least room.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func narrowPicture() async throws {
        for shot in [Shot.files, .comments, .splitComments, .dismissed, .ruled] {
            try await pictures(shot, NSSize(width: 900, height: 800))
        }
    }

    private enum Shot: String, CaseIterable {
        case files
        case split = "files-split"
        case alone = "files-no-queue"
        case splitAlone = "files-split-no-queue"
        case writing, finding, end
        // A finding, a comment in your draft and a conversation, each about its own lines.
        case comments
        case splitComments = "comments-split"
        // Right after Dismiss, with the rule that came of it, and a bug that a rule covers.
        case dismissed, ruled
        case matches = "matches-rule"
        // A finding over added and removed lines.
        case lines = "finding-lines"
        case splitLines = "finding-lines-split"
        // The panel at its narrowest.
        case tabs = "panel-tabs"
        case menu = "selection-menu"
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"),
        arguments: Shot.allCases,
        [NSSize(width: 1280, height: 800), NSSize(width: 1800, height: 1100)])
    private func pictures(_ shot: Shot, _ size: NSSize) async throws {
        let workspace = try workspace()
        let (page, files) = (workspace.page, workspace.page.files)
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(size)
        page.open(try Workspace.key(1))
        page.section = .files
        await review.settle { review.code?.hasLines == true }
        await review.settle { files.left != nil && !page.findings.cards.isEmpty }
        if [.split, .splitAlone, .splitLines, .splitComments].contains(shot) {
            files.choices.sideBySide = true
        }
        files.go(to: Self.main)
        await review.settle { files.file(Self.main)?.diff != nil }
        switch shot {
        case .files, .split, .alone, .splitAlone: files.go(to: Self.main)
        case .writing:
            let place = FindingPlace(path: Self.main, line: 27, side: .right, startLine: 24)
            page.writing.comment(on: place)
            let id = try #require(workspace.review.draft.comments.first?.id)
            page.writing.type(id, "Can this wait for ever if the provider never answers?")
            files.go(to: place, takesFocus: false)
        case .comments, .splitComments:
            page.findings.unfold("F1")
            let place = FindingPlace(path: Self.main, line: 27, side: .right, startLine: 25)
            page.writing.comment(on: place)
            let id = try #require(workspace.review.draft.comments.first?.id)
            page.writing.type(id, "Can this wait for ever if the provider never answers?")
            page.writing.finish(id)
            files.go(to: FindingPlace(path: Self.main, line: 23, side: .right), takesFocus: false)
        case .finding:
            page.findings.unfold("F1")
            files.go(to: FindingPlace(path: Self.main, line: 23, side: .right), takesFocus: false)
        case .dismissed, .ruled:
            page.findings.unfold("F1")
            files.go(to: FindingPlace(path: Self.main, line: 23, side: .right), takesFocus: false)
            await review.settle { files.reading.caret?.line == 23 }
            page.findings.dismissInCode("F1")
            if shot == .ruled {
                page.findings.ruling.reason = "Provider timeouts go to the support team"
                page.findings.addRule()
            }
        case .matches:
            workspace.source.rules.add(
                ReviewRule(
                    id: "r", text: "Provider timeouts go to the support team", finding: "",
                    title: "", number: 1), to: try Workspace.key(1).repo)
            page.findings.unfold("F2")
            _ = page.showInCode(.finding("F2"))
        case .lines, .splitLines:
            page.findings.unfold("F2")
            _ = page.showInCode(.finding("F2"))
        case .tabs:
            files.go(to: Self.main)
            review.split.toggle(review.split.notesItem)
            review.window.layoutIfNeeded()
            let panels = review.split.main.panels.splitView
            panels.setPosition(panels.bounds.width - PanelTabs.least, ofDividerAt: 0)
        case .menu:
            let code = try #require(review.code)
            let place = FindingPlace(path: Self.main, line: 27, side: .right, startLine: 24)
            files.go(to: place, takesFocus: true)
            await review.settle { files.reading.currentLine?.line == 27 }
            code.menuFor = code.selection.mark
            code.placeMenu()
        case .end:
            files.go(to: "docs/refunds.md")
            files.markViewed(Self.files.map(\.path))
        }
        if shot == .alone || shot == .splitAlone { try review.press(".") }
        // The colours come a little later than the lines.
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(20))
            review.window.layoutIfNeeded()
        }
        let image = try #require(
            Snapshot.image(of: review.split.view, background: .windowBackgroundColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(
            to: folder.appending(path: "\(shot.rawValue)-\(Int(size.width)).png"))
    }
}
